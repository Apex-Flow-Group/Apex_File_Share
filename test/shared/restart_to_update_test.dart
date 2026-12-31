import 'dart:async';
import 'dart:io';

import 'package:apex_file_share/l10n/app_delegates.dart';
import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/platform/desktop_update_service.dart';
import 'package:apex_file_share/shared/apex_theme.dart';
import 'package:apex_file_share/shared/restart_to_update.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

/// The app's own MaterialApp sits inside the splash one (main.dart), whose
/// screens show no message.
void main() {
  const release = DesktopRelease(version: '0.1.0', build: 2022, sha256: '', size: 3);

  testWidgets('a failed restart is said even after the sheet it was pressed in closed',
      (tester) async {
    final l10n = lookupAppLocalizations(const Locale('ar'));
    final again = Completer<File?>();
    final svc = DesktopUpdateService.downloaded(release, _Gone(),
        run: (_) async {}, fetch: (_) => again.future);
    late BuildContext page;
    await tester.pumpWidget(MaterialApp(
      home: MaterialApp(
        locale: const Locale('ar'),
        theme: apexTheme(Brightness.light),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(body: Builder(builder: (c) {
          page = c;
          return const SizedBox.expand();
        })),
      ),
    ));
    unawaited(showModalBottomSheet<void>(
      context: page,
      builder: (c) => TextButton(
          onPressed: () => restartToUpdate(c, service: svc), child: const Text('restart')),
    ));
    await tester.pumpAndSettle();
    await tester.tap(find.text('restart'));
    await tester.pump();
    Navigator.of(page).pop();
    await tester.pumpAndSettle();
    again.complete(null);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text(l10n.updateDownloadFailed), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}

/// An installer no longer on the disk.
class _Gone extends Fake implements File {
  @override
  Future<bool> exists() async => false;
}
