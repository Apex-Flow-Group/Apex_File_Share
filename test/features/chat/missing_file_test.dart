import 'package:apex_file_share/features/chat/logic/chat_store.dart';
import 'package:apex_file_share/features/chat/ui/composer_tiles.dart';
import 'package:apex_file_share/features/chat/ui/device_chat_view.dart';
import 'package:apex_file_share/features/send/data/send_http.dart';
import 'package:apex_file_share/l10n/app_delegates.dart';
import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/models/device.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// A file gone before the send leaves no line in the chat: without this the
/// files would leave the box with nothing said.
void main() {
  testWidgets('a missing file is said, and the files are back in the box', (tester) async {
    const locale = Locale('ar');
    final store = ChatStore(send: (t, d, k) async => (outcome: ChatOutcome.sent, token: null));
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: DeviceChatView(
          store: store,
          device: const Device(id: 'p', name: 'PC', type: 'desktop', ip: '10.0.0.7', port: 4000),
          pickFiles: () async => ['/gone/a.txt', '/gone/b.txt'],
          sendFiles: (_) async => SendOutcome.fileMissing,
        ),
      ),
    ));
    await tester.pump();
    final l10n = await AppLocalizations.delegate.load(locale);
    await tester.tap(find.bySemanticsLabel(l10n.chatAttach));
    await tester.pump();
    final view = tester.widget<ComposerTiles>(find.byType(ComposerTiles));
    expect(view.files, hasLength(2));
    await tester.tap(find.bySemanticsLabel(l10n.send));
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.sendFileMissing), findsOneWidget);
    expect(tester.widget<ComposerTiles>(find.byType(ComposerTiles)).files, hasLength(2));
    await tester.pumpAndSettle(const Duration(seconds: 5));
  });
}
