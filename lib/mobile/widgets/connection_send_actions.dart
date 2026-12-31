
import 'package:file_picker/file_picker.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/apex_core.dart';
import '../../features/send/logic/send_folder.dart';
import '../../features/send/ui/send_outcome_message.dart';
import '../../l10n/generated/app_localizations.dart';
import '../../models/device.dart';
import '../../services/desktop_notification_service.dart';
import '../../utils/path_name.dart';
import '../screens/apps_selection_screen.dart';

/// Mixin that encapsulates file/app/folder send actions for ConnectionWidget.
mixin ConnectionSendActions<T extends StatefulWidget> on State<T> {
  Device get device;
  void setSending();
  void setIdle();

  Future<void> sendFile() async {
    final result = await FilePicker.platform.pickFiles(allowMultiple: true);
    if (result == null || result.files.isEmpty || !mounted) {
      return;
    }

    // One without a path fails the send, as a file that is gone does.
    final paths = [for (final f in result.files) f.path ?? f.name];

    final l10n = AppLocalizations.of(context);
    setSending();
    try {
      final outcome = await ApexCore.instance.sendFiles(paths, device);
      if (mounted) {
        showSendOutcome(context, outcome,
            sent: AppLocalizations.of(context).sendComplete,
            failed: AppLocalizations.of(context).sendFailed);
      }
      // Read before the awaits below, while the screen is still there.
      final label = paths.length == 1
          ? fileNameOf(paths.first)
          : l10n.clipboardFileCount(paths.length);
      await DesktopNotificationService.instance
          .showSendResult(outcome, label);
    } finally {
      if (mounted) {
        setIdle();
      }
    }
  }

  Future<void> sendApp() async {
    if (!mounted) {
      return;
    }
    await AppsSelectionSheet.show(
      context,
      onAppsSelected: (selectedApps) async {
        if (!mounted || selectedApps.isEmpty) {
          return;
        }
        setSending();
        try {
          final outcome = await ApexCore.instance.sendNamedFiles(
              [for (final a in selectedApps) (path: a.file.path, name: '${a.name}.apk')], device);

          if (!mounted) {
            return;
          }
          showSendOutcome(context, outcome,
              sent: AppLocalizations.of(context).sendComplete,
              failed: AppLocalizations.of(context).sendFailed);
        } finally {
          if (mounted) {
            setIdle();
          }
        }
      },
    );
  }

  Future<void> sendFolder() async {
    final folderPath = await FilePicker.platform.getDirectoryPath();
    if (folderPath == null || !mounted) {
      return;
    }

    setSending();
    try {
      final (:outcome, :label) = await sendFolderZipped(folderPath, device);
      if (mounted) {
        showSendOutcome(context, outcome,
            sent: AppLocalizations.of(context).folderSent,
            failed: AppLocalizations.of(context).sendFailed);
      }
      await DesktopNotificationService.instance
          .showSendResult(outcome, label);
    } finally {
      if (mounted) {
        setIdle();
      }
    }
  }
}
