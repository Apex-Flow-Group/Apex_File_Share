part of 'nearby_transfer.dart';

/// Receive-related methods for [NearbyTransfer]. Every decision is made by
/// [NearbyTransfer.door]; this part only moves the bytes the door let in.
extension NearbyTransferReceive on NearbyTransfer {
  void onPayloadReceived(String endpointId, Payload payload) async {
    if (payload.type == PayloadType.FILE) {
      await _handleFilePayload(endpointId, payload);
      return;
    }
    final bytes = payload.bytes;
    if (payload.type != PayloadType.BYTES || bytes == null) {
      return;
    }
    Object? msg;
    try {
      msg = jsonDecode(utf8.decode(bytes));
    } catch (e) {
      ApexLogger.instance.log('NEARBY', 'Parse error: $e', LogLevel.error);
      return;
    }
    if (msg is Map && msg['type'] == NearbyMessage.answer) {
      final pending = _pendingRequests[endpointId];
      if (pending != null && pending.id == msg['id']) {
        _pendingRequests.remove(endpointId);
        pending.answer.complete(msg);
      }
      return;
    }
    if (msg is Map && msg['type'] == NearbyMessage.stop) {
      // Before its offer is answered it withdraws the question.
      door.senderStopped(endpointId);
      _incoming[endpointId]?.senderStopped(stopGrace);
      return;
    }
    await door.onMessage(endpointId, msg);
  }

  void onPayloadTransferUpdate(
      String endpointId, PayloadTransferUpdate update) {
    _transferCallbacks[update.id]?.call(update);
  }

  Future<void> _handleFilePayload(String endpointId, Payload payload) async {
    final incoming = _incoming[endpointId];
    if (incoming == null || !incoming.batch.isOpen || !door.expectsFile(endpointId)) {
      ApexLogger.instance.log(
          'NEARBY', 'FILE payload with no accepted offer dropped: $endpointId', LogLevel.warning);
      await _cancelPayload(payload.id);
      return;
    }
    final batch = incoming.batch..fileStarted();
    final started = DateTime.now();

    // Cancelled, or its sender is gone. At once, not at the next update: a
    // stalled payload sends none, and would go on writing unseen.
    unawaited(batch.whenEnded.then((_) async {
      if (_transferCallbacks.remove(payload.id) != null) {
        batch.fileStopped();
        await _cancelPayload(payload.id);
        await _deleteRaw(payload);
      }
    }));

    _transferCallbacks[payload.id] = (update) async {
      final done = update.status == PayloadStatus.SUCCESS ||
          update.status == PayloadStatus.FAILURE ||
          update.status == PayloadStatus.CANCELED;
      if (!done) {
        batch.update(TransferProgress(
          fileName: door.announced(endpointId, payload.id)?.name ?? '',
          totalBytes: update.totalBytes,
          transferredBytes: update.bytesTransferred,
          status: TransferStatus.transferring,
          startTime: started,
        ));
        return;
      }

      _transferCallbacks.remove(payload.id);
      if (update.status != PayloadStatus.SUCCESS) {
        batch.fileStopped();
        ApexLogger.instance.log(
            'NEARBY', 'Payload ${payload.id} did not arrive (${update.status})', LogLevel.warning);
        await _deleteRaw(payload);
        // The sender ends its batch at the first file that did not go.
        incoming.senderStopped(stopGrace);
        return;
      }
      incoming.savingStarted();
      final (:file, :path) = await _save(endpointId, payload, incoming);
      batch.fileStopped();
      incoming.savingEnded(saved: file == null ? null : path != null);
      if (file != null && path != null) {
        onFileReceived(FileReceivedEvent(
          fileName: file.name,
          fileSize: file.size,
          fromDevice: batch.senderDeviceName ?? endpointId,
          filePath: path,
          isLastInBatch: batch.allFilesEnded,
          batchTotal: batch.totalFiles,
          batchIndex: batch.currentFileIndex,
        ));
      }
    };
  }

  /// Moves a payload that came whole to where the user finds it. No file when
  /// it is none of this batch; no path when it was not saved.
  Future<({OfferedFile? file, String? path})> _save(
      String endpointId, Payload payload, _Incoming incoming) async {
    File? temp;
    OfferedFile? file;
    try {
      final taken = await door.takeFile(endpointId, payload.id);
      file = incoming.offer.files.any((f) => identical(f, taken)) ? taken : null;
      temp = file == null ? null : await _receivedFile(payload);
      final accepted = file != null && temp != null && await temp.length() == file.size;
      // Read here: a big file is copied above, and the user may cancel meanwhile.
      if (accepted && incoming.batch.isOpen) {
        return (file: file, path: await place(temp, file.name));
      }
      ApexLogger.instance.log('NEARBY',
          'Payload ${payload.id} not saved (accepted=$accepted, still wanted=${incoming.batch.isOpen})',
          LogLevel.warning);
    } catch (e) {
      ApexLogger.instance.log('NEARBY', 'Save error: $e', LogLevel.error);
    }
    await _deleteQuietly(temp);
    await _deleteRaw(payload);
    return (file: file, path: null);
  }

  /// The rest of [incoming] is refused, unless a newer batch was accepted from
  /// the same phone since.
  void _forgetBatch(String endpointId, _Incoming incoming) {
    if (identical(_incoming[endpointId], incoming)) {
      door.endBatch(endpointId);
    }
  }

  /// The received bytes as a file of our own. Temp names never use the
  /// sender's name.
  Future<File?> _receivedFile(Payload payload) async {
    // ignore: deprecated_member_use
    final rawUri = payload.uri;
    final uri = rawUri == null ? null : Uri.tryParse(rawUri);
    if (uri != null && uri.scheme == 'content') {
      try {
        final dest =
            '${await PathUtils.getTempCachePath()}/${DateTime.now().microsecondsSinceEpoch}_${_random.nextInt(1 << 32)}.part';
        final copied = await NearbyTransfer._nearbyChannel
            .invokeMethod<String>('copyContentUri', {'uri': rawUri, 'destPath': dest});
        return copied != null && await File(copied).exists() ? File(copied) : null;
      } catch (e) {
        ApexLogger.instance.log('NEARBY', 'ContentResolver copy failed: $e', LogLevel.error);
        return null;
      }
    }
    // ignore: deprecated_member_use
    final path = uri != null && uri.scheme == 'file' ? uri.toFilePath() : payload.filePath;
    return path != null && await File(path).exists() ? File(path) : null;
  }

  /// Before Android 10 the plugin writes the payload into a shared folder;
  /// a dropped one must not stay there.
  Future<void> _deleteRaw(Payload payload) async {
    // ignore: deprecated_member_use
    final rawUri = payload.uri;
    final uri = rawUri == null ? null : Uri.tryParse(rawUri);
    // ignore: deprecated_member_use
    final path = uri != null && uri.scheme == 'file' ? uri.toFilePath() : payload.filePath;
    await _deleteQuietly(path == null ? null : File(path));
  }

  Future<void> _deleteQuietly(File? f) async {
    try {
      if (f != null && await f.exists()) {
        await f.delete();
      }
    } catch (e) {
      ApexLogger.instance.log('NEARBY', 'Could not delete a cancelled payload file: $e', LogLevel.warning);
    }
  }

  Future<void> _cancelPayload(int id) async {
    try {
      await Nearby().cancelPayload(id);
    } catch (e) {
      ApexLogger.instance.log('NEARBY', 'Could not cancel payload $id: $e', LogLevel.warning);
    }
  }
}
