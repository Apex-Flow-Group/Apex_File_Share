part of 'nearby_transfer.dart';

/// Send-related methods for [NearbyTransfer].
extension NearbyTransferSend on NearbyTransfer {
  /// One offer for the whole batch, then each file announced with the token
  /// the receiver issued when its user accepted.
  Future<SendOutcome> sendBatch(List<OutgoingFile> files, Device target) async {
    if (files.isEmpty) {
      return SendOutcome.failed;
    }
    // Before the other user is asked to connect for nothing.
    if (files.length > TransferRules.maxFilesPerBatch) {
      return SendOutcome.tooManyFiles;
    }
    final endpointId = target.endpointId!;
    final batch =
        TransferProgressService().startBatch(files.length, targetDeviceId: target.id);
    try {
      if (batch.isCancelled) {
        return SendOutcome.cancelled;
      }
      if (!connectedEndpoints.contains(endpointId) &&
          !await Future.any([
            connect(endpointId, target.name),
            batch.whenCancelled.then((_) => false),
          ])) {
        if (batch.isCancelled) {
          await _disconnect(endpointId);
          return SendOutcome.cancelled;
        }
        ApexLogger.instance.log('NEARBY', '❌ Connection failed', LogLevel.error);
        return SendOutcome.failed;
      }
      final answer = await Future.any([
        _offer(endpointId, files),
        batch.whenCancelled.then((_) => null),
      ]);
      if (batch.isCancelled) {
        await _tellStopped(endpointId);
        return SendOutcome.cancelled;
      }
      if (answer == null) {
        return SendOutcome.failed;
      }
      if (answer['error'] == ApexProtocol.updateRequired) {
        return SendOutcome.updateRequired;
      }
      if (answer['error'] == NearbyMessage.busy) {
        return SendOutcome.busy;
      }
      if (answer['error'] == ApexProtocol.noAnswer) {
        return SendOutcome.noAnswer;
      }
      final problem = answer['error'];
      if (problem != null) {
        return outcomeOfProblem(problem);
      }
      if (answer['accepted'] != true) {
        return SendOutcome.declined;
      }
      final tokens = answer['tokens'];
      if (tokens is! List || tokens.length != files.length || tokens.any((t) => t is! String)) {
        return SendOutcome.failed;
      }
      for (var i = 0; i < files.length; i++) {
        final outcome = batch.isCancelled
            ? SendOutcome.cancelled
            : await _sendFilePayload(endpointId, files[i], tokens[i] as String, batch);
        batch.nextFile();
        if (outcome != SendOutcome.sent) {
          await _tellStopped(endpointId);
          return outcome;
        }
      }
      return SendOutcome.sent;
    } finally {
      batch.end();
    }
  }

  /// Without it the other phone waits for the files that will not come, or
  /// goes on asking its user about them.
  Future<void> _tellStopped(String endpointId) async {
    try {
      await _sendJson(endpointId, {'type': NearbyMessage.stop});
    } catch (e) {
      ApexLogger.instance.log('NEARBY', 'Could not say the batch stopped: $e', LogLevel.warning);
    }
  }

  /// Cancelled is a cancel on either phone.
  Future<SendOutcome> _sendFilePayload(
    String endpointId,
    OutgoingFile file,
    String token,
    TransferBatch batch,
  ) async {
    try {
      final startTime = DateTime.now();
      batch.update(TransferProgress(
        fileName: file.name,
        totalBytes: file.size,
        transferredBytes: 0,
        status: TransferStatus.transferring,
        startTime: startTime,
      ));

      final completer = Completer<SendOutcome>();
      final payloadId = await Nearby().sendFilePayload(endpointId, file.path);
      _transferCallbacks[payloadId] = (update) {
        batch.update(TransferProgress(
          fileName: file.name,
          totalBytes: file.size,
          transferredBytes: update.bytesTransferred,
          status: TransferStatus.transferring,
          startTime: startTime,
        ));
        final outcome = switch (update.status) {
          PayloadStatus.SUCCESS => SendOutcome.sent,
          PayloadStatus.FAILURE => SendOutcome.failed,
          PayloadStatus.CANCELED => SendOutcome.cancelled,
          _ => null,
        };
        if (outcome != null && !completer.isCompleted) {
          completer.complete(outcome);
        }
      };
      // The user's cancel stops the file that moves, not only the next one.
      unawaited(batch.whenCancelled.then((_) {
        if (!completer.isCompleted) {
          completer.complete(SendOutcome.cancelled);
          return _cancelPayload(payloadId);
        }
      }));
      await _sendJson(endpointId,
          {'type': NearbyMessage.file, 'token': token, 'payload_id': payloadId});

      final timeoutSecs = ((file.size / (50 * 1024)) + 60).ceil();
      final outcome = await completer.future.timeout(Duration(seconds: timeoutSecs), onTimeout: () {
        unawaited(_cancelPayload(payloadId));
        return SendOutcome.failed;
      });
      final ok = outcome == SendOutcome.sent;

      _transferCallbacks.remove(payloadId);
      ApexLogger.instance.log(
          'NEARBY',
          ok ? '✅ Sent: ${file.name}' : '❌ ${outcome.name}: ${file.name}',
          ok ? LogLevel.success : LogLevel.error);
      return outcome;
    } catch (e) {
      ApexLogger.instance.log('NEARBY', '❌ Send error: $e', LogLevel.error);
      return SendOutcome.failed;
    }
  }

  /// The receiver's answer, or null when it never came.
  Future<Map?> _offer(String endpointId, List<OutgoingFile> files) async {
    final completer = Completer<Map>();
    final id = _random.nextInt(1 << 32);
    _pendingRequests[endpointId] = (id: id, answer: completer);
    try {
      await _sendJson(endpointId, {
        'type': NearbyMessage.offer,
        'id': id,
        'version': ApexProtocol.version,
        'name': getLocalName() ?? '',
        'files': [for (final f in files) {'name': f.name, 'size': f.size}],
      });
      return await completer.future
          .timeout(TransferRules.decisionTimeout + const Duration(seconds: 10));
    } catch (e) {
      ApexLogger.instance.log('NEARBY', 'Offer failed: $e', LogLevel.error);
      return null;
    } finally {
      _pendingRequests.remove(endpointId);
    }
  }
}
