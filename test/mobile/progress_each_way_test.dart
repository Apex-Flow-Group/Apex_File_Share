import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/mobile/widgets/transfer_progress_indicator.dart';
import 'package:apex_file_share/mobile/widgets/transfer_progress_overlay.dart';
import 'package:apex_file_share/models/transfer_progress.dart';
import 'package:apex_file_share/services/transfer_progress_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A send and a receiving at the same time are drawn each in its own place.
void main() {
  testWidgets('the send card shows the send, the floating bar the receiving', (tester) async {
    final svc = TransferProgressService();
    addTearDown(svc.clearProgress);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: TransferProgressOverlay(
          child: Scaffold(body: TransferProgressIndicator(onCancel: () {}))),
    ));
    TransferProgress at(String name) => TransferProgress(
        fileName: name,
        totalBytes: 100,
        transferredBytes: 40,
        status: TransferStatus.transferring,
        startTime: DateTime.now());
    Finder inCard(String text) =>
        find.descendant(of: find.byType(TransferProgressIndicator), matching: find.text(text));

    final send = svc.startBatch(1, targetDeviceId: 'c');
    final receive = svc.startReceive(senderDeviceName: 'Office PC');
    send.update(at('out.bin'));
    receive.update(at('in.bin'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(inCard('out.bin'), findsOneWidget);
    expect(inCard('in.bin'), findsNothing);
    expect(find.text('in.bin'), findsOneWidget);

    svc.cancelReceive();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.text('in.bin'), findsNothing);
    expect(inCard('out.bin'), findsOneWidget);
    expect(send.isCancelled, isFalse);
  });

  testWidgets('the send card says what it does: zips, sends, stops', (tester) async {
    final svc = TransferProgressService();
    addTearDown(svc.clearProgress);
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: TransferProgressIndicator(onCancel: svc.cancelTransfer)),
    ));
    final l10n = AppLocalizations.of(tester.element(find.byType(TransferProgressIndicator)));
    svc.startBatch(1, targetDeviceId: 'c', isZipping: true);
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.compressingFolder), findsOneWidget);
    svc.startBatch(1, targetDeviceId: 'c');
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.sending), findsOneWidget);
    await tester.tap(find.text(l10n.cancel));
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.cancelling), findsOneWidget);
  });
}
