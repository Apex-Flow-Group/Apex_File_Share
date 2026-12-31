import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/generated/app_localizations.dart';
import '../platform/desktop_update_service.dart';
import '../services/transfer_progress_service.dart';
import '../services/update_service.dart';
import '../shared/apex_colors.dart';
import '../shared/apex_header.dart';
import '../shared/apex_icons.dart';
import '../shared/apex_snackbar.dart';
import '../shared/restart_to_update.dart';
import '../utils/apex_logger.dart';

const _kPlayStoreUrl =
    'https://play.google.com/store/apps/dev?id=5409981776310932919';

class AboutScreen extends StatefulWidget {
  final bool embedded;
  const AboutScreen({this.embedded = false, super.key});

  /// The sheet's head, under its handle: [ApexBottomSheet.header].
  static Widget header(BuildContext context) => ApexHeader(
        icon: ApexIcons.about,
        title: AppLocalizations.of(context).aboutApp,
      );

  @override
  State<AboutScreen> createState() => _AboutScreenState();
}

class _AboutScreenState extends State<AboutScreen> {
  String _version = '';
  int? _build;
  _CheckState _checkState = _CheckState.idle;
  _DesktopCheck _desktopCheck = _DesktopCheck.idle;
  StreamSubscription<UpdateState>? _updateSub;

  @override
  void initState() {
    super.initState();
    _loadVersion();
    // إذا كان هناك تحديث جاهز قبل فتح الشاشة — اعكسه مباشرة
    if (!kIsWeb && Platform.isAndroid) {
      final svc = UpdateService.instance;
      if (svc.updateDownloaded) {
        _checkState = _CheckState.readyToInstall;
      } else if (svc.updateAvailable) {
        _checkState = _CheckState.available;
      }
    }
  }

  @override
  void dispose() {
    _updateSub?.cancel();
    super.dispose();
  }

