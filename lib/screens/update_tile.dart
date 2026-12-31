import 'package:material_ui/material_ui.dart';

import '../l10n/generated/app_localizations.dart';
import '../services/update_service.dart';
import '../shared/apex_colors.dart';
import '../shared/apex_icons.dart';

/// Android's update tile. What it shows is [UpdateService.state] and nothing
/// of its own, so it cannot say one thing while the service does another.
class PlayUpdateTile extends StatelessWidget {
  final UpdateService? service;
  const PlayUpdateTile({this.service, super.key});

  @override
  Widget build(BuildContext context) {
    final svc = service ?? UpdateService.instance;
    final l10n = AppLocalizations.of(context);
    final c = ApexColors.of(context);
    final primary = Theme.of(context).colorScheme.primary;
    return StreamBuilder<UpdateState>(
      stream: svc.stateStream,
      builder: (context, _) => switch (svc.state) {
        UpdateState.idle => UpdateTile(
            icon: Icons.system_update_rounded,
            color: primary,
            label: l10n.updateCheck,
            onTap: svc.checkForUpdate,
          ),
        UpdateState.checking || UpdateState.asking => UpdateTile(
            icon: Icons.sync_rounded,
            color: primary,
            label: l10n.updateChecking,
            loading: true,
          ),
        UpdateState.upToDate => UpdateTile(
            icon: Icons.check_circle_rounded,
            color: c.success,
            label: l10n.updateUpToDate,
            onTap: svc.checkForUpdate,
          ),
        UpdateState.checkFailed => UpdateTile(
            icon: Icons.sync_problem_rounded,
            color: c.tintOrange,
            label: l10n.updateCheckFailed,
            subtitle: l10n.updateCheckFailedHint,
            onTap: svc.checkForUpdate,
          ),
        UpdateState.available => UpdateTile(
            icon: Icons.new_releases_rounded,
            color: c.tintOrange,
            label: l10n.updateAvailable,
            subtitle: l10n.updateTapToDownload,
            onTap: svc.startFlexibleDownload,
            badge: true,
          ),
        UpdateState.downloading => UpdateTile(
            icon: ApexIcons.updateDownloading,
            color: primary,
            label: l10n.downloading,
            loading: true,
          ),
        UpdateState.downloadFailed => UpdateTile(
            icon: Icons.sync_problem_rounded,
            color: c.tintOrange,
            label: l10n.updateDownloadFailed,
            subtitle: l10n.updateCheckFailedHint,
            onTap: svc.startFlexibleDownload,
          ),
        UpdateState.waitingForIdle => UpdateTile(
            icon: ApexIcons.updateWaiting,
            color: c.success,
            label: l10n.updateReadyToInstall,
            subtitle: l10n.updateInstallsAfterTransfer,
          ),
        UpdateState.readyToInstall => UpdateTile(
            icon: Icons.install_mobile_rounded,
            color: c.success,
            label: l10n.updateReadyToInstall,
            subtitle: l10n.updateTapToRestart,
            onTap: svc.completeUpdate,
            badge: true,
          ),
      },
    );
  }
}

class UpdateTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool loading;
  final bool badge;

  const UpdateTile({
    required this.icon,
    required this.color,
    required this.label,
    this.subtitle,
    this.onTap,
    this.loading = false,
    this.badge = false,
    super.key,
  });

  @override
  Widget build(BuildContext context) {
    final c = ApexColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return GestureDetector(
      onTap: onTap,
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 250),
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        decoration: BoxDecoration(
          color: isDark
              ? color.withValues(alpha: 0.12)
              : color.withValues(alpha: 0.07),
          borderRadius: BorderRadius.circular(14),
          border: Border.all(color: color.withValues(alpha: 0.3)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            // أيقونة أو مؤشر تحميل
            loading
                ? SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(
                      strokeWidth: 2.2,
                      color: color,
                    ),
                  )
                : Stack(
                    clipBehavior: Clip.none,
                    children: [
                      Icon(icon, size: 20, color: color),
                      if (badge)
                        Positioned(
                          top: -3,
                          right: -3,
                          child: Container(
                            width: 8,
                            height: 8,
                            decoration: BoxDecoration(
                              color: c.tintRed,
                              shape: BoxShape.circle,
                            ),
                          ),
                        ),
                    ],
                  ),
            const SizedBox(width: 10),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  label,
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: color,
                  ),
                ),
                if (subtitle != null) ...[
                  const SizedBox(height: 1),
                  Text(
                    subtitle!,
                    style: TextStyle(
                      fontSize: 11,
                      color: color.withValues(alpha: 0.75),
                    ),
                  ),
                ],
              ],
            ),
            if (onTap != null && !loading) ...[
              const SizedBox(width: 6),
              Icon(Icons.chevron_right_rounded,
                  size: 16, color: color.withValues(alpha: 0.6)),
            ],
          ],
        ),
      ),
    );
  }
}
