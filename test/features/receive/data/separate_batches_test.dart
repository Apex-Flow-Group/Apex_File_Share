import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:apex_file_share/core/protocol/apex_protocol.dart';
import 'package:apex_file_share/features/chat/logic/block_list.dart';
import 'package:apex_file_share/features/chat/logic/chat_key.dart';
import 'package:apex_file_share/features/identity/pin_store.dart';
import 'package:apex_file_share/features/send/data/send_http.dart';
import 'package:apex_file_share/models/device.dart';
import 'package:apex_file_share/services/transfer_progress_service.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../identity/tls_peer.dart';
import 'receive_test_server.dart';

/// Each batch has its own count, cancel and end, and both sides learn how it
/// ended.
void main() {
  setUpAll(loadPeers);
  final progress = TransferProgressService();
  const bytes = [1, 2, 3, 4];
  late List<String> notices;

  setUp(() {
    notices = [];
    final sub = progress.receiveBrokenOff.listen(notices.add);
    addTearDown(sub.cancel);
  });

  Future<void> until(bool Function() done) async {
    for (var i = 0; i < 500 && !done(); i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
  }

  Future<List<OutgoingFile>> files(Map<String, int> sizes) async {
    final dir = await Directory.systemTemp.createTemp('apex_separate_');
    addTearDown(() => dir.delete(recursive: true));
    return [
      for (final e in sizes.entries)
        (
          path: (File('${dir.path}/${e.key}')..writeAsBytesSync(List.filled(e.value, 7))).path,
          name: e.key,
          size: e.value
        ),
    ];
  }

  Device target(int port) => Device(
      id: 't', name: 'Receiver', type: 'desktop', ip: '127.0.0.1', port: port, fingerprint: testReceiver.fingerprint);

  SendHttp sender({Duration? stallLimit}) => SendHttp(
      getContext: senderContext,
      getLocalName: () => 'Test Phone',
      getLocalId: () => 'test-phone',
      stallLimit: stallLimit ?? const Duration(seconds: 60));

  // Far more than the socket buffers hold: the sender is still writing.
  const big = 64 * 1024 * 1024;

  test('two batches at once count their own files', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final a = await s.offer({'a1.txt': 4, 'a2.txt': 4, 'a3.txt': 4});
    final b = await s.offer({'b1.txt': 4});
    await s.upload(a[0], bytes);
    await s.upload(b[0], bytes);
    await s.upload(a[1], bytes);
    expect(progress.isTransferring, isTrue);
    await s.upload(a[2], bytes);
    expect([for (final e in s.received) (e.fileName, e.batchIndex, e.batchTotal, e.isLastInBatch)], [
      ('a1.txt', 1, 3, false),
      ('b1.txt', 1, 1, true),
      ('a2.txt', 2, 3, false),
      ('a3.txt', 3, 3, true),
    ]);
    expect(progress.isTransferring, isFalse);
    expect(notices, isEmpty);
  });

  test('the sender of a big file reads that the receiving user cancelled', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final outcome = sender().sendFiles(await files({'big.bin': big}), target(s.port));
    await until(() => progress.receiving?.progress != null);
    progress.cancelReceive();
    expect(await outcome, SendOutcome.cancelled);
    expect(s.saved(), isEmpty);
    expect(notices, isEmpty, reason: 'the user here cancelled it');
  });

  test('the sender of a big file reads a block as a refusal, and the receiving ends', () async {
    final blocks = BlockList(PinStore.memory());
    final s = await ReceiveTestServer.start(blocks: blocks);
    addTearDown(s.stop);
    final outcome = sender().sendFiles(await files({'big.bin': big}), target(s.port));
    await until(() => progress.receiving?.progress != null);
    blocks.block(chatPeer(testSender.fingerprint, 'test-phone', '127.0.0.1'));
    expect(progress.receiving, isNull);
    expect(await outcome, SendOutcome.declined);
    expect(notices, isEmpty);
  });

  test('a block between two files ends the receiving at once', () async {
    final blocks = BlockList(PinStore.memory());
    final s = await ReceiveTestServer.start(blocks: blocks);
    addTearDown(s.stop);
    final tokens = await s.offer({'a.txt': 4, 'b.txt': 4});
    await s.upload(tokens[0], bytes);
    expect(progress.isTransferring, isTrue);
    blocks.block(chatPeer(testSender.fingerprint, 'test-phone', '127.0.0.1'));
    expect(progress.isTransferring, isFalse);
  });

  test('a cancel between two files is told to the receiver, and an empty next file is not saved',
      () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final outcome = await sender().sendFiles(
        await files({'a.txt': 4, 'empty.txt': 0}), target(s.port),
        onDelivered: (_) => progress.cancelTransfer());
    expect(outcome, SendOutcome.cancelled);
    await until(() => notices.isNotEmpty);
    expect(progress.isTransferring, isFalse);
    expect(notices, ['Test Phone']);
    expect(s.saved(), ['a.txt']);
  });

  test('a cancel while the receiver takes nothing stops the send at once', () async {
    final frozen = await _FrozenReceiver.start();
    addTearDown(frozen.stop);
    final outcome = sender().sendFiles(await files({'big.bin': big}), target(frozen.port));
    await until(() => frozen.uploading);
    await Future<void>.delayed(const Duration(milliseconds: 300));
    progress.cancelTransfer();
    expect(await outcome.timeout(const Duration(seconds: 5)), SendOutcome.cancelled);
  });

  test('a receiver that takes nothing any more fails the send', () async {
    final frozen = await _FrozenReceiver.start();
    addTearDown(frozen.stop);
    final outcome = sender(stallLimit: const Duration(milliseconds: 500))
        .sendFiles(await files({'big.bin': big}), target(frozen.port));
    expect(await outcome.timeout(const Duration(seconds: 20)), SendOutcome.failed);
    expect(progress.isTransferring, isFalse);
  });

  test('a receiver that never answers a whole file fails the send', () async {
    final frozen = await _FrozenReceiver.start(reads: true);
    addTearDown(frozen.stop);
    final outcome = sender(stallLimit: const Duration(milliseconds: 500))
        .sendFiles(await files({'a.txt': 4}), target(frozen.port));
    expect(await outcome.timeout(const Duration(seconds: 20)), SendOutcome.failed);
    expect(progress.isTransferring, isFalse);
  });

  test('a cancel while the other user is asked withdraws the question', () async {
    final s = await ReceiveTestServer.start(decide: (_) => null);
    addTearDown(s.stop);
    final outcome = sender().sendFiles(await files({'a.txt': 4}), target(s.port));
    await until(() => s.shown.isNotEmpty);
    progress.cancelTransfer();
    expect(await outcome.timeout(const Duration(seconds: 2)), SendOutcome.cancelled);
    expect(s.shown.single.isClosed, isTrue);
    expect(progress.isTransferring, isFalse);
  });

  test('a cancel before the question is shown: it is never shown', () async {
    final checking = Completer<void>();
    final s = await ReceiveTestServer.start(checking: checking.future);
    addTearDown(s.stop);
    final outcome = sender().sendFiles(await files({'a.txt': 4}), target(s.port));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    progress.cancelTransfer();
    await Future<void>.delayed(const Duration(milliseconds: 300));
    checking.complete();
    expect(await outcome.timeout(const Duration(seconds: 2)), SendOutcome.cancelled);
    expect(s.shown, isEmpty);
    expect(progress.isTransferring, isFalse);
  });

  test('a cancel after the last byte reads what became of the file', () async {
    final server = await bindReceiver();
    addTearDown(() => server.close(force: true));
    server.listen((req) async {
      final offered = req.uri.path == ApexProtocol.offerPath;
      await req.drain<void>();
      if (!offered) {
        progress.cancelTransfer();
        await Future<void>.delayed(const Duration(milliseconds: 300));
      }
      req.response.write(jsonEncode(offered ? {'accepted': true, 'tokens': ['t']} : {'success': true}));
      await req.response.close();
    });
    final outcome = sender().sendFiles(await files({'a.txt': 4}), target(server.port));
    expect(await outcome.timeout(const Duration(seconds: 8)), SendOutcome.sent);
  });

  test('accepted after the sender gave up waiting: the receiver is told nothing comes', () async {
    final server = await bindReceiver();
    addTearDown(() => server.close(force: true));
    final accept = Completer<void>();
    final told = Completer<String?>();
    server.listen((req) async {
      final body = await utf8.decodeStream(req);
      if (req.uri.path == ApexProtocol.uploadPath) {
        told.complete(req.headers.value(ApexProtocol.tokenHeader));
      } else if (!body.contains('withdraw')) {
        await accept.future;
        req.response.write(jsonEncode({'accepted': true, 'tokens': ['late']}));
      }
      await req.response.close();
    });
    final outcome = sender().sendFiles(await files({'a.txt': 4}), target(server.port));
    await Future<void>.delayed(const Duration(milliseconds: 300));
    progress.cancelTransfer();
    expect(await outcome.timeout(const Duration(seconds: 8)), SendOutcome.cancelled);
    accept.complete();
    expect(await told.future.timeout(const Duration(seconds: 5)), 'late');
  });

  test('a device whose batches keep breaking off is asked about again', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    for (var i = 0; i < 3; i++) {
      final tokens = await s.offer({'a.txt': 9});
      expect(await s.upload(tokens[0], bytes), HttpStatus.badRequest);
    }
    expect(s.shown, hasLength(1), reason: 'a lost network does not ask each time');
    await s.offer({'a.txt': 4});
    expect(s.shown, hasLength(2));
  });

  test('a sender that disappears is said once', () async {
    final s = await ReceiveTestServer.start(batchIdleLimit: const Duration(milliseconds: 200));
    addTearDown(s.stop);
    final tokens = await s.offer({'a.txt': 4, 'b.txt': 4});
    await s.upload(tokens[0], bytes);
    await until(() => notices.isNotEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 400));
    expect(notices, ['Test Phone']);
  });

  test('a receiving that ends does not touch a send, nor the send a receiving', () async {
    final s = await ReceiveTestServer.start();
    addTearDown(s.stop);
    final send = progress.startBatch(1, targetDeviceId: 'c');
    final tokens = await s.offer({'a.txt': 4, 'b.txt': 4});
    await s.upload(tokens[0], bytes);
    expect(progress.targetDeviceId, 'c');
    send.end();
    expect(progress.receiving?.currentFileIndex, 1);
    await s.upload(tokens[1], bytes);
    expect(progress.isTransferring, isFalse);
  });
}

/// Accepts an offer, then freezes at the file: it reads nothing, or reads it
/// all and never answers.
class _FrozenReceiver {
  _FrozenReceiver(this._server);
  final HttpServer _server;
  final _held = <StreamSubscription<void>>[];
  bool uploading = false;
  int get port => _server.port;

  static Future<_FrozenReceiver> start({bool reads = false}) async {
    final f = _FrozenReceiver(await bindReceiver());
    f._server.listen((req) async {
      if (req.uri.path.endsWith('offer')) {
        await req.drain<void>();
        req.response.write('{"accepted":true,"tokens":["a"]}');
        await req.response.close();
        return;
      }
      if (req.contentLength < 0) {
        // Asked why it stopped.
        req.response.statusCode = HttpStatus.forbidden;
        await req.response.close();
        return;
      }
      f.uploading = true;
      final sub = req.listen((_) {});
      if (!reads) {
        sub.pause();
      }
      f._held.add(sub);
    });
    return f;
  }

  Future<void> stop() => _server.close(force: true);
}
