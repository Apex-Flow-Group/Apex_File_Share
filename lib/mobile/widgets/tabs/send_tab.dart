import 'package:material_ui/material_ui.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../models/device.dart';
import '../../../services/clipboard_monitor_service.dart';
import '../../../services/transfer_progress_service.dart';
import '../../../shared/apex_colors.dart';
import '../../../shared/apex_header.dart';
import '../../../shared/apex_icons.dart';
import '../../../shared/search_radar.dart';
import '../connection_widget.dart';

class SendTab extends StatefulWidget {
  final List<Device> devices;
  final List<Device> pinnedDevices;
  final bool isRunning;
  final bool startFailed;

  /// The user stopped it from the phone's notice.
  final bool stopped;
  final VoidCallback onRetry;
  final String? pendingFilePath;
  final VoidCallback? onPendingFileSent;
  final List<String>? pendingSharedFiles;
  final VoidCallback? onSharedFilesSent;
  final ClipboardItem? pendingClipboardItem;
  final VoidCallback? onClipboardItemSent;
  final bool Function(String) isPinned;
  final Future<void> Function(Device) onPin;
  final Future<void> Function(String) onUnpin;

  const SendTab({
    required this.devices,
    required this.pinnedDevices,
    required this.isRunning,
    required this.startFailed,
    required this.onRetry,
    required this.isPinned,
    required this.onPin,
    required this.onUnpin,
    this.pendingFilePath,
    this.onPendingFileSent,
    this.pendingSharedFiles,
    this.onSharedFilesSent,
    this.pendingClipboardItem,
    this.onClipboardItemSent,
    this.stopped = false,
    super.key,
  });

  @override
  State<SendTab> createState() => _SendTabState();
}

class _SendTabState extends State<SendTab> {
  @override
  Widget build(BuildContext context) {
    final isDesktop = MediaQuery.of(context).size.width >= 900;
    final hasAny = widget.devices.isNotEmpty || widget.pinnedDevices.isNotEmpty;
    // ApexHeader takes the status bar's room itself.
    return SafeArea(
      top: false,
      bottom: false,
      child: !hasAny
          ? _buildScanning()
          : isDesktop
              ? _buildDesktopList()
              : _buildDeviceList(),
    );
  }

  // ─── Scanning Screen ───────────────────────────────────────────────────────

