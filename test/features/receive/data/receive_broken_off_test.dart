import 'dart:io';

import 'package:apex_file_share/core/protocol/apex_protocol.dart';
import 'package:apex_file_share/services/transfer_progress_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../identity/tls_peer.dart';
import 'receive_test_server.dart';

/// The sender ends its batch at the first file that fails, so the receiver
/// ends it too: otherwise "receiving" stays on screen, animating, and this
/// device counts as busy until the app closes.
void main() {
  setUpAll(loadPeers);

  // Larger than one progress step, so the screen has shown the transfer.
  const size = 600 * 1024;
  final half = List.filled(size ~/ 2, 7);

  /// Sends half of the file, then [then] with the open request.
  Future<void> sendHalf(ReceiveTestServer s, String token,
      Future<void> Function(HttpClient client) then) async {
    final client = await senderClient();
    final req = await client.postUrl(Uri.https('127.0.0.1:${s.port}', ApexProtocol.uploadPath));
    req.headers
      ..set(ApexProtocol.versionHeader, '${ApexProtocol.version}')
      ..set(ApexProtocol.tokenHeader, token);
    req
      ..contentLength = size
      ..bufferOutput = false
      ..add(half);
    // The connection is cut on purpose: its error is this test's own doing.
    req.done.ignore();
    await req.flush();
    await _until(() => TransferProgressService().currentProgress != null);
    await then(client);
  }

  Future<void> expectEnded(ReceiveTestServer s) async {
    await _until(() => !TransferProgressService().isTransferring);
    expect(TransferProgressService().isTransferring, isFalse);
    expect(TransferProgressService().currentProgress, isNull);
    expect(s.saved(), isEmpty);
  }

  test('the sender disappears mid-file: the receiving ends', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final tokens = await s.offer({'a.bin': size, 'b.txt': 4});
    await sendHalf(s, tokens[0], (client) async => client.close(force: true));
    await expectEnded(s);
  });

  test('the sender goes silent mid-file: the receiving ends', () async {
    final s = await ReceiveTestServer.start(bodyIdleLimit: const Duration(milliseconds: 300));
    addTearDown(s.stop);
    final tokens = await s.offer({'a.bin': size, 'b.txt': 4});
    await sendHalf(s, tokens[0], (client) async {
      addTearDown(() => client.close(force: true));
    });
    await expectEnded(s);
  });

  test('a file of another size than offered ends the receiving', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final tokens = await s.offer({'a.txt': 9, 'b.txt': 4});
    expect(await s.upload(tokens[0], [1, 2, 3, 4]), HttpStatus.badRequest);
    await expectEnded(s);
  });

  test('a batch that breaks off leaves a send started since, and its cancel', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final tokens = await s.offer({'a.txt': 9});
    final progress = TransferProgressService()
      ..startBatch(1, targetDeviceId: 'c')
      ..cancelTransfer();
    expect(await s.upload(tokens[0], [1, 2, 3, 4]), HttpStatus.badRequest);
    expect(progress.isTransferring, isTrue);
    expect(progress.isCancelled, isTrue, reason: 'the cancelled files would be sent');
  });

  test('a send cancelled while a batch comes in stays cancelled when that batch breaks off',
      () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final progress = TransferProgressService()..startBatch(1, targetDeviceId: 'c');
    final tokens = await s.offer({'a.txt': 9});
    progress.cancelTransfer();
    expect(await s.upload(tokens[0], [1, 2, 3, 4]), HttpStatus.badRequest);
    expect(progress.isCancelled, isTrue, reason: 'the cancelled files would be sent');
  });

  test('cancelled while the sender is silent: the rest of the batch is refused', () async {
    final s = await ReceiveTestServer.start(bodyIdleLimit: const Duration(milliseconds: 300));
    addTearDown(s.stop);
    final tokens = await s.offer({'a.bin': size, 'b.txt': 4});
    await sendHalf(s, tokens[0], (client) async {
      addTearDown(() => client.close(force: true));
      TransferProgressService().cancelReceive();
    });
    await expectEnded(s);
    // The screen ends at once; the silent file only at its idle limit.
    await _until(() => s.tempDir.listSync().isEmpty);
    expect(await s.upload(tokens[1], [1, 2, 3, 4]), HttpStatus.forbidden);
    expect(s.saved(), isEmpty);
  });

  test('a batch that breaks off leaves the progress of a later one', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final broken = await s.offer({'a.txt': 9});
    final alsoBroken = await s.offer({'d.txt': 9});
    final good = await s.offer({'b.txt': 4, 'c.txt': 4});
    final status = await s.upload(good[0], [1, 2, 3, 4], midway: () async {
      await s.uploadStarted();
      expect(await s.upload(broken[0], [1, 2, 3, 4]), HttpStatus.badRequest);
      expect(TransferProgressService().isTransferring, isTrue);
    });
    expect(status, HttpStatus.ok);
    // Between two files nothing of the later batch moves.
    expect(await s.upload(alsoBroken[0], [1, 2, 3, 4]), HttpStatus.badRequest);
    expect(TransferProgressService().isTransferring, isTrue);
    expect(await s.upload(good[1], [1, 2, 3, 4]), HttpStatus.ok);
    expect(TransferProgressService().isTransferring, isFalse);
  });

  test('the sender disappears between two files: the receiving ends', () async {
    final s = await ReceiveTestServer.start(batchIdleLimit: const Duration(milliseconds: 400));
    addTearDown(s.stop);
    final tokens = await s.offer({'a.txt': 4, 'b.txt': 4});
    expect(await s.upload(tokens[0], [1, 2, 3, 4]), HttpStatus.ok);
    expect(TransferProgressService().isTransferring, isTrue);
    await _until(() => !TransferProgressService().isTransferring);
    expect(TransferProgressService().isTransferring, isFalse);
  });

  test('a file that takes longer than the idle limit is not cut', () async {
    final s = await ReceiveTestServer.start(batchIdleLimit: const Duration(milliseconds: 100));
    addTearDown(s.stop);
    final tokens = await s.offer({'a.txt': 4});
    final status = await s.upload(tokens[0], [1, 2, 3, 4], midway: () async {
      await s.uploadStarted();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(TransferProgressService().isTransferring, isTrue);
    });
    expect(status, HttpStatus.ok);
    expect(s.saved(), ['a.txt']);
  });

  test('a cancel between two files ends the batch at once', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final tokens = await s.offer({'a.txt': 4, 'b.txt': 4});
    expect(await s.upload(tokens[0], [1, 2, 3, 4]), HttpStatus.ok);
    await _until(() => false, const Duration(milliseconds: 50));
    TransferProgressService().cancelReceive();
    expect(TransferProgressService().isTransferring, isFalse);
    expect(await s.upload(tokens[1], [1, 2, 3, 4]), 499,
        reason: 'its sender says cancelled, not failed');
    expect(s.saved(), ['a.txt']);
  });

  test('a cancel stops the file that moves, though a later idle batch is the one shown', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final moving = await s.offer({'a.txt': 4});
    final status = await s.upload(moving[0], [1, 2, 3, 4], midway: () async {
      await s.uploadStarted();
      final idle = await s.offer({'b.txt': 4});
      TransferProgressService().cancelReceive();
      expect(await s.upload(idle[0], [1, 2, 3, 4]), 499);
    });
    expect(status, 499);
    expect(s.saved(), isEmpty);
    expect(TransferProgressService().isTransferring, isFalse);
  });

  test('a cancel stops both files when two batches move', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final a = await s.offer({'a.txt': 4});
    final b = await s.offer({'b.txt': 4});
    late final int second;
    final first = await s.upload(b[0], [1, 2, 3, 4], midway: () async {
      await s.uploadStarted();
      second = await s.upload(a[0], [1, 2, 3, 4], midway: () async {
        await _until(() => s.tempDir.listSync().length == 2);
        TransferProgressService().cancelReceive();
      });
    });
    expect([first, second], [499, 499]);
    expect(s.saved(), isEmpty);
    expect(TransferProgressService().isTransferring, isFalse);
  });

  test('a cancel ends every open batch, one between two files too', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final waiting = await s.offer({'a.txt': 4, 'b.txt': 4});
    expect(await s.upload(waiting[0], [1, 2, 3, 4]), HttpStatus.ok);
    final shown = await s.offer({'c.txt': 4});
    final status = await s.upload(shown[0], [1, 2, 3, 4], midway: () async {
      await s.uploadStarted();
      TransferProgressService().cancelReceive();
    });
    expect(status, 499);
    expect(await s.upload(waiting[1], [1, 2, 3, 4]), 499);
    expect(s.saved(), ['a.txt']);
  });

  test('the batch shown ends first: the other one breaking off ends what is left on screen',
      () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final other = await s.offer({'a.bin': size});
    final shown = await s.offer({'b.txt': 4});
    expect(await s.upload(shown[0], [1, 2, 3, 4]), HttpStatus.ok);
    await sendHalf(s, other[0], (client) async => client.close(force: true));
    await _until(() => !TransferProgressService().isTransferring);
    expect(TransferProgressService().isTransferring, isFalse);
  });

  test('a cancel ends a batch whose progress another one has already cleared', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final a = await s.offer({'a1.txt': 4, 'a2.txt': 4});
    final b = await s.offer({'b1.txt': 4, 'b2.txt': 4});
    expect(await s.upload(a[0], [1, 2, 3, 4]), HttpStatus.ok);
    expect(await s.upload(b[0], [1, 2, 3, 4]), HttpStatus.ok);
    final status = await s.upload(b[1], [1, 2, 3, 4], midway: () async {
      await s.uploadStarted();
      TransferProgressService().cancelReceive();
    });
    expect(status, 499);
    expect(await s.upload(a[1], [1, 2, 3, 4]), 499);
    expect(s.saved(), ['a1.txt', 'b1.txt']);
  });

  test('a send started after a cancel stays on screen when the cancelled file ends', () async {
    final s = await ReceiveTestServer.start(bodyIdleLimit: const Duration(milliseconds: 300));
    addTearDown(s.stop);
    final tokens = await s.offer({'a.bin': size});
    await sendHalf(s, tokens[0], (client) async => addTearDown(() => client.close(force: true)));
    final progress = TransferProgressService()
      ..cancelReceive()
      ..startBatch(1, targetDeviceId: 'c');
    await _until(() => s.tempDir.listSync().isEmpty);
    await _until(() => false, const Duration(milliseconds: 50));
    expect(progress.isSending, isTrue);
    expect(progress.isTransferring, isTrue);
  });

  test('no folder to receive into: the sender is told, and the receiving ends', () async {
    final s = await ReceiveTestServer.start(
        tempFolder: () async => throw const FileSystemException('disk gone'));
    addTearDown(s.stop);
    final tokens = await s.offer({'a.txt': 4});
    expect(await s.upload(tokens[0], [1, 2, 3, 4]), HttpStatus.internalServerError);
    expect(TransferProgressService().isTransferring, isFalse);
  });
}

/// Waits for [done], up to [limit]; the caller checks what it waited for.
Future<void> _until(bool Function() done,
    [Duration limit = const Duration(seconds: 5)]) async {
  final deadline = DateTime.now().add(limit);
  while (!done() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 10));
  }
}
