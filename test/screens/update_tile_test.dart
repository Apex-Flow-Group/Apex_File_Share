import 'dart:async';

import 'package:apex_file_share/l10n/app_delegates.dart';
import 'package:apex_file_share/l10n/generated/app_localizations.dart';
import 'package:apex_file_share/screens/update_tile.dart';
import 'package:apex_file_share/services/update_service.dart';
import 'package:apex_file_share/shared/apex_theme.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:in_app_update/in_app_update.dart';
import 'package:material_ui/material_ui.dart';

class _Play extends PlayUpdate {
  bool offline = true;
  final result = Completer<AppUpdateResult>();
  final statuses = StreamController<InstallStatus>.broadcast();

  @override
  bool get supported => true;

  @override
  Future<AppUpdateInfo> check() async {
    if (offline) {
      throw Exception('offline');
    }
    return AppUpdateInfo(
      updateAvailability: UpdateAvailability.updateAvailable,
      immediateUpdateAllowed: false,
      immediateAllowedPreconditions: null,
      flexibleUpdateAllowed: true,
      flexibleAllowedPreconditions: null,
      availableVersionCode: 2,
      installStatus: InstallStatus.unknown,
      packageName: 'x',
      clientVersionStalenessDays: null,
      updatePriority: 0,
    );
  }

  @override
  Future<AppUpdateResult> download() => result.future;

  @override
  Stream<InstallStatus> get status => statuses.stream;
}

/// The tile follows the service, also for what it did while the screen was
/// closed or without a tap here.
void main() {
  testWidgets('each step says what the service does now', (tester) async {
    final l10n = lookupAppLocalizations(const Locale('ar'));
    final play = _Play();
    final service = UpdateService.withPlay(play);
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('ar'),
      theme: apexTheme(Brightness.light),
      localizationsDelegates: appLocalizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: Center(child: PlayUpdateTile(service: service))),
    ));
    await tester.pump();

    await tester.tap(find.text(l10n.updateCheck));
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.updateCheckFailed), findsOneWidget);
    expect(find.text(l10n.updateUpToDate), findsNothing);

    play.offline = false;
    await tester.tap(find.text(l10n.updateCheckFailed));
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.updateTapToDownload), findsOneWidget);

    // Started elsewhere, as on opening the app.
    unawaited(service.startFlexibleDownload());
    await tester.pump();
    await tester.pump();
    play.statuses.add(InstallStatus.downloading);
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.downloading), findsOneWidget);
    expect(find.text(l10n.updateTapToDownload), findsNothing);

    play.result.complete(AppUpdateResult.success);
    await tester.pump();
    await tester.pump();
    expect(find.text(l10n.updateReadyToInstall), findsOneWidget);
    expect(find.text(l10n.updateTapToRestart), findsOneWidget);
  });
}
