import 'dart:async';

import '../../../core/apex_core.dart';
import '../../../models/device.dart';
import '../../../services/folder_zip_service.dart';
import '../../../services/system_notices.dart';
import '../../../services/transfer_progress_service.dart';
import '../../../utils/apex_logger.dart';
import '../../../utils/path_name.dart';
import '../data/send_http.dart';

/// Zips [folderPath] and sends it as "<folder>.zip", for the phone and the TV
/// alike. The zip is removed whatever the outcome. [label] names it.
/// [onZipped] runs once the zip is ready, before sending.
Future<({SendOutcome outcome, String label})> sendFolderZipped(
    String folderPath, Device device,
    {void Function()? onZipped}) async {
  final label = '${fileNameOf(folderPath)}.zip';
  String? zipPath;
  // Open until the send has ended: a cancel at any moment holds for the send
  // too, and no other starts meanwhile whose progress this one's card shows.
  final zipping = TransferProgressService().startBatch(1, targetDeviceId: device.id, isZipping: true);
  try {
    final zip = FolderZipService.zipFolder(folderPath);
    zipPath = await Future.any<String?>([zip, zipping.whenCancelled.then((_) => null)]);
    onZipped?.call();
    if (zipPath == null || zipping.isCancelled) {
      if (zipPath == null) {
        // Still being written: removed when it is whole.
        unawaited(zip.then(FolderZipService.cleanupTemp, onError: (Object e) {
          ApexLogger.instance.log('ZIP', 'A cancelled zip failed: $e', LogLevel.info);
        }));
      }
      return (outcome: SendOutcome.cancelled, label: label);
    }
    final path = zipPath;
    final outcome =
        await zipping.run(() => ApexCore.instance.sendFileWithName(path, label, device));
    return (outcome: outcome, label: label);
  } catch (e) {
    // A folder that cannot be read, or no space for the zip.
    ApexLogger.instance.log('ZIP', 'The folder was not sent: $e', LogLevel.error);
    unawaited(SystemNotices.instance.sendEnded(SendOutcome.failed, [label]));
    return (outcome: SendOutcome.failed, label: label);
  } finally {
    zipping.end();
    if (zipPath != null) {
      await FolderZipService.cleanupTemp(zipPath);
    }
  }
}
