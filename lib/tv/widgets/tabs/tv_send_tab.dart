import 'package:material_ui/material_ui.dart';

import '../../../l10n/generated/app_localizations.dart';
import '../../../models/device.dart';
import '../../../services/transfer_progress_service.dart';
import '../../../shared/apex_colors.dart';
import '../../../shared/apex_header.dart';
import '../../../shared/apex_icons.dart';
import '../../../shared/search_radar.dart';
import '../tv_focusable_widgets.dart';
import 'tv_send_device_card.dart';

class TVSendTab extends StatefulWidget {
  final List<Device> devices;
  final List<Device> pinnedDevices;
  final bool isRunning;
  final bool startFailed;
  final VoidCallback onRetry;
  final bool Function(String) isPinned;
  final Future<void> Function(Device) onPin;
  final Future<void> Function(String) onUnpin;
  final VoidCallback? onBackToSidebar;
  final FocusNode? contentFocusNode;
  const TVSendTab({
    required this.devices,
    required this.pinnedDevices,
    required this.isRunning,
    required this.startFailed,
    required this.onRetry,
    required this.isPinned,
    required this.onPin,
    required this.onUnpin,
    this.onBackToSidebar,
    this.contentFocusNode,
    super.key,
  });

  @override
  State<TVSendTab> createState() => _TVSendTabState();
}

class _TVSendTabState extends State<TVSendTab> {
  final FocusNode _retryFocus = FocusNode(debugLabel: 'retry-start');

  @override
  void dispose() {
    _retryFocus.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final hasAny = widget.devices.isNotEmpty || widget.pinnedDevices.isNotEmpty;
    return SafeArea(
      bottom: false,
      child: !hasAny ? _buildScanning() : _buildDeviceList(),
    );
  }

  Widget _buildScanning() {
    final c = ApexColors.of(context);
    final l10n = AppLocalizations.of(context);

    return Column(children: [
      _buildHeader(l10n),
      Expanded(
        child: Center(
          child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
            SearchRadar.tv(
                searching: widget.isRunning, failed: widget.startFailed),
            const SizedBox(height: 28),
            Text(
              widget.isRunning
                  ? l10n.discovering
                  : widget.startFailed
                      ? l10n.startFailed
                      : l10n.starting,
              textAlign: TextAlign.center,
              style: Theme.of(context)
                  .textTheme
                  .titleLarge
                  ?.copyWith(fontWeight: FontWeight.bold),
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
            if (widget.startFailed)
              // The content focus node: the remote reaches it from the sidebar.
              TVFocusableButton(
                focusNode: widget.contentFocusNode ?? _retryFocus,
                onTap: widget.onRetry,
                color: c.warning,
                label: l10n.retry,
              ),
          ]),
        ),
      ),
    ]);
  }

  Widget _buildDeviceList() {
    final l10n = AppLocalizations.of(context);
    final isDark = Theme.of(context).brightness == Brightness.dark;

    // الأجهزة الجديدة = المكتشفة وليست مثبتة
    final newDevices =
        widget.devices.where((d) => !widget.isPinned(d.id)).toList();

    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      _buildHeader(l10n),
      Expanded(
        child: StreamBuilder<dynamic>(
          stream: TransferProgressService().progressStream,
          builder: (context, snapshot) {
            final svc = TransferProgressService();
            final isTransferring = svc.isTransferring;
            return ListView(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 40),
              children: [
                // ─── الأجهزة المثبتة
                if (widget.pinnedDevices.isNotEmpty) ...[
                  _TVSectionHeader(
                    icon: ApexIcons.favorite,
                    label: l10n.pinnedDevices,
                    isDark: isDark,
                  ),
                  ...widget.pinnedDevices.asMap().entries.map((entry) {
                    final i = entry.key;
                    final pinned = entry.value;
                    final active = widget.devices
                        .where((d) => d.id == pinned.id)
                        .firstOrNull;
                    return TVDeviceCard(
                      device: active ?? pinned,
                      isActive: active != null,
                      isPinned: true,
                      onPin: () => widget.onPin(active ?? pinned),
                      onUnpin: () => widget.onUnpin(pinned.id),
                      isGloballyBusy: isTransferring &&
                          svc.targetDeviceId != (active?.id ?? pinned.id),
                      autofocus: i == 0 && widget.pinnedDevices.isNotEmpty,
                      contentFocusNode: i == 0 ? widget.contentFocusNode : null,
                      onBackToSidebar: widget.onBackToSidebar,
                    );
                  }),
                  const SizedBox(height: 8),
                ],
                // ─── الأجهزة الجديدة
                if (newDevices.isNotEmpty) ...[
                  _TVSectionHeader(
                    icon: Icons.devices_rounded,
                    label: l10n.newDevices,
                    isDark: isDark,
                  ),
                  ...newDevices.asMap().entries.map((entry) {
                    final i = entry.key;
                    final device = entry.value;
                    final isTarget =
                        isTransferring && svc.targetDeviceId == device.id;
                    return TVDeviceCard(
                      device: device,
                      isActive: true,
                      isPinned: false,
                      onPin: () => widget.onPin(device),
                      onUnpin: () => widget.onUnpin(device.id),
                      isGloballyBusy: isTransferring && !isTarget,
                      autofocus: i == 0 && widget.pinnedDevices.isEmpty,
                      contentFocusNode: i == 0 && widget.pinnedDevices.isEmpty
                          ? widget.contentFocusNode
                          : null,
                      onBackToSidebar: widget.onBackToSidebar,
                    );
                  }),
                ],
              ],
            );
          },
        ),
      ),
    ]);
  }

  Widget _buildHeader(AppLocalizations l10n) {
    return ApexHeader(
      icon: ApexIcons.sendPage,
      title: l10n.send,
      subtitle: l10n.availableDeviceCount(widget.devices.length),
    );
  }
}

// ─── TV Section Header ────────────────────────────────────────────────────────

class _TVSectionHeader extends StatelessWidget {
  final IconData icon;
  final String label;
  final bool isDark;
  const _TVSectionHeader(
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
