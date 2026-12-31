import 'dart:async';

import 'package:apex_file_share/l10n/app_delegates.dart';
import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/mobile/widgets/tabs/receive_tab.dart';
import 'package:apex_file_share/mobile/widgets/tabs/send_tab.dart';
import 'package:apex_file_share/models/device.dart';
import 'package:apex_file_share/models/transfer_progress.dart';
import 'package:apex_file_share/services/transfer_progress_service.dart';
import 'package:apex_file_share/shared/search_radar.dart';
import 'package:apex_file_share/tv/widgets/tabs/tv_receive_tab.dart';
import 'package:apex_file_share/tv/widgets/tabs/tv_send_tab.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A screen with nothing moving on it asks for no frames. A controller left
/// repeating redraws the whole window on every one, seen or not: on Linux
/// that held most of a core for as long as the app was open.
void main() {
  const pc = Device(
      id: 'p', name: 'Office PC', type: 'desktop', ip: '192.168.8.97', port: 4000);

  Widget app(Widget child) => MaterialApp(
        locale: const Locale('ar'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: child),
      );

  Widget phoneSend({List<Device> devices = const [], bool running = true, bool failed = false}) =>
      SendTab(
          devices: devices,
          pinnedDevices: const [],
          isRunning: running,
          startFailed: failed,
          onRetry: () {},
          isPinned: (_) => false,
          onPin: (_) async {},
          onUnpin: (_) async {});
  Widget tvSend({List<Device> devices = const [], bool running = true, bool failed = false}) =>
      TVSendTab(
          devices: devices,
          pinnedDevices: const [],
          isRunning: running,
          startFailed: failed,
          onRetry: () {},
          isPinned: (_) => false,
          onPin: (_) async {},
          onUnpin: (_) async {});
  Widget phoneReceive() => ReceiveTab(
      localDevice: pc, isRunning: true, startFailed: false, onRetry: () {});
  Widget tvReceive() => TVReceiveTab(
      localDevice: pc, isRunning: true, startFailed: false, onRetry: () {});

  Future<void> settle(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(seconds: 2));
    await tester.pump(const Duration(seconds: 2));
  }

  /// Whether something asks for a frame, by a ticker or by a timer.
  Future<bool> moves(WidgetTester tester) async {
    if (tester.binding.transientCallbackCount > 0) {
      return true;
    }
    await tester.binding.delayed(const Duration(milliseconds: 500));
    return tester.binding.hasScheduledFrame;
  }

  Future<void> expectStill(WidgetTester tester) async =>
      expect(await moves(tester), isFalse, reason: 'something still moves');

  final still = <String, Widget Function()>{
    'phone send, a device listed': () => phoneSend(devices: const [pc]),
    'TV send, a device listed': () => tvSend(devices: const [pc]),
    'phone send, start failed': () => phoneSend(running: false, failed: true),
    'TV send, start failed': () => tvSend(running: false, failed: true),
    'phone receive, ready': phoneReceive,
    'TV receive, ready': tvReceive,
  };
  for (final MapEntry(key: name, value: tab) in still.entries) {
    testWidgets('$name: nothing animates', (tester) async {
      await tester.pumpWidget(app(tab()));
      await settle(tester);
      await expectStill(tester);
    });
  }

  for (final MapEntry(key: name, value: tab)
      in {'phone': phoneSend, 'TV': tvSend}.entries) {
    testWidgets('$name: a start still running moves, and does not show the failure icon',
        (tester) async {
      await tester.pumpWidget(app(tab(running: false)));
      await settle(tester);
      expect(await moves(tester), isTrue);
      expect(find.byIcon(Icons.wifi_tethering_off_rounded), findsNothing);
      await tester.pumpWidget(app(tab(running: false, failed: true)));
      await settle(tester);
      await expectStill(tester);
      expect(find.byIcon(Icons.wifi_tethering_off_rounded), findsOneWidget);
    });
  }

  for (final MapEntry(key: name, value: tab)
      in {'phone': phoneSend, 'TV': tvSend}.entries) {
    testWidgets('$name: the radar turns while searching, stops when a device shows',
        (tester) async {
      await tester.pumpWidget(app(tab()));
      await settle(tester);
      expect(await moves(tester), isTrue);
      await tester.pumpWidget(app(tab(devices: const [pc])));
      await settle(tester);
      await expectStill(tester);
    });
  }

  testWidgets('the radar rests while unseen: the app hidden, or another page over it',
      (tester) async {
    await tester.pumpWidget(app(phoneSend()));
    await settle(tester);
    // Its own slow loop, not the screen's rate.
    expect(tester.binding.transientCallbackCount, 0);

    final painter = tester
        .widgetList<CustomPaint>(find.descendant(
            of: find.byType(SearchRadar), matching: find.byType(CustomPaint)))
        .map((p) => p.painter)
        .nonNulls
        .single;
    var steps = 0;
    painter.addListener(() => steps++);
    Future<int> stepsInASecond() async {
      steps = 0;
      await tester.binding.delayed(const Duration(seconds: 1));
      return steps;
    }

    expect(await stepsInASecond(), inInclusiveRange(1, 20));
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.hidden);
    expect(await stepsInASecond(), 0);
    tester.binding
      ..handleAppLifecycleStateChanged(AppLifecycleState.inactive)
      ..handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    expect(await stepsInASecond(), greaterThan(0));

    final page = MaterialPageRoute<void>(builder: (_) => const Scaffold());
    unawaited(tester.state<NavigatorState>(find.byType(Navigator)).push(page));
    await settle(tester);
    expect(await stepsInASecond(), 0);
  });

  for (final MapEntry(key: name, value: tab)
      in {'phone': phoneReceive, 'TV': tvReceive}.entries) {
    testWidgets('$name: receiving animates, and stops when the transfer ends',
        (tester) async {
      final svc = TransferProgressService();
      addTearDown(svc.clearProgress);
      await tester.pumpWidget(app(tab()));
      await settle(tester);
      svc.startReceive(senderDeviceName: 'Office PC');
      svc.updateProgress(TransferProgress(
          fileName: 'a.bin',
          totalBytes: 100,
          transferredBytes: 40,
          status: TransferStatus.transferring,
          startTime: DateTime.now()));
      await settle(tester);
      expect(await moves(tester), isTrue);
      svc.clearProgress();
      await settle(tester);
      await expectStill(tester);
    });
  }
}
