import 'package:material_ui/material_ui.dart';

import '../l10n/generated/app_localizations.dart';
import '../models/transfer_progress.dart';
import '../services/transfer_progress_service.dart';
import 'apex_colors.dart';

/// Reusable widget that displays file transfer progress with batch support.
class TransferProgressIndicator extends StatelessWidget {
  /// Null on the TV, whose card has it among its own buttons, for the remote.
  final VoidCallback? onCancel;

  const TransferProgressIndicator({this.onCancel, super.key});

  @override
  Widget build(BuildContext context) {
    final c = ApexColors.of(context);
    final l10n = AppLocalizations.of(context);
    final svc = TransferProgressService();

    return StreamBuilder<TransferProgress?>(
      stream: svc.progressStream,
      builder: (context, snapshot) {
        final batch = svc.sending;
        final p = batch?.progress;
        final stopping = batch?.isCancelled ?? false;
        final cancelColor = stopping ? c.inactive : c.critical;
        final pct = p?.percentage ?? 0.0;
        final speed = p?.speedFormatted ?? '';
        final total = batch?.totalFiles ?? 1;
        final ended = batch?.currentFileIndex ?? 0;
        final current = ended + 1;
        final isBatch = total > 1;
        final batchPct = isBatch
            ? ((ended + (pct / 100)) / total * 100)
                .clamp(0.0, 100.0)
            : pct;

        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            // Header row: status + speed + cancel button
            Row(children: [
              const SizedBox(
                width: 16,
                height: 16,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  stopping
                      ? l10n.cancelling
                      : batch?.isZipping ?? false
                          ? l10n.compressingFolder
                          : isBatch
                              ? l10n.fileOfTotal(current, total)
                              : l10n.sending,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                ),
              ),
              if (speed.isNotEmpty)
                Text(speed,
                    style: TextStyle(fontSize: 11, color: c.inactive)),
              if (onCancel != null) const SizedBox(width: 8),
              if (onCancel != null) GestureDetector(
                onTap: stopping ? null : onCancel,
                child: Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: cancelColor.withValues(alpha: 0.1),
                    borderRadius: BorderRadius.circular(8),
                    border:
                        Border.all(color: cancelColor.withValues(alpha: 0.3)),
                  ),
                  child: Text(
                    l10n.cancel,
                    style: TextStyle(
                      fontSize: 11,
                      color: cancelColor,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ]),

            // Current file name
            if (p != null) ...[
              const SizedBox(height: 8),
              Text(
                p.fileName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ],

            const SizedBox(height: 8),

            // Current file progress bar
            ClipRRect(
              borderRadius: BorderRadius.circular(6),
              child: LinearProgressIndicator(
                value: pct > 0 ? pct / 100 : null,
                minHeight: 5,
                backgroundColor:
                    Theme.of(context).colorScheme.surfaceContainerHighest,
              ),
            ),
            const SizedBox(height: 3),
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  pct > 0 ? '${pct.toStringAsFixed(0)}%' : '',
                  style: TextStyle(fontSize: 10, color: c.inactive),
                ),
                if (p != null)
                  Text(
                    p.remainingTimeFormatted(l10n),
                    style: TextStyle(fontSize: 10, color: c.inactive),
                  ),
              ],
            ),

            // Batch progress bar — shown only for multi-file transfers
            if (isBatch) ...[
              const SizedBox(height: 8),
              Row(
                children: [
                  Expanded(
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(4),
                      child: LinearProgressIndicator(
                        value: batchPct / 100,
                        minHeight: 3,
                        backgroundColor: Theme.of(context)
                            .colorScheme
                            .primary
                            .withValues(alpha: 0.15),
                        valueColor: AlwaysStoppedAnimation(
                          Theme.of(context).colorScheme.primary,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    '${batchPct.toStringAsFixed(0)}%',
                    style: TextStyle(
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                      color: Theme.of(context).colorScheme.primary,
                    ),
                  ),
                ],
              ),
            ],
          ],
        );
      },
    );
  }
}
