import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:apex_file_share/core/core_models.dart';
import 'package:apex_file_share/core/nearby_transfer.dart';
import 'package:apex_file_share/core/protocol/apex_protocol.dart';
import 'package:apex_file_share/core/protocol/nearby_messages.dart';
import 'package:apex_file_share/core/protocol/transfer_rules.dart';
import 'package:apex_file_share/features/send/data/send_http.dart' show SendOutcome;
import 'package:apex_file_share/models/device.dart';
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
  late Future<void> Function() beforePlace;
  const sentPayload = 77;
  late List<ConnectionRequest> asked;
  late bool accept;

  setUp(() async {
    progress.clearProgress();
    answers = [];
    calls = [];
    saved = [];
    asked = [];
    accept = true;
    beforePlace = () async {};
    dir = await Directory.systemTemp.createTemp('apex_nearby_cancel_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call.method);
      if (call.method == 'sendPayload') {
        final bytes = (call.arguments as Map)['bytes'] as Uint8List;
        answers.add((jsonDecode(utf8.decode(bytes)) as Map).cast<String, Object?>());
      }
      return call.method == 'sendFilePayload' ? sentPayload : null;
    });
    nearby = NearbyTransfer(
      getLocalName: () => 'Me',
      onFileReceived: (_) {},
      onConnectionRequest: (r) {
        asked.add(r);
        if (accept) {
          r.onResponse(true);
        }
      },
      stopGrace: const Duration(milliseconds: 300),
      place: (temp, name) async {
        await beforePlace();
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

  Future<void> stop() async {
    nearby.onPayloadReceived(
        phone,
        Payload(
            id: 9,
            type: PayloadType.BYTES,
            bytes: Uint8List.fromList(utf8.encode(jsonEncode({'type': NearbyMessage.stop})))));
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
    final network = progress.startReceive(senderDeviceName: 'PC');
    progress.cancelReceive();
    network.end();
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

  group('the sender stops', () {
    late List<String> notices;
    setUp(() {
      notices = [];
      final sub = progress.receiveBrokenOff.listen(notices.add);
      addTearDown(sub.cancel);
    });

    test('it disconnects between two files: the receiving ends, and says so', () async {
      final tokens = await offer(['a.txt', 'b.txt']);
      await begin(tokens[0], 1);
      await update(1, PayloadStatus.SUCCESS);
      expect(progress.isTransferring, isTrue);
      nearby.forget(phone);
      await pumpEventQueue();
      expect(progress.isTransferring, isFalse);
      expect(notices, ['Phone']);
      expect(saved, ['a.txt']);
    });

    test('its user cancels between two files: the receiving ends', () async {
      final tokens = await offer(['a.txt', 'b.txt']);
      await begin(tokens[0], 1);
      await update(1, PayloadStatus.SUCCESS);
      await stop();
      expect(progress.isTransferring, isFalse);
      expect(notices, ['Phone']);
      expect(nearby.door.expectsFile(phone), isFalse);
    });

    test('a file sent whole just before the stop is still saved', () async {
      final tokens = await offer(['a.txt', 'b.txt']);
      await begin(tokens[0], 1);
      await stop();
      await update(1, PayloadStatus.SUCCESS);
      expect(saved, ['a.txt']);
      expect(notices, ['Phone'], reason: 'the second one did not come');
      expect(progress.isTransferring, isFalse);
    });

    test('a file that goes on after the stop is stopped here, not written unseen', () async {
      final tokens = await offer(['a.txt', 'b.txt']);
      await begin(tokens[0], 1);
      await stop();
      await Future<void>.delayed(const Duration(milliseconds: 400));
      expect(calls, contains('cancelPayload'));
      expect(progress.isTransferring, isFalse);
    });

    test('it cancels while the user is asked: the question is withdrawn', () async {
      accept = false;
      final answered = nearby.door.onMessage(phone, {
        'type': NearbyMessage.offer,
        'version': ApexProtocol.version,
        'name': 'Phone',
        'files': [{'name': 'a.txt', 'size': 4}],
      });
      await pumpEventQueue();
      expect(asked.single.isClosed, isFalse);
      await stop();
      await answered;
      expect(asked.single.isClosed, isTrue);
      expect(progress.isTransferring, isFalse);
    });

    test('the next question stays while the last file is still being saved', () async {
      final copying = Completer<void>();
      beforePlace = () => copying.future;
      final tokens = await offer(['a.txt']);
      await begin(tokens[0], 1);
      await update(1, PayloadStatus.SUCCESS);
      accept = false;
      final next = nearby.door.onMessage(phone, {
        'type': NearbyMessage.offer,
        'version': ApexProtocol.version,
        'name': 'Phone',
        'files': [{'name': 'b.txt', 'size': 4}],
      });
      await pumpEventQueue();
      copying.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(progress.isTransferring, isFalse);
      expect(asked.last.isClosed, isFalse);
      asked.last.onResponse(true);
      await next;
      expect(answers.last['accepted'], isTrue);
    });

    test('a cancel reaches the older batch of the same phone too', () async {
      final a = await offer(['a.txt', 'c.txt']);
      await begin(a[0], 1);
      await update(1, PayloadStatus.IN_PROGRESS);
      await offer(['b.txt']);
      progress.cancelReceive();
      await pumpEventQueue();
      await update(1, PayloadStatus.SUCCESS);
      expect(saved, isEmpty);
      expect(calls, contains('cancelPayload'));
    });

    test('it disconnects while the last file is being saved: saved, and no notice', () async {
      final copying = Completer<void>();
      beforePlace = () => copying.future;
      final tokens = await offer(['a.txt']);
      await begin(tokens[0], 1);
      await update(1, PayloadStatus.SUCCESS);
      nearby.forget(phone);
      copying.complete();
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(saved, ['a.txt']);
      expect(progress.isTransferring, isFalse);
      expect(notices, isEmpty);
    });

    test('a file that fails ends the batch', () async {
      final tokens = await offer(['a.txt', 'b.txt']);
      await begin(tokens[0], 1);
      await update(1, PayloadStatus.FAILURE);
      expect(progress.isTransferring, isFalse);
      expect(notices, ['Phone']);
    });
  });

  group('sending', () {
    const target = Device(id: 'n', name: 'Phone', type: 'phone', endpointId: phone);

    Future<Future<SendOutcome>> start(List<String> names) async {
      nearby.connectedEndpoints.add(phone);
      final files = [
        for (final n in names)
          (path: (File('${dir.path}/$n')..writeAsBytesSync([1, 2, 3, 4])).path, name: n, size: 4),
      ];
      final outcome = nearby.sendBatch(files, target);
      await pumpEventQueue();
      nearby.onPayloadReceived(
          phone,
          Payload(
              id: 8,
              type: PayloadType.BYTES,
              bytes: Uint8List.fromList(utf8.encode(jsonEncode({
                'type': NearbyMessage.answer,
                'id': answers.last['id'],
                'accepted': true,
                'tokens': [for (final n in names) 't$n'],
              })))));
      await pumpEventQueue();
      return outcome;
    }

    test('a cancel stops the file that moves, and tells the other phone', () async {
      final outcome = await start(['a.txt', 'b.txt']);
      progress.cancelTransfer();
      expect(await outcome, SendOutcome.cancelled);
      expect(calls, contains('cancelPayload'));
      expect(answers.last['type'], NearbyMessage.stop);
      expect(progress.isTransferring, isFalse);
    });

    test('a cancel while the other user is asked ends the send at once', () async {
      nearby.connectedEndpoints.add(phone);
      final file = File('${dir.path}/a.txt')..writeAsBytesSync([1, 2, 3, 4]);
      final outcome = nearby.sendBatch([(path: file.path, name: 'a.txt', size: 4)], target);
      await pumpEventQueue();
      progress.cancelTransfer();
      expect(await outcome.timeout(const Duration(seconds: 2)), SendOutcome.cancelled);
      expect(answers.last['type'], NearbyMessage.stop);
      expect(progress.isTransferring, isFalse);
    });

    test('more files than the limit are refused before the other user is asked', () async {
      final files = [for (var i = 0; i <= TransferRules.maxFilesPerBatch; i++) (path: '/x', name: 'x', size: 1)];
      expect(await nearby.sendBatch(files, target), SendOutcome.tooManyFiles);
      expect(calls, isEmpty);
    });

    test('a late answer to a cancelled offer is no answer to the next', () async {
      nearby.connectedEndpoints.add(phone);
      final file = File('${dir.path}/a.txt')..writeAsBytesSync([1, 2, 3, 4]);
      final files = [(path: file.path, name: 'a.txt', size: 4)];
      final first = nearby.sendBatch(files, target);
      await pumpEventQueue();
      final firstId = answers.last['id'];
      progress.cancelTransfer();
      await first;
      void answer(Object? id, String error) => nearby.onPayloadReceived(
          phone,
          Payload(
              id: 8,
              type: PayloadType.BYTES,
              bytes: Uint8List.fromList(utf8.encode(jsonEncode(
                  {'type': NearbyMessage.answer, 'id': id, 'accepted': false, 'error': error})))));
      final second = nearby.sendBatch(files, target);
      await pumpEventQueue();
      final secondId = answers.last['id'];
      answer(firstId, NearbyMessage.busy);
      answer(secondId, 'tooManyFiles');
      expect(await second, SendOutcome.tooManyFiles);
    });

    test('the other user cancels: the sender reads cancelled, and sends no more', () async {
      final outcome = await start(['a.txt', 'b.txt']);
      await update(sentPayload, PayloadStatus.CANCELED);
      expect(await outcome, SendOutcome.cancelled);
      expect(calls.where((c) => c == 'sendFilePayload'), hasLength(1));
    });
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