  Widget _buildScanning() {
    final l10n = AppLocalizations.of(context);

    return Column(
      children: [
        _buildHeader(l10n),
        Expanded(
          child: Center(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                SearchRadar(
                    searching: widget.isRunning, failed: widget.startFailed || widget.stopped),
                const SizedBox(height: 28),
                Text(
                  widget.isRunning
                      ? l10n.discovering
                      : widget.stopped
                      ? l10n.receivingAndSearchStopped
                      : widget.startFailed
                          ? l10n.startFailed
                          : l10n.starting,
                  textAlign: TextAlign.center,
                  style: Theme.of(context).textTheme.titleLarge?.copyWith(
                        fontWeight: FontWeight.bold,
                      ),
                ),
                const SizedBox(height: 8),
                if (widget.isRunning)
                  Text(
                    l10n.makeSureDevicesOnSameNetwork,
                    textAlign: TextAlign.center,
                    style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          color: Theme.of(context).colorScheme.onSurfaceVariant,
                        ),
                  ),
                if (widget.startFailed || widget.stopped)
                  FilledButton(
                    onPressed: widget.onRetry,
                    child: Text(widget.stopped ? l10n.startReceivingAndSearch : l10n.retry),
                  ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  // ─── Desktop List (Pinned + New) ───────────────────────────────────────────

  Widget _buildDesktopList() {
    final l10n = AppLocalizations.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomPadding =
        MediaQuery.of(context).padding.bottom + kBottomNavigationBarHeight + 16;

    // الأجهزة الجديدة = المكتشفة وليست مثبتة
    final newDevices =
        widget.devices.where((d) => !widget.isPinned(d.id)).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(l10n),
        Expanded(
          child: StreamBuilder<dynamic>(
            stream: TransferProgressService().progressStream,
            builder: (context, snapshot) {
              final svc = TransferProgressService();
              final isTransferring = svc.isTransferring;
              return ListView(
                physics: isTransferring
                    ? const NeverScrollableScrollPhysics()
                    : const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(16, 8, 16, bottomPadding),
                children: [
                  // ─── الأجهزة المثبتة
                  if (widget.pinnedDevices.isNotEmpty) ...[
                    _SectionHeader(
                      icon: ApexIcons.favorite,
                      label: l10n.pinnedDevices,
                      isDark: isDark,
                    ),
                    ...widget.pinnedDevices.map((pinned) {
                      final active = widget.devices
                          .where((d) => d.id == pinned.id)
                          .firstOrNull;
                      return ConnectionWidget(
                        device: active ?? pinned,
                        isActive: active != null,
                        isPinned: true,
                        onPin: () => widget.onPin(active ?? pinned),
                        onUnpin: () => widget.onUnpin(pinned.id),
                        pendingFilePath: widget.pendingFilePath,
                        onPendingFileSent: widget.onPendingFileSent,
                        pendingSharedFiles: widget.pendingSharedFiles,
                        onSharedFilesSent: widget.onSharedFilesSent,
                        pendingClipboardItem: widget.pendingClipboardItem,
                        onClipboardItemSent: widget.onClipboardItemSent,
                        isGloballyBusy: isTransferring &&
                            svc.targetDeviceId != (active?.id ?? pinned.id),
                      );
                    }),
                    const SizedBox(height: 8),
                  ],
                  // ─── الأجهزة الجديدة
                  if (newDevices.isNotEmpty) ...[
                    _SectionHeader(
                      icon: Icons.devices_rounded,
                      label: l10n.newDevices,
                      isDark: isDark,
                    ),
                    ...newDevices.map((device) => ConnectionWidget(
                          device: device,
                          isActive: true,
                          isPinned: false,
                          onPin: () => widget.onPin(device),
                          onUnpin: () => widget.onUnpin(device.id),
                          pendingFilePath: widget.pendingFilePath,
                          onPendingFileSent: widget.onPendingFileSent,
                          pendingSharedFiles: widget.pendingSharedFiles,
                          onSharedFilesSent: widget.onSharedFilesSent,
                          pendingClipboardItem: widget.pendingClipboardItem,
                          onClipboardItemSent: widget.onClipboardItemSent,
                          isGloballyBusy:
                              isTransferring && svc.targetDeviceId != device.id,
                        )),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  // ─── Device List (Mobile/Tablet) ───────────────────────────────────────────

  Widget _buildDeviceList() {
    final l10n = AppLocalizations.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final bottomPadding =
        MediaQuery.of(context).padding.bottom + kBottomNavigationBarHeight + 16;

    // الأجهزة الجديدة = المكتشفة وليست مثبتة
    final newDevices =
        widget.devices.where((d) => !widget.isPinned(d.id)).toList();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        _buildHeader(l10n),
        Expanded(
          child: StreamBuilder<dynamic>(
            stream: TransferProgressService().progressStream,
            builder: (context, snapshot) {
              final svc = TransferProgressService();
              final isTransferring = svc.isTransferring;
              return ListView(
                physics: isTransferring
                    ? const NeverScrollableScrollPhysics()
                    : const AlwaysScrollableScrollPhysics(),
                padding: EdgeInsets.fromLTRB(16, 8, 16, bottomPadding),
                children: [
                  // ─── الأجهزة المثبتة
                  if (widget.pinnedDevices.isNotEmpty) ...[
                    _SectionHeader(
                      icon: ApexIcons.favorite,
                      label: l10n.pinnedDevices,
                      isDark: isDark,
                    ),
                    ...widget.pinnedDevices.map((pinned) {
                      final active = widget.devices
                          .where((d) => d.id == pinned.id)
                          .firstOrNull;
                      return ConnectionWidget(
                        device: active ?? pinned,
                        isActive: active != null,
                        isPinned: true,
                        onPin: () => widget.onPin(active ?? pinned),
                        onUnpin: () => widget.onUnpin(pinned.id),
                        pendingFilePath: widget.pendingFilePath,
                        onPendingFileSent: widget.onPendingFileSent,
                        pendingSharedFiles: widget.pendingSharedFiles,
                        onSharedFilesSent: widget.onSharedFilesSent,
                        pendingClipboardItem: widget.pendingClipboardItem,
                        onClipboardItemSent: widget.onClipboardItemSent,
                        isGloballyBusy: isTransferring &&
                            svc.targetDeviceId != (active?.id ?? pinned.id),
                      );
                    }),
                    const SizedBox(height: 8),
                  ],
                  // ─── الأجهزة الجديدة
                  if (newDevices.isNotEmpty) ...[
                    _SectionHeader(
                      icon: Icons.devices_rounded,
                      label: l10n.newDevices,
                      isDark: isDark,
                    ),
                    ...newDevices.map((device) => ConnectionWidget(
                          device: device,
                          isActive: true,
                          isPinned: false,
                          onPin: () => widget.onPin(device),
                          onUnpin: () => widget.onUnpin(device.id),
                          pendingFilePath: widget.pendingFilePath,
                          onPendingFileSent: widget.onPendingFileSent,
                          pendingSharedFiles: widget.pendingSharedFiles,
                          onSharedFilesSent: widget.onSharedFilesSent,
                          pendingClipboardItem: widget.pendingClipboardItem,
                          onClipboardItemSent: widget.onClipboardItemSent,
                          isGloballyBusy:
                              isTransferring && svc.targetDeviceId != device.id,
                        )),
                  ],
                ],
              );
            },
          ),
        ),
      ],
    );
  }

  // ─── Header ────────────────────────────────────────────────────────────────

  Widget _buildHeader(AppLocalizations l10n) {
    return ApexHeader(
      icon: ApexIcons.sendPage,
      title: l10n.send,
      // The search itself is said in the body, which knows whether it runs.
      subtitle: l10n.availableDeviceCount(widget.devices.length),
    );
  }
}

// ─── Section Header ────────────────────────────────────────────────────────────

class _SectionHeader extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isDark;
  const _SectionHeader(
      {required this.icon, required this.label, required this.isDark});

  @override
  Widget build(BuildContext context) {
    final c = ApexColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 8, top: 4),
      child: Row(children: [
        Icon(icon, size: 14, color: c.inkFaint),
        const SizedBox(width: 6),
        Text(
          label,
          style: TextStyle(
            fontSize: 12,
            fontWeight: FontWeight.w600,
            color: c.inkFaint,
          ),
        ),
      ]),
    );
  }
}
