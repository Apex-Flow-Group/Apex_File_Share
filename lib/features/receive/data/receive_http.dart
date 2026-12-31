import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import '../../../core/core_models.dart';
import '../../../core/files/safe_file_name.dart';
import '../../../core/one_question.dart';
import '../../../core/protocol/apex_protocol.dart';
import '../../../core/protocol/transfer_rules.dart';
import '../../../core/text/clean_label.dart';
import '../../../models/device.dart';
import '../../../models/transfer_progress.dart';
import '../../../services/transfer_progress_service.dart';
import '../../../utils/apex_logger.dart';
import '../../chat/logic/block_list.dart';
import '../../chat/logic/chat_key.dart';
import '../../identity/caller.dart';
import '../../identity/fingerprint.dart';
import '../../identity/pin_store.dart';
import '../logic/offer.dart';
import '../logic/receive_gate.dart';
import 'receive_store.dart';
import 'sender_log.dart';

/// The receiving door: /ping, /offer, /upload. Every request must come with a
/// client certificate and the current protocol version; an offer's
/// certificate must be the one discovery heard from the id it gives; every
/// upload must carry a token the user's acceptance issued to that address and
/// certificate. Anything else is refused before a byte is written.
class ReceiveHttp {
  ReceiveHttp({
    required this.gate,
    required this.store,
    required this.onConnectionRequest,
    required this.onFileReceived,
    required this.expectedFingerprint,
    required this.pins,
    this.freeBytes,
    this.senders,
    BlockList? blocks,
    OneQuestion? question,
    this.decisionTimeout = TransferRules.decisionTimeout,
    this.bodyIdleLimit = TransferRules.bodyIdleLimit,
    this.batchIdleLimit = TransferRules.tokenIdleLimit,
  })  : _blocks = blocks ?? BlockList(pins),
        _question = question ?? OneQuestion() {
    _blocks.onBlock(() {
      for (final offer in gate.revokeWhere(_blocks.isBlocked)) {
        _shownFor(offer)?.end();
      }
      // Every way of blocking, the chat question refused too, by key or id.
      _filesAgreed.removeWhere((key, id) => _blocks.isBlocked(chatPeer(key, id, '')));
    });
  }

  final ReceiveGate gate;
  final ReceiveStore store;
  final void Function(ConnectionRequest) onConnectionRequest;
  final void Function(FileReceivedEvent) onFileReceived;
  final ExpectedFingerprint expectedFingerprint;

  /// Written when the user accepts a batch.
  final PinStore pins;

  /// The chat's blocks: a blocked device offers no files either, and a block
  /// ends the batches it was sending.
  final BlockList _blocks;

  /// Free space where files are saved; null when it cannot be read.
  final Future<int?> Function()? freeBytes;

  /// Who sent each file, written once the file is in its final place.
  final SenderLog? senders;
  final Duration decisionTimeout;
  final Duration bodyIdleLimit;

  /// How long an accepted batch may go without a file before the transfer
  /// shown for it ends; its tokens expire then too.
  final Duration batchIdleLimit;

  /// What the user sees of each accepted batch.
  final _shown = Expando<TransferBatch>();

  final _random = Random();

  final OneQuestion _question;

  /// Certificates whose files the user accepted this run, with the id they
  /// came as: their next batches come in unasked. In memory only, as the
  /// chat's agreements.
  final _filesAgreed = <String, String>{};

  /// Batches in a row, of each certificate, that ended without their files.
  final _brokeInARow = <String, int>{};

  /// A lost network breaks one or two; a device that goes on is asked about
  /// again, so it cannot open batches without end.
  static const _brokenUnasked = 3;

  /// The offer the user is asked about now, by its certificate.
  ({String fingerprint, void Function() withdraw})? _asked;

  bool _withdrawn = false;

  /// Offers being checked, before their question is shown, by certificate.
  final _checking = <Object, String>{};

