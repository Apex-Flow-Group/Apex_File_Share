import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' show min;

import '../../../core/protocol/apex_protocol.dart';
import '../../../core/protocol/transfer_rules.dart';
import '../../../models/device.dart';
import '../../../models/transfer_progress.dart';
import '../../../services/transfer_progress_service.dart';
import '../../../utils/apex_logger.dart';
import '../../identity/fingerprint.dart';
import '../../identity/pin_store.dart';

/// [keyChanged]: the device shows another key than the one pinned for its
/// id, so nothing was sent to it.
/// [unreachable]: no connection opened to the device (its app closed, it left
/// the network, or this one did). [noAnswer] is the device itself saying its
/// user did not answer.
enum SendOutcome { sent, declined, noAnswer, updateRequired, busy, tooManyFiles, noSpace, keyChanged, unreachable, failed, cancelled, fileMissing }

/// Why the receiver refused a batch without asking its user.
SendOutcome outcomeOfProblem(Object? error) => switch (error) {
      'tooManyFiles' => SendOutcome.tooManyFiles,
      'notEnoughSpace' => SendOutcome.noSpace,
      _ => SendOutcome.failed,
    };

enum ChatOutcome { sent, declined, noAnswer, updateRequired, busy, tooLong, keyChanged, unreachable, failed }

typedef OutgoingFile = ({String path, String name, int size});

/// Every connection to another device: it shows this device's certificate
/// ([own], from DeviceIdentity.clientContext) and goes on only when the
/// server's certificate has the fingerprint discovery heard from [target].
/// [own] trusts no certificate, so every server goes through this check.
HttpClient pinnedClient(SecurityContext own, Device target) {
  final expected = target.fingerprint;
  return HttpClient(context: own)
    ..badCertificateCallback = (cert, host, port) => isFingerprint(expected) && fingerprintOf(cert.der) == expected;
}

/// [target] accepted this device (a send, or its shared folder): the key it
/// showed in the handshake is pinned, unless it has a pin already.
Future<void> pinShown(PinStore? pins, Device target, HttpClientResponse res) async {
  final shown = res.certificate;
  if (shown != null) {
    await pins?.pinFirst(target.id, fingerprintOf(shown.der));
  }
}

/// The address of [path] on [target], over TLS.
Uri deviceUri(Device target, String path, [Map<String, String>? query]) =>
    Uri.https('${target.ip}:${target.port}', path, query);

/// Sends a batch: one offer with every name and size, then one upload per file
/// with the token the receiver issued when its user accepted.
class SendHttp {
  SendHttp({required this.getLocalName, required this.getLocalId, required this.getContext, this.pins, this.stallLimit = TransferRules.bodyIdleLimit});

  final String? Function() getLocalName;

  /// The id this device announces: the receiver keeps its chat by it and
  /// the address together, and refuses a message or offer without it.
  final String? Function() getLocalId;

  /// This device's certificate for the TLS handshake; null before it is read.
  final SecurityContext? Function() getContext;

  /// The key each device id had when last accepted. A device that accepts a
  /// send and has none gets the one it showed; one showing another key than
  /// its pin is not sent to. Never written over here.
  final PinStore? pins;

  HttpClient? _client(Device target) {
    final own = getContext();
    return own == null || !isFingerprint(target.fingerprint) ? null : pinnedClient(own, target);
  }

  /// [target] is known by another key than the one it shows now.
  bool _keyChanged(Device target) => pins?.shownKeyChanged(target) ?? false;

  Future<void> _pinShown(Device target, HttpClientResponse res) => pinShown(pins, target, res);

  static const _answerAfterCancel = Duration(seconds: 30);

  /// The receiver's answer when its user cancelled.
  static const _cancelledStatus = 499;

  /// How long the receiver may take nothing before the file fails; it drops a
  /// silent sender after the same time.
  final Duration stallLimit;

