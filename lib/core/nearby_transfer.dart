import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:nearby_connections/nearby_connections.dart';

import '../features/receive/logic/nearby_door.dart';
import '../features/receive/logic/offer.dart';
import '../features/send/data/send_http.dart' show OutgoingFile, SendOutcome, outcomeOfProblem;
import '../models/device.dart';
import '../models/transfer_progress.dart';
import '../services/transfer_progress_service.dart';
import '../utils/apex_logger.dart';
import '../utils/path_utils.dart';
import 'core_models.dart';
import 'one_question.dart';
import 'protocol/apex_protocol.dart';
import 'protocol/nearby_messages.dart';
import 'protocol/transfer_rules.dart';

part 'nearby_transfer_send.dart';
part 'nearby_transfer_receive.dart';
part 'nearby_transfer_connection.dart';

/// Manages Nearby Connections: send, receive, and connection lifecycle.
///
/// Implementation split into parts:
/// - [nearby_transfer_send.dart]: File sending logic
/// - [nearby_transfer_receive.dart]: File receiving & payload handling
/// - [nearby_transfer_connection.dart]: Connection management
class NearbyTransfer {
  final String? Function() getLocalName;
  final void Function(FileReceivedEvent) onFileReceived;
  final void Function(ConnectionRequest) onConnectionRequest;

  /// Moves a fully received temp file to where the user finds it.
  final Future<String> Function(File temp, String name) place;

  final Map<String, Completer<bool>> _connectCompleters = {};

  /// Our offer waiting for its answer, per endpoint. One cancelled may still
  /// be answered, which is no answer to the next.
  final Map<String, ({int id, Completer<Map> answer})> _pendingRequests = {};
  final Map<int, void Function(PayloadTransferUpdate)> _transferCallbacks = {};

  /// The batch last accepted from each endpoint.
  final Map<String, _Incoming> _incoming = {};
  final Set<String> connectedEndpoints = {};
  final Map<String, Device> discoveredDevices;
  final _random = Random();

  static const _nearbyChannel = MethodChannel('com.apex.core/nearby');

  late final NearbyDoor door = NearbyDoor(
    onConnectionRequest: onConnectionRequest,
    send: _sendJson,
    question: question,
    onAdmitted: (offer) {
      // The phone goes on to another batch, so no more of the older one comes.
      _incoming[offer.senderId]?.senderStopped(stopGrace);
      final batch = TransferProgressService().startReceive(
          senderDeviceName: offer.senderName,
          totalFiles: offer.files.length,
          idleLimit: TransferRules.tokenIdleLimit);
      final incoming = _incoming[offer.senderId] = _Incoming(offer, batch);
      unawaited(batch.whenEnded.then((_) => _forgetBatch(offer.senderId, incoming)));
    },
  );

  NearbyTransfer({
    required this.getLocalName,
    required this.onFileReceived,
    required this.onConnectionRequest,
    required this.place,
    required this.discoveredDevices,
    this.question,
    this.stopGrace = const Duration(seconds: 5),
  });

  /// How long a file sent whole just before the sender stopped may take to be
  /// reported here.
  final Duration stopGrace;

  /// Shared with the other doors, so two questions never stack.
  final OneQuestion? question;

  Future<void> _sendJson(String endpointId, Map<String, Object?> msg) =>
      Nearby().sendBytesPayload(endpointId, Uint8List.fromList(utf8.encode(jsonEncode(msg))));
}

/// One accepted batch arriving from a phone.
class _Incoming {
  _Incoming(this.offer, this.batch);

  final Offer offer;
  final TransferBatch batch;

  /// Files whose bytes are all here, still being copied to their place.
  int _saving = 0;
  bool _senderStopped = false;
  bool _senderGone = false;
  bool _missing = false;

  /// Every file is saved. One that is not was told as a broken off receiving,
  /// so the last file must not say that all came.
  bool get cameWhole => batch.allFilesEnded && !_missing;

  void savingStarted() => _saving++;

  /// [saved] is null for a payload that was none of the accepted files.
  void savingEnded({required bool? saved}) {
    _saving--;
    if (saved != null) {
      // The sender cannot know of a file that came whole and was not saved,
      // so it goes on, and the batch ends at its last file.
      _missing = _missing || !saved;
      batch.nextFile(saved: saved);
    }
    if (batch.allFilesEnded) {
      _missing ? batch.breakOff() : batch.end();
    } else {
      _endIfStopped();
    }
  }

  /// Nothing new comes: it stopped, or began another batch. What still moves
  /// gets [grace].
  void senderStopped(Duration grace) {
    _senderStopped = true;
    Timer(grace, senderGone);
    _endIfStopped();
  }

  /// Nothing more comes at all: it disconnected.
  void senderGone() {
    _senderGone = true;
    _endIfStopped();
  }

  /// What has arrived whole is still saved, and only then is the batch over.
  void _endIfStopped() {
    if (_saving == 0 && (_senderGone || _senderStopped && !batch.isMoving)) {
      batch.breakOff();
    }
  }
}