  /// The end of a block makes the device a new one: it is asked again. A
  /// block itself forgets every device it turns away (above).
  void forgetFiles(ChatPeer peer) =>
      _filesAgreed.removeWhere((key, id) => key == peer.key.fingerprint || id == peer.id);


  /// False when [req] is not for this door.
  Future<bool> handle(HttpRequest req) async {
    final path = req.uri.path;
    if (path != ApexProtocol.pingPath && path != ApexProtocol.offerPath && path != ApexProtocol.uploadPath) {
      return false;
    }
    final fingerprint = callerFingerprint(req);
    if (fingerprint == null || !ApexProtocol.accepts(req.headers.value(ApexProtocol.versionHeader))) {
      await _reply(req, HttpStatus.upgradeRequired,
          {'error': ApexProtocol.updateRequired, 'version': ApexProtocol.version});
      return true;
    }
    final method = path == ApexProtocol.pingPath ? 'GET' : 'POST';
    if (req.method != method) {
      await _reply(req, HttpStatus.methodNotAllowed, {'error': 'method'});
      return true;
    }
    switch (path) {
      case ApexProtocol.pingPath:
        await _reply(req, HttpStatus.ok, {'version': ApexProtocol.version});
      case ApexProtocol.offerPath:
        await _offer(req, fingerprint);
      case ApexProtocol.uploadPath:
        await _upload(req, fingerprint);
    }
    return true;
  }

  // ─── Offer ─────────────────────────────────────────────────────────────────

  Future<void> _offer(HttpRequest req, String fingerprint) async {
    final address = req.connectionInfo?.remoteAddress.address;
    final String? text;
    try {
      text = await _readLimited(req, TransferRules.offerBodyLimit);
    } on TimeoutException {
      ApexLogger.instance.log('RECEIVE', 'The offer body from $address stalled; closed without a reply', LogLevel.warning);
      // Leaving the body loop early closes the connection; a stalled sender
      // is not reading, so it gets no answer.
      return;
    }
    if (text != null && _isWithdrawal(text)) {
      final asked = _asked;
      if (asked != null && asked.fingerprint == fingerprint) {
        asked.withdraw();
      }
      _checking.removeWhere((_, key) => key == fingerprint);
      await _reply(req, HttpStatus.ok, const {});
      return;
    }
    final offer = address == null || text == null ? null : _parseOffer(text, address, fingerprint);
    if (offer == null) {
      ApexLogger.instance.log('RECEIVE', 'An offer from $address was refused: not a valid offer (400)', LogLevel.warning);
      await _reply(req, HttpStatus.badRequest, {'error': 'bad_offer'});
      return;
    }
    if (expectedFingerprint(offer.senderId, offer.senderAddress) != fingerprint) {
      await _reply(req, HttpStatus.forbidden, {'error': ApexProtocol.wrongIdentity});
      return;
    }
    // Unasked, and the answer a blocked device gets in the chat.
    if (_blocks.isBlocked(chatPeer(fingerprint, offer.senderId, offer.senderAddress))) {
      await _refuse(req);
      return;
    }
    final check = Object();
    _checking[check] = fingerprint;
    final problem = checkOffer(offer, freeBytes: await freeBytes?.call());
    if (_checking.remove(check) == null) {
      await _reply(req, HttpStatus.ok, {'accepted': false, 'reason': ApexProtocol.noAnswer});
      return;
    }
    if (problem != null) {
      await _reply(req, HttpStatus.unprocessableEntity, {'error': problem.name});
      return;
    }
    // Asked once per device until the app closes (owner decision), at the
    // certificate and id the user agreed to, still pinned for that id: a
    // device agreed to must not take a colleague's unpinned id unasked. One
    // batch at a time unasked; another while it is open is asked about, so
    // a device cannot open batches without end.
    final agreed = _filesAgreed[fingerprint] == offer.senderId &&
        pins.pinned(offer.senderId) == fingerprint &&
        (_brokeInARow[fingerprint] ?? 0) < _brokenUnasked &&
        !gate.hasOpenBatch(fingerprint);
    if (!agreed) {
      if (!_question.take(fingerprint)) {
        await _reply(req, HttpStatus.tooManyRequests, {'error': 'busy'});
        return;
      }
      final bool? accepted;
      _withdrawn = false;
      try {
        accepted = await _ask(offer);
      } finally {
        _question.release(withdrawn: _withdrawn);
      }
      if (accepted != true) {
        await _reply(req, HttpStatus.ok,
            {'accepted': false, if (accepted == null) 'reason': ApexProtocol.noAnswer});
        return;
      }
      // Blocked while the question was up (from its chat, say): an accept
      // given before the block lets nothing in.
      if (_blocks.isBlocked(chatPeer(fingerprint, offer.senderId, offer.senderAddress))) {
        await _refuse(req);
        return;
      }
      _brokeInARow.remove(fingerprint);
      if (isFingerprint(fingerprint)) {
        _filesAgreed[fingerprint] = offer.senderId;
      }
    }
    await pins.pin(offer.senderId, fingerprint);
    // Again: a block during the write above found no batch to end.
    if (_blocks.isBlocked(chatPeer(fingerprint, offer.senderId, offer.senderAddress))) {
      await _refuse(req);
      return;
    }
    final tokens = gate.admit(offer);
    _shown[offer] = TransferProgressService().startReceive(
        senderDeviceName: offer.senderName,
        totalFiles: offer.files.length,
        idleLimit: batchIdleLimit);
    await _reply(req, HttpStatus.ok, {'accepted': true, 'tokens': tokens});
  }