  /// [onDelivered] hears how many files have arrived so far, so a batch cut
  /// short can be resumed without sending the arrived ones again.
  Future<SendOutcome> sendFiles(List<OutgoingFile> files, Device target,
      {void Function(int delivered)? onDelivered}) async {
    // Checked here first, so the user hears why at once; the receiver checks
    // again and refuses with 422.
    if (files.length > TransferRules.maxFilesPerBatch) {
      return SendOutcome.tooManyFiles;
    }
    if (_keyChanged(target)) {
      return SendOutcome.keyChanged;
    }
    final batch = TransferProgressService().startBatch(files.length, targetDeviceId: target.id);
    try {
      if (batch.isCancelled) {
        return SendOutcome.cancelled;
      }
      // A cancel withdraws the question on the other device, which answers
      // the offer then; one that does not is not waited for.
      var answered = false;
      final offering = _offer(files, target).whenComplete(() => answered = true);
      final offer = await Future.any([
        offering,
        batch.whenCancelled.then((_) async {
          if (answered) {
            return (outcome: SendOutcome.cancelled, tokens: null);
          }
          await _withdraw(target);
          await Future<void>.delayed(const Duration(seconds: 3));
          if (!answered) {
            // Accepted after all: told that nothing will come.
            unawaited(offering.then((late) async {
              final token = late.tokens?.firstOrNull;
              if (token != null) {
                await _ask(token, target);
              }
            }));
          }
          return (outcome: SendOutcome.cancelled, tokens: null);
        }),
      ]);
      final tokens = offer.tokens;
      if (tokens == null) {
        return batch.isCancelled ? SendOutcome.cancelled : offer.outcome;
      }
      for (var i = 0; i < files.length; i++) {
        if (batch.isCancelled) {
          await _ask(tokens[i], target);
          return SendOutcome.cancelled;
        }
        // One failed file ends the batch.
        final outcome = await _upload(files[i], tokens[i], target, batch);
        batch.nextFile();
        if (outcome != SendOutcome.sent) {
          return outcome;
        }
        onDelivered?.call(i + 1);
      }
      return SendOutcome.sent;
    } finally {
      batch.end();
    }
  }

  /// One chat message. [token] is the one the receiver gave when its user
  /// accepted; without it the receiver asks its user first, and a token comes
  /// back on acceptance.
  Future<({ChatOutcome outcome, String? token})> sendChat(
      String text, Device target, String? token) async {
    if (text.runes.length > TransferRules.chatTextLimit) {
      return (outcome: ChatOutcome.tooLong, token: null);
    }
    if (_keyChanged(target)) {
      return (outcome: ChatOutcome.keyChanged, token: null);
    }
    const failed = (outcome: ChatOutcome.failed, token: null);
    final client = _client(target)?..connectionTimeout = const Duration(seconds: 5);
    if (client == null) {
      ApexLogger.instance.log(
          'SEND',
          'Chat not sent: no client for ${target.id} at ${target.ip}:${target.port} '
              '(own certificate ${getContext() == null ? 'missing' : 'read'}, '
              'fingerprint ${isFingerprint(target.fingerprint) ? 'valid' : 'invalid "${target.fingerprint}"'})',
          LogLevel.warning);
      return failed;
    }
    try {
      final req = await _open(client, target, ApexProtocol.chatPath);
      if (req == null) {
        return (outcome: ChatOutcome.unreachable, token: null);
      }
      req.headers
        ..set(ApexProtocol.versionHeader, '${ApexProtocol.version}')
        ..contentType = ContentType.json;
      if (token != null) {
        req.headers.set(ApexProtocol.tokenHeader, token);
      }
      final body = utf8.encode(jsonEncode({'id': getLocalId() ?? '', 'name': getLocalName() ?? '', 'text': text}));
      req.contentLength = body.length;
      req.add(body);
      final res = await req.close().timeout(TransferRules.decisionTimeout + const Duration(seconds: 10));
      final reply = await _readReply(res);
      if (reply == null) {
        ApexLogger.instance.log('SEND', 'Chat reply unread: ${res.statusCode} from ${target.ip}', LogLevel.warning);
        return failed;
      }
      switch (res.statusCode) {
        case HttpStatus.notFound || HttpStatus.upgradeRequired:
          return (outcome: ChatOutcome.updateRequired, token: null);
        case HttpStatus.tooManyRequests:
          return (outcome: ChatOutcome.busy, token: null);
        case HttpStatus.requestEntityTooLarge:
          return (outcome: ChatOutcome.tooLong, token: null);
        case HttpStatus.ok:
          break;
        default:
          ApexLogger.instance.log('SEND', 'Chat refused: ${res.statusCode} $reply from ${target.ip}', LogLevel.warning);
          return failed;
      }
      final json = jsonDecode(reply);
      if (json is! Map) {
        ApexLogger.instance.log('SEND', 'Chat reply not an object: $reply from ${target.ip}', LogLevel.warning);
        return failed;
      }
      if (json['delivered'] == true) {
        await _pinShown(target, res);
        final issued = json['token'];
        return (outcome: ChatOutcome.sent, token: issued is String ? issued : token);
      }
      final unanswered = json['reason'] == ApexProtocol.noAnswer;
      return (outcome: unanswered ? ChatOutcome.noAnswer : ChatOutcome.declined, token: null);
    } catch (e) {
      ApexLogger.instance.log('SEND', 'Chat failed: $e', LogLevel.error);
      return failed;
    } finally {
      client.close(force: true);
    }
  }

