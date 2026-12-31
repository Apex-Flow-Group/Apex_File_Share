import 'dart:async';

import '../../../core/core_models.dart';
import '../../../core/files/safe_file_name.dart';
import '../../../core/one_question.dart';
import '../../../core/protocol/apex_protocol.dart';
import '../../../core/protocol/nearby_messages.dart';
import '../../../core/protocol/transfer_rules.dart';
import '../../../core/text/clean_label.dart';
import '../../../models/device.dart';
import 'offer.dart';
import 'receive_gate.dart';

/// The Nearby receiving door, kept apart from the plugin so it can be tested.
/// A phone is connected only after the user agrees, and a FILE payload is kept
/// only when it was announced with a token the user's acceptance issued.
class NearbyDoor {
  NearbyDoor({
    required this.onConnectionRequest,
    required this.send,
    this.onAdmitted,
    this.freeBytes,
    ReceiveGate? gate,
    OneQuestion? question,
    this.decisionTimeout = TransferRules.decisionTimeout,
    this.announceWait = const Duration(seconds: 10),
  })  : _gate = gate ?? ReceiveGate(),
        _question = question ?? OneQuestion();

  final void Function(ConnectionRequest) onConnectionRequest;
  final Future<void> Function(String endpointId, Map<String, Object?> msg) send;
  final void Function(Offer)? onAdmitted;

  /// Free space where files are saved; null when it cannot be read.
  final Future<int?> Function()? freeBytes;
  final Duration decisionTimeout;

  /// A FILE payload and its announcement are separate payloads and may arrive
  /// in either order.
  final Duration announceWait;

  final ReceiveGate _gate;
  final _names = <String, String>{};
  final _tokens = <String, Set<String>>{};
  final _bound = <(String, int), Upload>{};
  final _waiting = <(String, int), Completer<Upload?>>{};

  /// The question shown now, by its endpoint.
  ({String endpointId, void Function() withdraw})? _asked;

  /// Offers being checked, before their question is shown, by endpoint.
  final _checking = <Object, String>{};
  final _lastUse = <String, DateTime>{};
  final OneQuestion _question;

  /// Asks the user before a phone may connect at all.
  Future<bool> mayConnect(String endpointId, String endpointName) async {
    final name = cleanLabel(endpointName);
    _names[endpointId] = name.isEmpty ? endpointId : name;
    final answer = await _ask(endpointId, (respond) => ConnectionRequest(
          device: _device(endpointId),
          fileName: '',
          fileCount: 0,
          kind: RequestKind.connect,
          onResponse: respond,
        ));
    return answer.accepted;
  }

  Future<void> onMessage(String endpointId, Object? msg) async {
    if (msg is! Map) {
      return;
    }
    switch (msg['type']) {
      case NearbyMessage.offer:
        await _offer(endpointId, msg);
      case NearbyMessage.file:
        _announce(endpointId, msg);
    }
  }

  /// False when no accepted file from [endpointId] is still to come, so a
  /// FILE payload can be cancelled before more of it is written.
  bool expectsFile(String endpointId) {
    final last = _lastUse[endpointId];
    if (last == null || DateTime.now().difference(last) > TransferRules.tokenIdleLimit) {
      return false;
    }
    return (_tokens[endpointId]?.isNotEmpty ?? false) || _bound.keys.any((k) => k.$1 == endpointId);
  }

  /// The accepted file of a payload still arriving, for its progress line.
  OfferedFile? announced(String endpointId, int payloadId) => _bound[(endpointId, payloadId)]?.file;

  /// The accepted file for a finished payload, once; null means drop it.
  Future<OfferedFile?> takeFile(String endpointId, int payloadId) async {
    final key = (endpointId, payloadId);
    var upload = _bound.remove(key);
    if (upload == null) {
      final waiter = _waiting[key] = Completer<Upload?>();
      try {
        upload = await waiter.future.timeout(announceWait, onTimeout: () => null);
      } finally {
        _waiting.remove(key);
      }
    }
    if (upload == null) {
      return null;
    }
    // Idle counts from here: a big file may take longer than the limit, and
    // the one after it must still be accepted.
    upload.finish();
    _lastUse[endpointId] = DateTime.now();
    return upload.file;
  }

  /// The connection is gone: nothing more comes in, and the name the user
  /// agreed to connect to is no longer this endpoint's.
  void forget(String endpointId) {
    _names.remove(endpointId);
    senderStopped(endpointId);
    endBatch(endpointId);
  }

  /// The sender stopped: no new file of its batch is accepted, and a question
  /// about it is withdrawn. A file already announced may still be arriving.
  void senderStopped(String endpointId) {
    if (_asked?.endpointId == endpointId) {
      _asked?.withdraw();
    }
    _checking.removeWhere((_, id) => id == endpointId);
    _tokens.remove(endpointId);
  }