  /// True or false as the user answered; null when no answer came in time.
  Future<bool?> _ask(Offer offer) async {
    final answer = Completer<bool?>();
    final request = ConnectionRequest(
      device: Device(
          id: offer.senderId,
          name: offer.senderName,
          type: 'unknown',
          ip: offer.senderAddress,
          fingerprint: offer.senderFingerprint),
      fingerprint: offer.senderFingerprint,
      keyChanged: pins.keyChanged(offer.senderId, offer.senderFingerprint),
      fileName: offer.files.first.name,
      fileSize: offer.totalBytes,
      fileCount: offer.files.length,
      fileNames: [for (final f in offer.files) f.name],
      onResponse: (accepted) {
        if (!answer.isCompleted) {
          answer.complete(accepted);
        }
      },
    );
    _asked = (
      fingerprint: offer.senderFingerprint,
      withdraw: () {
        if (!answer.isCompleted) {
          _withdrawn = true;
          answer.complete(null);
        }
      }
    );
    onConnectionRequest(request);
    try {
      return await answer.future.timeout(decisionTimeout, onTimeout: () => null);
    } finally {
      _asked = null;
      request.close();
    }
  }

  /// The sender cancelled while the user here was being asked.
  static bool _isWithdrawal(String text) {
    try {
      final json = jsonDecode(text);
      return json is Map && json['withdraw'] == true;
    } on FormatException { // swallow-ok: not an offer either; _parseOffer refuses it, and it is logged
      return false;
    }
  }

  /// The address comes from the connection; any address in the body is ignored.
  Offer? _parseOffer(String text, String address, String fingerprint) {
    try {
      final json = jsonDecode(text);
      final files = json is Map ? json['files'] : null;
      if (files is! List) {
        return null;
      }
      final parsed = <OfferedFile>[];
      for (final f in files) {
        final size = f is Map ? f['size'] : null;
        if (size is! int) {
          return null;
        }
        final name = f['name'];
        parsed.add(OfferedFile(safeFileName(name is String ? name : null), size));
      }
      final senderId = cleanDeviceId(json['id']);
      if (senderId == null) {
        return null;
      }
      final rawName = json['name'];
      final senderName = cleanLabel(rawName is String ? rawName : null);
      return Offer(
        senderAddress: address,
        senderId: senderId,
        senderFingerprint: fingerprint,
        senderName: senderName.isEmpty ? address : senderName,
        files: parsed,
      );
    } on FormatException { // swallow-ok: null is answered 400 bad_offer by _offer, which logs it
      return null;
    }
  }