  /// `null` when no connection opens to [target]: nothing answers at its
  /// address. A certificate that is not the pinned one is not this: it throws.
  static Future<HttpClientRequest?> _open(HttpClient client, Device target, String path) async {
    try {
      return await client.postUrl(deviceUri(target, path));
    } on SocketException catch (e) {
      ApexLogger.instance.log('SEND', 'Unreachable: ${target.ip}:${target.port} $path: $e', LogLevel.warning);
      return null;
    }
  }

  /// A chat reply is a few bytes. A longer or endless one (a device posing as
  /// the receiver) fails the message instead of filling memory or leaving it
  /// "sending" for ever.
  static Future<String?> _readReply(HttpClientResponse res, {int limit = 16 * 1024}) async {
    final bytes = <int>[];
    try {
      await for (final chunk in res.timeout(const Duration(seconds: 10))) {
        bytes.addAll(chunk);
        if (bytes.length > limit) {
          return null;
        }
      }
      return utf8.decode(bytes);
    } on TimeoutException {
      ApexLogger.instance.log('SEND', 'The receiver sent no complete answer in time', LogLevel.warning);
      return null;
    } on FormatException {
      ApexLogger.instance.log('SEND', 'The receiver answered with something that is not text', LogLevel.warning);
      return null;
    }
  }

  Future<({SendOutcome outcome, List<String>? tokens})> _offer(
      List<OutgoingFile> files, Device target) async {
    const failed = (outcome: SendOutcome.failed, tokens: null);
    final client = _client(target)?..connectionTimeout = const Duration(seconds: 5);
    if (client == null) {
      return failed;
    }
    try {
      final req = await _open(client, target, ApexProtocol.offerPath);
      if (req == null) {
        return (outcome: SendOutcome.unreachable, tokens: null);
      }
      req.headers
        ..set(ApexProtocol.versionHeader, '${ApexProtocol.version}')
        ..contentType = ContentType.json;
      final body = utf8.encode(jsonEncode({
        'id': getLocalId() ?? '',
        'name': getLocalName() ?? '',
        'files': [for (final f in files) {'name': f.name, 'size': f.size}],
      }));
      req.contentLength = body.length;
      req.add(body);
      final res = await req.close().timeout(TransferRules.decisionTimeout + const Duration(seconds: 10));
      // A token of each file: longer than any other answer.
      final text = await _readReply(res, limit: 256 * 1024);
      if (text == null) {
        return failed;
      }
      // An old copy has no /offer (404); another version answers 426.
      if (res.statusCode == HttpStatus.notFound || res.statusCode == HttpStatus.upgradeRequired) {
        return (outcome: SendOutcome.updateRequired, tokens: null);
      }
      // The receiver is already asking its user about another offer.
      if (res.statusCode == HttpStatus.tooManyRequests) {
        return (outcome: SendOutcome.busy, tokens: null);
      }
      // The receiver refused the batch before asking its user.
      if (res.statusCode == HttpStatus.unprocessableEntity) {
        final error = (jsonDecode(text) as Map?)?['error'];
        return (
          outcome: outcomeOfProblem(error),
          tokens: null,
        );
      }
      if (res.statusCode != HttpStatus.ok) {
        ApexLogger.instance.log('SEND', 'Offer refused: ${res.statusCode} $text from ${target.ip}', LogLevel.warning);
        return failed;
      }
      final json = jsonDecode(text);
      if (json is! Map || json['accepted'] != true) {
        final unanswered = json is Map && json['reason'] == ApexProtocol.noAnswer;
        return (outcome: unanswered ? SendOutcome.noAnswer : SendOutcome.declined, tokens: null);
      }
      final tokens = json['tokens'];
      if (tokens is! List || tokens.length != files.length || tokens.any((t) => t is! String)) {
        return failed;
      }
      await _pinShown(target, res);
      return (outcome: SendOutcome.sent, tokens: tokens.cast<String>());
    } catch (e) {
      ApexLogger.instance.log('SEND', 'Offer failed: $e', LogLevel.error);
      return failed;
    } finally {
      client.close(force: true);
    }
  }

