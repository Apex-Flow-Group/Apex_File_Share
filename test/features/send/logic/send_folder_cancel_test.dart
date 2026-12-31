import 'dart:async';
import 'dart:io';

import 'package:apex_file_share/core/apex_core.dart';
import 'package:apex_file_share/features/chat/logic/chat_key.dart';
import 'package:apex_file_share/features/chat/logic/chat_store.dart';
import 'package:apex_file_share/features/send/data/send_http.dart';
import 'package:apex_file_share/features/send/logic/send_folder.dart';
import 'package:apex_file_share/models/device.dart';
import 'package:apex_file_share/services/transfer_progress_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a cancel while the folder is zipped sends nothing, whatever starts meanwhile', () async {
    final root = await Directory.systemTemp.createTemp('apex_zip_cancel_');
    addTearDown(() => root.delete(recursive: true));
    final folder = Directory('${root.path}${Platform.pathSeparator}photos')..createSync();
    File('${folder.path}/a.txt').writeAsStringSync('x');
    const channel = MethodChannel('plugins.flutter.io/path_provider');
    final messenger = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
      ..setMockMethodCallHandler(channel, (_) async => root.path);
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));

    final svc = TransferProgressService();
    addTearDown(svc.clearProgress);
    const device = Device(id: 'pc', name: 'PC', type: 'desktop', ip: '127.0.0.1', port: 1);
    final sending = sendFolderZipped(folder.path, device);
    expect(svc.targetDeviceId, 'pc', reason: 'other cards are busy while it zips');
    svc.cancelTransfer();
    expect((await sending).outcome, SendOutcome.cancelled);
    final other = svc.startBatch(1, targetDeviceId: 'pc');
    expect(other.isCancelled, isFalse);
    for (var i = 0; i < 300 && root.listSync().length > 1; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(root.listSync().map((e) => e.path), [folder.path], reason: 'the zip is removed');
    other.end();

    // Between the zip and its sending: the batch of the first is still open.
    final late = await sendFolderZipped(folder.path, device,
        onZipped: () => Timer.run(svc.cancelTransfer));
    expect(late.outcome, SendOutcome.cancelled);
    expect(svc.isTransferring, isFalse);
  });

  test('a folder that cannot be zipped is a failed send, not an error', () async {
    const device = Device(id: 'pc', name: 'PC', type: 'desktop', ip: '127.0.0.1', port: 1);
    final sent = await sendFolderZipped('/no/such/folder', device);
    expect(sent.outcome, SendOutcome.failed);
    expect(TransferProgressService().isTransferring, isFalse);
  });

  test('a file that is gone fails the send: the rest is not called everything', () async {
    final dir = await Directory.systemTemp.createTemp('apex_gone_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/a.txt')..writeAsStringSync('x');
    const device = Device(id: 'pc', name: 'PC', type: 'desktop', ip: '127.0.0.1', port: 1);
    expect(await ApexCore.instance.sendFiles([file.path, '${dir.path}/gone.txt'], device), SendOutcome.failed);
    final line = ApexCore.instance.chat.thread(device.chatPeer.key)!.messages.last;
    expect(line.status, ChatStatus.failed);
    expect(line.files, hasLength(2));
  });

  test('a cancel while the sizes are read sends nothing', () async {
    final dir = await Directory.systemTemp.createTemp('apex_sizes_');
    addTearDown(() => dir.delete(recursive: true));
    final file = File('${dir.path}/a.txt')..writeAsStringSync('x');
    const device = Device(id: 'pc', name: 'PC', type: 'desktop', ip: '127.0.0.1', port: 1);
    final sending = ApexCore.instance.sendFiles([file.path], device);
    TransferProgressService().cancelTransfer();
    expect(await sending, SendOutcome.cancelled);
    expect(TransferProgressService().isTransferring, isFalse);
  });

  test('a cancel holds for the send its batch prepares, and for no other', () async {
    final svc = TransferProgressService();
    addTearDown(svc.clearProgress);
    final before = svc.startBatch(1, targetDeviceId: 'pc');
    svc.cancelTransfer();
    expect(svc.startBatch(1, targetDeviceId: 'pc').isCancelled, isFalse);
    final prepared = await before.run(() async {
      await Future<void>.delayed(Duration.zero);
      return svc.startBatch(1, targetDeviceId: 'pc');
    });
    expect(prepared.isCancelled, isTrue);
  });
}