  Future<void> _loadVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      setState(() {
        _version = info.version;
        _build = DesktopUpdateService.parseBuild(info.buildNumber, info.version);
      });
    } catch (e) {
      ApexLogger.instance.log('ABOUT', 'Could not read the app version: $e', LogLevel.warning);
      // Unread: the line stays empty rather than showing a made-up number.
    }
  }

  Future<void> _launchUrl(String url) async {
    final uri = Uri.parse(url);
    if (await canLaunchUrl(uri)) {
      await launchUrl(uri, mode: LaunchMode.externalApplication);
    }
  }

  // ─── منطق التحديث ──────────────────────────────────────────────────────────

  Future<void> _checkForUpdate() async {
    if (_checkState == _CheckState.checking ||
        _checkState == _CheckState.downloading) {
      return;
    }
    setState(() => _checkState = _CheckState.checking);

    await UpdateService.instance.checkForUpdate();
    if (!mounted) {
      return;
    }

    final svc = UpdateService.instance;
    if (svc.updateDownloaded) {
      setState(() => _checkState = _CheckState.readyToInstall);
    } else if (svc.state == UpdateState.available) {
      setState(() => _checkState = _CheckState.available);
    } else {
      setState(() => _checkState = _CheckState.upToDate);
    }
  }

  Future<void> _downloadUpdate() async {
    setState(() => _checkState = _CheckState.downloading);
    // اشتراك واحد مُخزَّن — يُلغى عند dispose أو الانتهاء
    await _updateSub?.cancel();
    _updateSub = UpdateService.instance.stateStream.listen((s) {
      if (!mounted) {
        return;
      }
      if (s == UpdateState.readyToInstall || s == UpdateState.waitingForIdle) {
        setState(() => _checkState = _CheckState.readyToInstall);
        unawaited(_updateSub?.cancel());
      } else if (s == UpdateState.idle) {
        // فشل التحميل — عودة لحالة available ليتمكن من المحاولة مجدداً
        setState(() => _checkState = _CheckState.available);
        unawaited(_updateSub?.cancel());
      }
    });
    await UpdateService.instance.startFlexibleDownload();
  }

  Future<void> _checkDesktopUpdate() async {
    if (_desktopCheck == _DesktopCheck.checking) {
      return;
    }
    setState(() => _desktopCheck = _DesktopCheck.checking);
    final result = await DesktopUpdateService.instance.check();
    if (!mounted) {
      return;
    }
    setState(() => _desktopCheck = switch (result) {
          DesktopCheckResult.upToDate => _DesktopCheck.upToDate,
          DesktopCheckResult.failed => _DesktopCheck.failed,
          DesktopCheckResult.downloadFailed => _DesktopCheck.downloadFailed,
          DesktopCheckResult.found => _DesktopCheck.idle,
        });
  }

  bool _restartFailed = false;

  Future<void> _restartDesktopUpdate(BuildContext context) async {
    setState(() => _restartFailed = false);
    final problem = await restartToUpdate(context);
    // Said here too: the message bar is behind this sheet.
    if (problem != null && mounted) {
      setState(() {
        _restartFailed = problem == DesktopRestartProblem.notStarted;
        if (problem == DesktopRestartProblem.downloadFailed) {
          _desktopCheck = _DesktopCheck.downloadFailed;
        }
      });
    }
  }

  Future<void> _installUpdate() async {
    // Installing restarts the app, so a running transfer comes first.
    // The install sheet shows again once the transfer ends.
    if (TransferProgressService().isTransferring) {
      ApexSnackBar.info(
          context, AppLocalizations.of(context).updateInstallsAfterTransfer);
      UpdateService.instance.offerWhenIdle();
      return;
    }
    await UpdateService.instance.completeUpdate();
    // التطبيق سيُعاد تشغيله — لكن كحماية إذا لم يحدث ذلك
    if (mounted) {
      setState(() => _checkState = _CheckState.idle);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final content = _buildContent(context, l10n);
    if (widget.embedded) {
      return content;
    }
    return Scaffold(
      appBar: AppBar(title: Text(l10n.aboutApp)),
      body: Center(
          child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: content,
      )),
    );
  }

  Widget _buildContent(BuildContext context, AppLocalizations l10n) {
    final c = ApexColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.center,
      mainAxisSize: MainAxisSize.min,
      children: [
        // أيقونة التطبيق
        ClipRRect(
          borderRadius: BorderRadius.circular(22),
          child: Image.asset(
            'assets/images/ico.png',
            width: 88,
            height: 88,
            fit: BoxFit.cover,
          ),
        ),
        const SizedBox(height: 12),
        const Text('Apex Transfer',
            style: TextStyle(fontSize: 22, fontWeight: FontWeight.bold)),
        if (_version.isNotEmpty)
          Text(
              _build == null
                  ? 'v$_version'
                  : l10n.aboutVersion(_version, '$_build'),
              style: TextStyle(color: c.inactive)),
        const SizedBox(height: 12),
        // ─── Update: Google Play on Android, the company server on Windows.
        if (!kIsWeb && Platform.isAndroid) ...[
          _buildUpdateButton(context, l10n),
          const SizedBox(height: 6),
        ],
        if (DesktopUpdateService.supported) ...[
          _buildDesktopUpdateButton(context, l10n),
          const SizedBox(height: 6),
        ],
        Text(l10n.appDescription,
            textAlign: TextAlign.center,
            style: TextStyle(color: c.caption)),
        const SizedBox(height: 28),
        // ── Android QR (Desktop only) ──────────────────────────
        if (!kIsWeb && (Platform.isWindows || Platform.isLinux))
          _buildAndroidCard(context),
        if (!kIsWeb && (Platform.isWindows || Platform.isLinux))
          const SizedBox(height: 20),
        // ──────────────────────────────────────────────────────
        _buildSection(l10n.importantLinks, [
          _buildLink(
            context,
            l10n.aboutOfficialWebsite,
            'https://apexflow.now/en',
            icon: Icons.language_rounded,
            color: Theme.of(context).colorScheme.primary,
          ),
          _buildLink(
            context,
            l10n.privacyPolicy,
            'https://apexflow.now/en/projects/apex-file-share/privacy',
          ),
          _buildLink(
            context,
            'GitHub',
            'https://github.com/Apex-Flow-Group/File_Share',
            icon: Icons.code_rounded,
            color: c.captionStrong,
          ),
        ]),
        const SizedBox(height: 20),
        _buildSection(l10n.legalInfo, [
          _buildLegalText(l10n.disclaimer, l10n.disclaimerText),
          _buildLegalText(l10n.copyright, l10n.copyrightText),
        ]),
        const SizedBox(height: 28),
        Text('contact.apex.flow@gmail.com',
            style: TextStyle(fontSize: 12, color: c.info)),
      ],
    );
  }

  Widget _buildAndroidCard(BuildContext context) {
    final c = ApexColors.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final l10n = AppLocalizations.of(context);
    final color = c.tintGreen;

    return Container(
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: c.cardSurface,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.3)),
        boxShadow: [
          BoxShadow(
            color: c.shadow.withValues(alpha: isDark ? 0.3 : 0.06),
            blurRadius: 16,
            offset: const Offset(0, 4),
          ),
        ],
      ),
      child: Column(
        children: [
          Row(children: [
            Container(
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                color: color.withValues(alpha: 0.12),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(Icons.android_rounded, color: color, size: 22),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    l10n.aboutGetOnAndroid,
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 15),
                  ),
                  Text(
                    l10n.aboutScanWithPhone,
                    style: TextStyle(fontSize: 12, color: c.caption),
                  ),
                ],
              ),
            ),
          ]),
          const SizedBox(height: 16),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // QR Code
              Container(
                decoration: BoxDecoration(
                  color: c.paper,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: color.withValues(alpha: 0.3)),
                ),
                padding: const EdgeInsets.all(8),
                child: QrImageView(
                  data: _kPlayStoreUrl,
                  version: QrVersions.auto,
                  size: 120,
                  backgroundColor: c.paper,
                ),
              ),
              const SizedBox(width: 16),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      l10n.aboutOrTapButton,
                      style: TextStyle(fontSize: 12, color: c.caption),
                    ),
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: () => _launchUrl(_kPlayStoreUrl),
                        icon: const Icon(Icons.shop_rounded, size: 18),
                        label: const Text(
                          'Google Play',
                          style: TextStyle(fontSize: 13),
                        ),
                        style: FilledButton.styleFrom(
                          backgroundColor: color,
                          padding: const EdgeInsets.symmetric(vertical: 10),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildSection(String title, List<Widget> children) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(title,
            style: const TextStyle(fontSize: 15, fontWeight: FontWeight.bold)),
        const SizedBox(height: 10),
        ...children,
      ],
    );
  }

  Widget _buildLink(BuildContext context, String title, String url,
      {IconData icon = Icons.link, Color? color}) {
    final c = ApexColors.of(context);
    final linkColor = color ?? c.info;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: GestureDetector(
        onTap: () => _launchUrl(url),
        child: Row(children: [
          Icon(icon, size: 16, color: linkColor),
          const SizedBox(width: 10),
          Expanded(
            child: Text(title,
                style: TextStyle(
                    color: linkColor,
                    decoration: TextDecoration.underline,
                    decorationColor: linkColor)),
          ),
          Icon(Icons.arrow_outward, size: 14, color: linkColor),
        ]),
      ),
    );
  }

  Widget _buildLegalText(String title, String content) {
    final c = ApexColors.of(context);
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(title,
              style:
                  const TextStyle(fontWeight: FontWeight.w600, fontSize: 13)),
          const SizedBox(height: 4),
          Text(content,
              style: TextStyle(fontSize: 12, color: c.inactive)),
        ],
      ),
    );
  }

  // ─── زر التحقق من التحديث ──────────────────────────────────────────────────

  Widget _buildUpdateButton(BuildContext context, AppLocalizations l10n) {
    final c = ApexColors.of(context);
    switch (_checkState) {
      case _CheckState.idle:
        return _UpdateTile(
          icon: Icons.system_update_rounded,
          color: Theme.of(context).colorScheme.primary,
          label: l10n.updateCheck,
          onTap: _checkForUpdate,
        );
      case _CheckState.checking:
        return _UpdateTile(
          icon: Icons.sync_rounded,
          color: Theme.of(context).colorScheme.primary,
          label: l10n.updateChecking,
          loading: true,
        );
      case _CheckState.upToDate:
        return _UpdateTile(
          icon: Icons.check_circle_rounded,
          color: c.success,
          label: l10n.updateUpToDate,
          subtitle: l10n.updateUpToDateHint,
          onTap: _checkForUpdate, // يتيح إعادة التحقق
        );
      case _CheckState.available:
        return _UpdateTile(
          icon: Icons.new_releases_rounded,
          color: c.tintOrange,
          label: l10n.updateAvailable,
          subtitle: l10n.updateTapToDownload,
          onTap: _downloadUpdate,
          badge: true,
        );
      case _CheckState.downloading:
        return _UpdateTile(
          icon: Icons.download_rounded,
          color: Theme.of(context).colorScheme.primary,
          label: l10n.downloading,
          loading: true,
        );
      case _CheckState.readyToInstall:
        return _UpdateTile(
          icon: Icons.install_mobile_rounded,
          color: c.success,
          label: l10n.updateReadyToInstall,
          subtitle: l10n.updateTapToRestart,
          onTap: _installUpdate,
          badge: true,
        );
    }
  }
  /// Windows: the same tile, driven by the company server's update
  /// (DesktopUpdateService); what it downloads also shows in the sidebar.
  Widget _buildDesktopUpdateButton(BuildContext context, AppLocalizations l10n) {
    final c = ApexColors.of(context);
    final svc = DesktopUpdateService.instance;
    return ValueListenableBuilder<DesktopUpdateState>(
      valueListenable: svc.state,
      builder: (context, state, _) {
        final release = svc.release;
        final primary = Theme.of(context).colorScheme.primary;
        if (release != null) {
          switch (state) {
            case DesktopUpdateState.downloading:
              return _UpdateTile(
                icon: ApexIcons.updateDownloading,
                color: primary,
                label: l10n.downloading,
                loading: true,
              );
            case DesktopUpdateState.ready:
              return _UpdateTile(
                icon: ApexIcons.restartToUpdate,
                color: c.success,
                label: l10n.desktopUpdateTitle(release.version, '${release.build}'),
                subtitle: _restartFailed ? l10n.desktopUpdateFailed : l10n.updateTapToRestart,
                onTap: () => _restartDesktopUpdate(context),
                badge: true,
              );
            case DesktopUpdateState.waitingForIdle:
              return _UpdateTile(
                icon: ApexIcons.updateWaiting,
                color: c.success,
                label: l10n.desktopUpdateTitle(release.version, '${release.build}'),
                subtitle: l10n.desktopUpdateAfterTransfer,
              );
            case DesktopUpdateState.none:
              break;
          }
        }
        return switch (_desktopCheck) {
          _DesktopCheck.checking => _UpdateTile(
              icon: Icons.sync_rounded,
              color: primary,
              label: l10n.updateChecking,
              loading: true,
            ),
          _DesktopCheck.upToDate => _UpdateTile(
              icon: Icons.check_circle_rounded,
              color: c.success,
              label: l10n.updateUpToDate,
              subtitle: l10n.updateUpToDateHint,
              onTap: _checkDesktopUpdate,
            ),
          _DesktopCheck.failed => _UpdateTile(
              icon: Icons.sync_problem_rounded,
              color: c.tintOrange,
              label: l10n.updateCheckFailed,
              subtitle: l10n.updateCheckFailedHint,
              onTap: _checkDesktopUpdate,
            ),
          _DesktopCheck.downloadFailed => _UpdateTile(
              icon: Icons.sync_problem_rounded,
              color: c.tintOrange,
              label: l10n.updateDownloadFailed,
              subtitle: l10n.updateCheckFailedHint,
              onTap: _checkDesktopUpdate,
            ),
          _DesktopCheck.idle => _UpdateTile(
              icon: Icons.system_update_rounded,
              color: primary,
              label: l10n.updateCheck,
              onTap: _checkDesktopUpdate,
            ),
        };
      },
    );
  }
} // end _AboutScreenState

/// What the Windows check button last found; downloading and ready come
/// from DesktopUpdateService itself.
enum _DesktopCheck { idle, checking, upToDate, failed, downloadFailed }

// ─── حالات التحديث ──────────────────────────────────────────────────────────

enum _CheckState {
  idle,
  checking,
  upToDate,
  available,
  downloading,
  readyToInstall
}

// ─── Tile التحديث ───────────────────────────────────────────────────────────

class _UpdateTile extends StatelessWidget {
  final IconData icon;
  final Color color;
  final String label;
  final String? subtitle;
  final VoidCallback? onTap;
  final bool loading;
  final bool badge;

  const _UpdateTile({
    required this.icon,
    required this.color,
    required this.label,
    this.subtitle,
    this.onTap,
    this.loading = false,
    this.badge = false,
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
