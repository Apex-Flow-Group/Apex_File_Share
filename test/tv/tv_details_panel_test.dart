import 'package:apex_file_share/l10n/app_delegates.dart';
import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/services/settings_service.dart';
import 'package:apex_file_share/shared/apex_theme.dart';
import 'package:apex_file_share/tv/widgets/tv_details_panel.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';

/// Google's update sheet does not work on a TV, so its settings open the store.
void main() {
  setUp(() => PackageInfo.setMockInitialValues(
      appName: '', packageName: '', version: '0.1.0', buildNumber: '2024', buildSignature: ''));

  Future<List<Uri>> openPanel(WidgetTester tester, Locale locale, {required bool opens}) async {
    tester.view.physicalSize = const Size(960, 540);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final opened = <Uri>[];
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      theme: apexTheme(Brightness.dark),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => TextButton(
          autofocus: true,
          onPressed: () => showTVDetailsPanel(context, SettingsService(), open: (uri) async {
            opened.add(uri);
            return opens;
          }),
          child: const Text('open'),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
    for (var i = 0; i < 3; i++) {
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
    }
    return opened;
  }

  for (final code in ['ar', 'en']) {
    testWidgets('the remote reaches the store item and OK opens the app page ($code)', (tester) async {
      final l10n = lookupAppLocalizations(Locale(code));
      final opened = await openPanel(tester, Locale(code), opens: true);
      expect(find.text(l10n.aboutVersion('0.1.0', '2024')), findsOneWidget);

      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(opened.map((u) => '$u'), ['market://details?id=com.apexflow.tools.transfer']);
      expect(find.text(l10n.openStoreFailed), findsNothing);

      // The last row is on screen when the remote reaches it.
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowDown);
      await tester.pumpAndSettle();
      expect(tester.getRect(find.text(l10n.close)).bottom, lessThan(540));
    });
  }

  testWidgets('a TV without the store says so', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('ar'));
    await openPanel(tester, const Locale('ar'), opens: false);
    await tester.sendKeyEvent(LogicalKeyboardKey.select);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(l10n.openStoreFailed), findsOneWidget);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
  });
}
