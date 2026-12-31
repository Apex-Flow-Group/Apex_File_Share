import 'dart:convert';
import 'dart:io';

import 'package:apex_file_share/core/nearby_transfer.dart';
import 'package:apex_file_share/core/protocol/apex_protocol.dart';
import 'package:apex_file_share/core/protocol/nearby_messages.dart';
import 'package:apex_file_share/services/transfer_progress_service.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nearby_connections/nearby_connections.dart';

/// Nearby and the network receive through separate doors but show one
/// receiving, with one cancel for both.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('nearby_connections');
  const phone = 'ep1';
  final progress = TransferProgressService();
  late List<Map<String, Object?>> answers;
  late List<String> calls;
  late List<String> saved;
  late NearbyTransfer nearby;
  late Directory dir;

  setUp(() async {
    progress.clearProgress();
    answers = [];
    calls = [];
    saved = [];
    dir = await Directory.systemTemp.createTemp('apex_nearby_cancel_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call.method);
      if (call.method == 'sendPayload') {
        final bytes = (call.arguments as Map)['bytes'] as Uint8List;
        answers.add((jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>());
      }
      return null;
    });
    nearby = NearbyTransfer(
      getLocalName: () => 'Me',
      onFileReceived: (_) {},
      onConnectionRequest: (r) => r.onResponse(true),
      place: (temp, name) async {
        saved.add(name);
        return temp.path;
      },
      discoveredDevices: {},
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel, null);
    progress.clearProgress();
    await dir.delete(recursive: true);
  });

  Future<List<String>> offer(List<String> names) async {
    await nearby.door.onMessage(phone, {
      'type': NearbyMessage.offer,
      'version': ApexProtocol.version,
      'name': 'Phone',
      'files': [for (final n in names) {'name': n, 'size': 4}],
    });
    return (answers.last['tokens']! as List).cast<String>();
  }

  Future<void> begin(String token, int id) async {
    await nearby.door.onMessage(phone, {'type': NearbyMessage.file, 'token': token, 'payload_id': id});
    final file = File('${dir.path}/$id')..writeAsBytesSync([1, 2, 3, 4]);
    nearby.onPayloadReceived(phone, Payload(id: id, type: PayloadType.FILE, uri: file.uri.toString()));
    await pumpEventQueue();
  }

  Future<void> update(int id, PayloadStatus status) async {
    nearby.onPayloadTransferUpdate(
        phone, PayloadTransferUpdate(id: id, bytesTransferred: 2, totalBytes: 4, status: status));
    // Real file work follows the last update.
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }

  test('a file that is not cancelled is saved', () async {
    final tokens = await offer(['a.txt']);
    await begin(tokens[0], 1);
    await update(1, PayloadStatus.IN_PROGRESS);
    await update(1, PayloadStatus.SUCCESS);
    expect(saved, ['a.txt']);
  });

  test('a cancel stops the Nearby file though another batch is the one shown', () async {
    final tokens = await offer(['a.txt', 'b.txt']);
    await begin(tokens[0], 1);
    await update(1, PayloadStatus.IN_PROGRESS);
    // A batch from the network is accepted, then the user cancels.
    final network = Object();
    progress.startReceive(senderDeviceName: 'PC', owner: network);
    progress.cancelReceive();
    progress.endReceive(network);
    await update(1, PayloadStatus.IN_PROGRESS);
    await update(1, PayloadStatus.SUCCESS);
    expect(saved, isEmpty);
    expect(calls, contains('cancelPayload'));
    expect(nearby.door.expectsFile(phone), isFalse, reason: 'the rest of the batch is refused too');
    expect(progress.isTransferring, isFalse);
  });

  test('a file whose last update comes after the cancel is not saved', () async {
    final tokens = await offer(['a.txt']);
    await begin(tokens[0], 1);
    await update(1, PayloadStatus.IN_PROGRESS);
    progress.cancelReceive();
    await update(1, PayloadStatus.SUCCESS);
    expect(saved, isEmpty);
    expect(File('${dir.path}/1').existsSync(), isFalse);
    expect(progress.isTransferring, isFalse);
  });

  test('a cancelled file still moving leaves a batch accepted since', () async {
    final old = await offer(['a.txt']);
    await begin(old[0], 1);
    await update(1, PayloadStatus.IN_PROGRESS);
    progress.cancelReceive();
    final tokens = await offer(['b.txt']);
    await update(1, PayloadStatus.IN_PROGRESS);
    await begin(tokens[0], 2);
    await update(2, PayloadStatus.SUCCESS);
    expect(saved, ['b.txt']);
  });

  test('a cancel after the last byte and before saving still stops the file', () async {
    final tokens = await offer(['a.txt', 'b.txt']);
    final file = File('${dir.path}/1')..writeAsBytesSync([1, 2, 3, 4]);
    nearby.onPayloadReceived(phone, Payload(id: 1, type: PayloadType.FILE, uri: file.uri.toString()));
    await pumpEventQueue();
    // The bytes are all here, but which file they are is announced later.
    await update(1, PayloadStatus.SUCCESS);
    progress.cancelReceive();
    await nearby.door.onMessage(phone, {'type': NearbyMessage.file, 'token': tokens[0], 'payload_id': 1});
    await Future<void>.delayed(const Duration(milliseconds: 100));
    expect(saved, isEmpty);
    expect(file.existsSync(), isFalse);
    expect(nearby.door.expectsFile(phone), isFalse);
  });

  test('a cancel does not end a batch accepted after it', () async {
    progress.cancelReceive();
    final tokens = await offer(['a.txt']);
    await begin(tokens[0], 1);
    await update(1, PayloadStatus.IN_PROGRESS);
    await update(1, PayloadStatus.SUCCESS);
    expect(saved, ['a.txt']);
  });
}
