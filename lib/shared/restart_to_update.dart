import 'package:material_ui/material_ui.dart';

import '../l10n/generated/app_localizations.dart';
import '../platform/desktop_update_service.dart';
import 'apex_snackbar.dart';

/// Restarts into the downloaded Windows build, and says why when it cannot.
Future<DesktopRestartProblem?> restartToUpdate(BuildContext context,
    {@visibleForTesting DesktopUpdateService? service}) async {
  // It may wait for a transfer, and the about sheet be closed meanwhile.
  final app = Navigator.of(context).context;
  final problem = await (service ?? DesktopUpdateService.instance).restartToUpdate();
  if (problem == null || !app.mounted) {
    return problem;
  }
  final l10n = AppLocalizations.of(app);
  ApexSnackBar.error(
      app,
      switch (problem) {
        DesktopRestartProblem.notStarted => l10n.desktopUpdateFailed,
        DesktopRestartProblem.downloadFailed => l10n.updateDownloadFailed,
      });
  return problem;
}