  Future<void> _withdraw(Device target) async {
    final client = _client(target)?..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await client?.postUrl(deviceUri(target, ApexProtocol.offerPath));
      if (req == null) {
        return;
      }
      req.headers
        ..set(ApexProtocol.versionHeader, '${ApexProtocol.version}')
        ..contentType = ContentType.json;
      final body = utf8.encode(jsonEncode({'withdraw': true}));
      req.contentLength = body.length;
      req.add(body);
      await req.close().timeout(const Duration(seconds: 5));
    } catch (e) {
      ApexLogger.instance.log('SEND', 'Could not withdraw the offer: $e', LogLevel.warning);
    } finally {
      client?.close(force: true);
    }
  }

  /// Asks the receiver what became of the batch of [token], with a request
  /// that carries no file. A used token is answered with why its file was
  /// refused: the connection closes before a big file's sender can read it.
  /// An unused one tells the receiver that the rest will not come.
  Future<SendOutcome> _ask(String token, Device target) async {
    final client = _client(target)?..connectionTimeout = const Duration(seconds: 5);
    try {
      final req = await client?.postUrl(deviceUri(target, ApexProtocol.uploadPath));
      if (req == null) {
        return SendOutcome.failed;
      }
      req.headers
        ..set(ApexProtocol.versionHeader, '${ApexProtocol.version}')
        ..set(ApexProtocol.tokenHeader, token)
        ..chunkedTransferEncoding = true;
      // One byte, so that no length is given: without a body it would be 0,
      // which is the right length of an empty file, and that would be saved.
      req.add(const [0]);
      final res = await req.close().timeout(const Duration(seconds: 10));
      if (res.statusCode == _cancelledStatus) {
        return SendOutcome.cancelled;
      }
      final text = await _readReply(res);
      return text != null && ApexProtocol.isRefusal(res.statusCode, jsonDecode(text))
          ? SendOutcome.declined
          : SendOutcome.failed;
    } catch (e) {
      ApexLogger.instance.log('SEND', 'The receiver did not say why it stopped: $e', LogLevel.warning);
      return SendOutcome.failed;
    } finally {
      client?.close(force: true);
    }
  }

  Future<SendOutcome> _upload(OutgoingFile file, String token, Device target, TransferBatch batch) async {
    final started = DateTime.now();
    void report(int sent) => batch.update(TransferProgress(
          fileName: file.name,
          totalBytes: file.size,
          transferredBytes: sent,
          status: TransferStatus.transferring,
          startTime: started,
        ));

    final client = _client(target)
      ?..connectionTimeout = const Duration(seconds: 30)
      ..idleTimeout = Duration(seconds: (file.size / (100 * 1024) + 60).ceil());
    if (client == null) {
      return SendOutcome.failed;
    }
    HttpClientRequest? req;
    RandomAccessFile? source;
    // A frozen receiver holds a write open even when its connection is closed.
    Future<void> orCancelled(Future<void> write) => Future.any([write, batch.whenCancelled]);
    try {
      report(0);
      req = await client.postUrl(deviceUri(target, ApexProtocol.uploadPath));
      req.headers
        ..set(ApexProtocol.versionHeader, '${ApexProtocol.version}')
        ..set(ApexProtocol.tokenHeader, token);
      req.contentLength = file.size;
      req.bufferOutput = false;

      const chunkSize = 256 * 1024;
      const progressStep = 512 * 1024;
      source = await File(file.path).open();
      var sent = 0;
      while (sent < file.size) {
        if (batch.isCancelled) {
          req.abort();
          return SendOutcome.cancelled;
        }
        final chunk = await source.read(min(chunkSize, file.size - sent));
        if (chunk.isEmpty) {
          // The file shrank since it was listed; the receiver refuses a short body.
          req.abort();
          return SendOutcome.failed;
        }
        req.add(chunk);
        // Waits for the socket: without it the whole file sits in memory and
        // the bar reaches 100% before the receiver has taken anything.
        await orCancelled(req.flush().timeout(stallLimit));
        sent += chunk.length;
        if (sent % progressStep < chunk.length || sent >= file.size) {
          report(sent);
        }
      }
      final answer = req.close().timeout(stallLimit + TransferRules.copyTime(file.size));
      await orCancelled(answer);
      // Every byte went before the cancel: the receiver may have saved it, and
      // is given time to copy it and say so.
      final res = await (batch.isCancelled ? answer.timeout(_answerAfterCancel) : answer);
      req = null;
      final text = await _readReply(res);
      if (res.statusCode == _cancelledStatus) {
        return SendOutcome.cancelled;
      }
      final json = text == null ? null : jsonDecode(text);
      // Blocked while the file moved: refused, as its offer would be now.
      if (ApexProtocol.isRefusal(res.statusCode, json)) {
        return SendOutcome.declined;
      }
      if (res.statusCode == HttpStatus.ok && json is Map && json['success'] == true) {
        return SendOutcome.sent;
      }
      ApexLogger.instance.log('SEND', 'Upload refused: ${res.statusCode} $text from ${target.ip}', LogLevel.warning);
      return SendOutcome.failed;
    } catch (e) {
      try {
        req?.abort();
      } catch (_) {} // swallow-ok: the request is already dead; the failure that led here is logged below
      if (batch.isCancelled) {
        return SendOutcome.cancelled;
      }
      ApexLogger.instance.log('SEND', 'Upload failed: $e', LogLevel.error);
      return _ask(token, target);
    } finally {
      await source?.close();
      client.close(force: true);
    }
  }
}
