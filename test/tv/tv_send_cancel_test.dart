import 'package:apex_file_share/core/apex_core.dart';
import 'package:apex_file_share/features/chat/logic/chat_key.dart';
import 'package:apex_file_share/l10n/app_delegates.dart';
import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/models/device.dart';
import 'package:apex_file_share/models/transfer_progress.dart';
import 'package:apex_file_share/services/transfer_progress_service.dart';
import 'package:apex_file_share/shared/device_card.dart';
import 'package:apex_file_share/tv/widgets/tabs/tv_send_tab.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A send from the TV is seen in the card of its device and cancelled by the
/// remote (owner decision): a big file had no way to be stopped.
void main() {
  const pc = Device(id: 'pc', name: 'Office PC', type: 'desktop', ip: '192.168.1.20');
  const other = Device(id: 'other', name: 'Other PC', type: 'desktop', ip: '192.168.1.21');
  final svc = TransferProgressService();

  setUp(foldDeviceCards);
  tearDown(svc.clearProgress);

  Future<AppLocalizations> show(WidgetTester tester, Locale locale) async {
    await tester.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: TVSendTab(
          devices: const [pc, other],
          pinnedDevices: const [pc],
          isRunning: true,
          startFailed: false,
          onRetry: () {},
          isPinned: (id) => id == 'pc',
          onPin: (_) async {},
          onUnpin: (_) async {},
        ),
      ),
    ));
    await tester.pump();
    return AppLocalizations.delegate.load(locale);
  }

  Future<void> frames(WidgetTester tester) async {
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 150));
    }
  }

  bool holds(WidgetTester tester, String label) =>
      Focus.of(tester.element(find.text(label))).hasFocus;

  for (final locale in const [Locale('ar'), Locale('en')]) {
    testWidgets('OK on cancel stops the send, wherever the remote was ($locale)', (tester) async {
      final l10n = await show(tester, locale);
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await frames(tester);
      final next = locale.languageCode == 'ar' ? LogicalKeyboardKey.arrowLeft : LogicalKeyboardKey.arrowRight;
      await tester.sendKeyEvent(next);
      await tester.sendKeyEvent(next);
      await frames(tester);
      expect(holds(tester, l10n.sendFolder), isTrue);

      final batch = svc.startBatch(1, targetDeviceId: 'pc')
        ..update(TransferProgress(
            fileName: 'film.mkv',
            totalBytes: 100,
            transferredBytes: 40,
            status: TransferStatus.transferring,
            startTime: DateTime.now()));
      await frames(tester);
      expect(find.text('film.mkv'), findsOneWidget);
      expect(find.text(l10n.sendFilesNow), findsNothing, reason: 'no second send over the first');
      expect(find.text(l10n.cancel), findsOneWidget);
      expect(holds(tester, l10n.cancel), isTrue, reason: 'the remote is not left nowhere');

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await frames(tester);
      expect(batch.isCancelled, isTrue);
      expect(find.text(l10n.cancelling), findsWidgets);
      expect(find.text(l10n.cancel), findsNothing);

      batch.end();
      await frames(tester);
      expect(holds(tester, l10n.sendFilesNow), isTrue);
      expect(find.text('film.mkv'), findsNothing);
    });
  }

  test('a block stops the send to that device alone', () {
    final chat = ApexCore.instance.chat;
    addTearDown(() => chat.unblock(pc.chatPeer));
    final toOther = svc.startBatch(1, targetDeviceId: 'other');
    final toPc = svc.startBatch(1, targetDeviceId: 'pc');
    chat.block(pc.chatPeer);
    expect(toPc.isCancelled, isTrue);
    expect(toOther.isCancelled, isFalse);
  });

  testWidgets('the card of another device shows no send and no cancel', (tester) async {
    final l10n = await show(tester, const Locale('en'));
    svc.startBatch(1, targetDeviceId: 'other');
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await frames(tester);
    expect(find.text(l10n.chatTransferBusy), findsOneWidget);
    expect(find.text(l10n.cancel), findsNothing);
  });
}
