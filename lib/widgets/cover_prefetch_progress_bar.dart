import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../services/cover_cache_service.dart';
import 'app_ui_components.dart';

/// Slim progress bar shown while batch-prefetching folder cover thumbnails.
class CoverPrefetchProgressBar extends StatelessWidget {
  final CoverPrefetchProgress? progress;
  final VoidCallback? onCancel;

  const CoverPrefetchProgressBar({
    super.key,
    required this.progress,
    this.onCancel,
  });

  @override
  Widget build(BuildContext context) {
    final p = progress;
    if (p == null || !p.running) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final settings = context.watch<AppSettingsProvider>();
    final title = p.currentTitle.isEmpty ? '…' : p.currentTitle;
    final ratio = p.total > 0 ? (p.processed / p.total).clamp(0.0, 1.0) : null;

    return Material(
      color: AppUiTokens.softPrimaryFill(cs, theme.brightness),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          LinearProgressIndicator(
            minHeight: 2,
            value: ratio,
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 4, 6, 4),
            child: Row(
              children: [
                SizedBox(
                  width: 14,
                  height: 14,
                  child: CircularProgressIndicator(
                    strokeWidth: 2,
                    color: cs.primary,
                  ),
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    settings.t('cover_prefetch_progress', {
                      'processed': '${p.processed}',
                      'total': '${p.total}',
                      'downloaded': '${p.downloaded}',
                      'cached': '${p.cached}',
                      'title': title,
                    }),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: cs.primary,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                if (onCancel != null)
                  TextButton(
                    key: const ValueKey<String>('cover-prefetch-cancel-btn'),
                    style: TextButton.styleFrom(
                      visualDensity: VisualDensity.compact,
                      minimumSize: const Size(0, 28),
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      foregroundColor: cs.primary,
                    ),
                    onPressed: onCancel,
                    child: Text(
                      settings.t('cover_prefetch_cancel'),
                      style: const TextStyle(
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
              ],
            ),
          ),
          const Divider(height: 1),
        ],
      ),
    );
  }
}