  // ─── Upload ────────────────────────────────────────────────────────────────

  Future<void> _upload(HttpRequest req, String fingerprint) async {
    final address = req.connectionInfo?.remoteAddress.address ?? '';
    final token = req.headers.value(ApexProtocol.tokenHeader);
    final upload = gate.take(token, address, fingerprint);
    if (upload == null) {
      final spent = gate.spent(token, address, fingerprint);
      if (spent != null && spent.blocked) {
        await _refuse(req);
        return;
      }
      if (spent != null && (_shownFor(spent.offer)?.isCancelled ?? false)) {
        await _reply(req, _cancelledStatus, {'error': 'cancelled'});
        return;
      }
      await _reply(req, HttpStatus.forbidden, {'error': 'not_accepted'});
      return;
    }
    final shown = _shownFor(upload.offer)?..fileStarted();
    try {
      await _receive(req, upload);
    } finally {
      upload.finish();
      shown?.fileStopped();
    }
  }

  Future<void> _receive(HttpRequest req, Upload upload) async {
    final file = upload.file;
    if (req.contentLength != file.size) {
      _brokeOff(upload);
      await _reply(req, HttpStatus.badRequest, {'error': 'size'});
      return;
    }

    final File temp;
    try {
      temp = File('${(await store.tempFolder()).path}/${_partName()}');
    } catch (e) {
      ApexLogger.instance.log('RECEIVE', 'No folder to receive into: $e', LogLevel.error);
      _brokeOff(upload);
      await _reply(req, HttpStatus.internalServerError, {'error': 'failed'});
      return;
    }
    IOSink? sink;
    var written = 0;
    try {
      sink = temp.openWrite();
      final started = DateTime.now();
      const progressStep = 256 * 1024;
      if (_isCancelled(upload)) {
        throw const _Cancelled();
      }
      await for (final chunk in req.timeout(bodyIdleLimit)) {
        if (_isCancelled(upload)) {
          // Answer inside the loop: leaving it closes the connection first,
          // and the sender would never read the answer.
          await _discard(sink, temp);
          await (upload.blocked ? _refuse(req) : _cancel(req, upload));
          return;
        }
        written += chunk.length;
        if (written > file.size) {
          throw const _WrongSize();
        }
        sink.add(chunk);
        if (written % progressStep < chunk.length) {
          _shownFor(upload.offer)?.update(TransferProgress(
            fileName: file.name,
            totalBytes: file.size,
            transferredBytes: written,
            status: TransferStatus.transferring,
            startTime: started,
          ));
        }
      }
      await sink.close();
      sink = null;
      if (written != file.size) {
        throw const _WrongSize();
      }
      if (upload.blocked) {
        throw const _Blocked();
      }
      if (_isCancelled(upload)) {
        throw const _Cancelled();
      }
      final path = await store.place(temp, file.name);
      senders?.record(path, name: upload.senderName, fingerprint: upload.senderFingerprint);
      // Before the answer: once the sender reads it, its next request may
      // arrive, and the idle time must already count from here.
      upload.finish();
      await _reply(req, HttpStatus.ok, {'success': true});
      _finished(file, path, req, upload);
    } catch (e) {
      await _discard(sink, temp);
      if (e is! _Blocked && e is! _Cancelled) {
        _brokeOff(upload);
      }
      if (e is TimeoutException) {
        // The connection is already closed, as for the offer above.
      } else if (e is _Blocked) {
        await _refuse(req);
      } else if (e is _Cancelled) {
        await _cancel(req, upload);
      } else if (e is _WrongSize) {
        await _reply(req, HttpStatus.badRequest, {'error': 'size'});
      } else {
        ApexLogger.instance.log('RECEIVE', 'Upload failed: $e', LogLevel.error);
        await _reply(req, HttpStatus.internalServerError, {'error': 'failed'});
      }
    }
  }