  /// The batch is over, cancelled here or broken off: nothing more of it is
  /// accepted. The phone may already be asking about its next one.
  void endBatch(String endpointId) {
    _tokens.remove(endpointId);
    _lastUse.remove(endpointId);
    _bound.removeWhere((k, upload) {
      if (k.$1 != endpointId) {
        return false;
      }
      upload.finish();
      return true;
    });
    for (final key in _waiting.keys.where((k) => k.$1 == endpointId).toList()) {
      _waiting.remove(key)!.complete(null);
    }
  }

  // ─── Offer ─────────────────────────────────────────────────────────────────

  Future<void> _offer(String endpointId, Map msg) async {
    if (msg['version'] != ApexProtocol.version) {
      await _answer(endpointId, msg['id'],
          {'accepted': false, 'error': ApexProtocol.updateRequired, 'version': ApexProtocol.version});
      return;
    }
    final offer = _parse(endpointId, msg);
    if (offer == null) {
      await _answer(endpointId, msg['id'], {'accepted': false, 'error': 'bad_offer'});
      return;
    }
    final check = Object();
    _checking[check] = endpointId;
    final problem = checkOffer(offer, freeBytes: await freeBytes?.call());
    if (_checking.remove(check) == null) {
      await _answer(endpointId, msg['id'], {'accepted': false});
      return;
    }
    if (problem != null) {
      await _answer(endpointId, msg['id'], {'accepted': false, 'error': problem.name});
      return;
    }
    final answer = await _ask(endpointId, (respond) => ConnectionRequest(
          device: _device(endpointId, offer.senderName),
          fileName: offer.files.first.name,
          fileSize: offer.totalBytes,
          fileCount: offer.files.length,
          fileNames: [for (final f in offer.files) f.name],
          onResponse: respond,
        ));
    if (!answer.accepted) {
      final why = answer.why;
      await _answer(endpointId, msg['id'], {'accepted': false, if (why != null) 'error': why});
      return;
    }
    final tokens = _gate.admit(offer);
    // A phone sends one batch at a time: what is left of an older one, which
    // may have been cancelled here, is not accepted any more.
    _tokens[endpointId] = tokens.toSet();
    _lastUse[endpointId] = DateTime.now();
    onAdmitted?.call(offer);
    await _answer(endpointId, msg['id'], {'accepted': true, 'tokens': tokens});
  }

  /// Names are cleaned here, once; the announcement's own name is never used.
  Offer? _parse(String endpointId, Map msg) {
    final files = msg['files'];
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
    final rawName = msg['name'];
    final claimed = cleanLabel(rawName is String ? rawName : null);
    return Offer(
      senderAddress: endpointId,
      // Nearby has no chat: the endpoint is all there is to tell it by.
      senderId: endpointId,
      // Nearby has no certificate; its tokens are bound to the endpoint.
      senderFingerprint: _noCertificate,
      // The name shown when the user agreed to connect wins over a new claim.
      senderName: _names[endpointId] ?? (claimed.isEmpty ? endpointId : claimed),
      files: parsed,
    );
  }

  static const _noCertificate = '';

  Future<void> _answer(String endpointId, Object? offerId, Map<String, Object?> body) => send(
      endpointId, {'type': NearbyMessage.answer, if (offerId is int) 'id': offerId, ...body});

  // ─── Announcement ──────────────────────────────────────────────────────────

  void _announce(String endpointId, Map msg) {
    final id = msg['payload_id'];
    final token = msg['token'];
    if (id is! int || token is! String || !(_tokens[endpointId]?.remove(token) ?? false)) {
      return;
    }
    final upload = _gate.take(token, endpointId, _noCertificate);
    if (upload == null) {
      return;
    }
    _lastUse[endpointId] = DateTime.now();
    final key = (endpointId, id);
    final waiter = _waiting.remove(key);
    if (waiter != null) {
      waiter.complete(upload);
    } else {
      _bound[key] = upload;
    }
  }

  // ─── Helpers ───────────────────────────────────────────────────────────────

  /// [why] nobody refused it: another question was up, or no answer came.
  Future<({bool accepted, String? why})> _ask(
      String endpointId, ConnectionRequest Function(void Function(bool) respond) build) async {
    if (!_question.take(endpointId)) {
      return (accepted: false, why: NearbyMessage.busy);
    }
    final answer = Completer<bool>();
    final request = build((v) {
      if (!answer.isCompleted) {
        answer.complete(v);
      }
    });
    var withdrawn = false;
    _asked = (
      endpointId: endpointId,
      withdraw: () {
        if (!answer.isCompleted) {
          withdrawn = true;
          answer.complete(false);
        }
      }
    );
    try {
      onConnectionRequest(request);
      final accepted =
          await answer.future.then<bool?>((v) => v).timeout(decisionTimeout, onTimeout: () => null);
      return (accepted: accepted ?? false, why: accepted == null ? ApexProtocol.noAnswer : null);
    } finally {
      _asked = null;
      _question.release(withdrawn: withdrawn);
      request.close();
    }
  }

  Device _device(String endpointId, [String? name]) => Device(
        id: 'nearby:$endpointId',
        name: name ?? _names[endpointId] ?? endpointId,
        type: 'phone',
        endpointId: endpointId,
      );
}