  /// Cancel ends the whole batch, not only this file: the rest of its tokens
  /// are revoked, so the sender cannot go on with the next file.
  Future<void> _cancel(HttpRequest req, Upload upload) async {
    _brokeOff(upload);
    await _reply(req, _cancelledStatus, {'error': 'cancelled'});
  }

  /// [upload] ended without its file. Its sender ends the batch there
  /// (send_http.dart), so no other file of it is accepted or waited for.
  void _brokeOff(Upload upload) {
    upload.revokeBatch();
    final shown = _shownFor(upload.offer);
    if (shown != null && shown.isOpen) {
      _brokeInARow.update(upload.senderFingerprint, (n) => n + 1, ifAbsent: () => 1);
      shown.breakOff();
    }
  }

  TransferBatch? _shownFor(Offer offer) => _shown[offer];

  bool _isCancelled(Upload upload) =>
      upload.revoked || (_shownFor(upload.offer)?.isCancelled ?? false);

  Future<void> _refuse(HttpRequest req) => _reply(req, HttpStatus.ok, ApexProtocol.refusal);

  Future<void> _discard(IOSink? sink, File temp) async {
    try {
      await sink?.close();
    } catch (e) {
      ApexLogger.instance.log('RECEIVE', 'Could not close the download file: $e', LogLevel.warning);
    }
    try {
      if (await temp.exists()) {
        await temp.delete();
      }
    } catch (e) {
      ApexLogger.instance.log('RECEIVE', 'Could not delete the partial download: $e', LogLevel.warning);
    }
  }

  void _finished(OfferedFile file, String path, HttpRequest req, Upload upload) {
    final batch = _shownFor(upload.offer)!..nextFile();
    final isLast = batch.allFilesEnded;
    if (isLast) {
      _brokeInARow.remove(upload.senderFingerprint);
      upload.batchComplete();
      batch.end();
    }
    onFileReceived(FileReceivedEvent(
      fileName: file.name,
      fileSize: file.size,
      fromDevice: upload.senderName,
      fromAddress: req.connectionInfo?.remoteAddress.address,
      fromId: upload.senderId,
      fromFingerprint: upload.senderFingerprint,
      batchId: upload.batchId,
      filePath: path,
      isLastInBatch: isLast,
      batchTotal: batch.totalFiles,
      batchIndex: batch.currentFileIndex,
    ));
  }

  /// Temp names never use the sender's name (":" opens a hidden NTFS stream).
  String _partName() =>
      '${DateTime.now().microsecondsSinceEpoch}_${_random.nextInt(1 << 32)}.part';

  // ─── Helpers ───────────────────────────────────────────────────────────────

  static const _cancelledStatus = 499;

  Future<String?> _readLimited(HttpRequest req, int limit) async {
    if (req.contentLength > limit) {
      return null;
    }
    final bytes = <int>[];
    await for (final chunk in req.timeout(bodyIdleLimit)) {
      bytes.addAll(chunk);
      if (bytes.length > limit) {
        return null;
      }
    }
    try {
      return utf8.decode(bytes);
    } on FormatException { // swallow-ok: null is answered 400 bad_offer by _offer, which logs it
      return null;
    }
  }

  Future<void> _reply(HttpRequest req, int status, Map<String, Object?> body) async {
    try {
      req.response
        ..statusCode = status
        ..persistentConnection = status < 400
        ..headers.contentType = ContentType.json
        ..write(jsonEncode(body));
      await req.response.close();
    } catch (e) {
      // The sender may be gone, and there is nobody to tell; the log says why.
      ApexLogger.instance.log('RECEIVE', 'Could not send the $status answer: $e', LogLevel.warning);
    }
  }
}

class _Cancelled implements Exception {
  const _Cancelled();
}

class _Blocked implements Exception {
  const _Blocked();
}

class _WrongSize implements Exception {
  const _WrongSize();
}
