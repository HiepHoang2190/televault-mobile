import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../models/offline_file_record.dart';
import '../providers/app_settings_provider.dart';
import '../services/offline_download_service.dart';
import '../utils/file_viewer_kind.dart';
import '../widgets/app_breakpoints.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/entry_tile.dart';

/// Manager screen for durable, auto-evict-exempt offline downloads.
class DownloadsScreen extends StatefulWidget {
  final void Function(OfflineFileWithProgress item) onOpenItem;
  final bool showAppBar;

  const DownloadsScreen({
    super.key,
    required this.onOpenItem,
    this.showAppBar = false,
  });

  @override
  State<DownloadsScreen> createState() => _DownloadsScreenState();
}

class _DownloadsScreenState extends State<DownloadsScreen> {
  final TextEditingController _searchController = TextEditingController();
  String _query = '';
  OfflineFilterCategory _category = OfflineFilterCategory.all;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _confirmClearAll(
    BuildContext context,
    OfflineDownloadService service,
    AppSettingsProvider settings,
  ) async {
    final s = settings.labels;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s['downloads_clear_all']!),
        content: Text(s['downloads_clear_all_confirm']!),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s['action_cancel']!),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s['downloads_clear_all']!),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await service.clearAllOfflineCopies();
    }
  }

  String _filterLabel(OfflineFilterCategory cat, Map<String, String> s) {
    return switch (cat) {
      OfflineFilterCategory.all => s['downloads_filter_all']!,
      OfflineFilterCategory.video => s['downloads_filter_video']!,
      OfflineFilterCategory.comic => s['downloads_filter_comic']!,
      OfflineFilterCategory.ebook => s['downloads_filter_ebook']!,
      OfflineFilterCategory.other => s['downloads_filter_other']!,
    };
  }

  String _formatBadge(OfflineFileRecord file, Map<String, String> s) {
    if (file.isEncrypted) return s['downloads_encrypted_badge']!;
    final ext = p.extension(file.displayName).replaceFirst('.', '').toUpperCase();
    if (ext.isNotEmpty) return ext;
    return file.kind.name.toUpperCase();
  }

  String _originLabel(OfflineFileRecord file) {
    final dir = p.posix.dirname(file.vaultPath);
    if (dir == '/' || dir == '.') return file.vaultTitle;
    return '${file.vaultTitle} · $dir';
  }

  String _resumeLabel(ViewerKind kind, Map<String, String> s) {
    return switch (kind) {
      ViewerKind.comic ||
      ViewerKind.ebook ||
      ViewerKind.pdf => s['downloads_action_resume_read']!,
      ViewerKind.video => s['downloads_action_resume_play']!,
      ViewerKind.image ||
      ViewerKind.text ||
      ViewerKind.other => s['downloads_action_open']!,
    };
  }

  IconData _kindIcon(ViewerKind kind, {bool isEncrypted = false}) {
    if (isEncrypted) return Icons.lock_rounded;
    return switch (kind) {
      ViewerKind.comic => Icons.menu_book_rounded,
      ViewerKind.ebook => Icons.auto_stories_rounded,
      ViewerKind.video => Icons.play_circle_outline_rounded,
      ViewerKind.pdf => Icons.picture_as_pdf_rounded,
      ViewerKind.image => Icons.image_outlined,
      ViewerKind.text => Icons.description_outlined,
      ViewerKind.other => Icons.insert_drive_file_outlined,
    };
  }

  List<OfflineFileWithProgress> _filtered(List<OfflineFileWithProgress> items) {
    final q = _query.trim().toLowerCase();
    return items.where((item) {
      if (_category != OfflineFilterCategory.all &&
          filterCategoryOf(item.file.kind) != _category) {
        return false;
      }
      if (q.isNotEmpty) {
        final nameMatch = item.file.displayName.toLowerCase().contains(q);
        final pathMatch = item.file.vaultPath.toLowerCase().contains(q);
        final vaultMatch = item.file.vaultTitle.toLowerCase().contains(q);
        if (!nameMatch && !pathMatch && !vaultMatch) return false;
      }
      return true;
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final service = context.watch<OfflineDownloadService>();
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final hPad = AppBreakpoints.horizontalInset(context);

    final allItems = service.items;
    final filtered = _filtered(allItems);

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Storage summary card
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 12, hPad, 8),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compactSummary = constraints.maxWidth < 420;
                  final exemptBadge = Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 8,
                      vertical: 3,
                    ),
                    decoration: BoxDecoration(
                      color: AppUiTokens.softPrimaryFill(cs, brightness),
                      borderRadius: BorderRadius.circular(999),
                      border: Border.all(
                        color: AppUiTokens.softPrimaryBorder(cs, brightness),
                      ),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(
                          Icons.shield_outlined,
                          size: 13,
                          color: cs.primary,
                        ),
                        const SizedBox(width: 4),
                        Flexible(
                          child: Text(
                            s['downloads_exempt_badge']!,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.labelSmall?.copyWith(
                              color: cs.primary,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ],
                    ),
                  );
                  final clearButton = allItems.isNotEmpty
                      ? TextButton.icon(
                          key: const ValueKey('downloads-clear-all-btn'),
                          onPressed: () =>
                              _confirmClearAll(context, service, settings),
                          icon: const Icon(
                            Icons.delete_sweep_outlined,
                            size: 18,
                          ),
                          label: Text(s['downloads_clear_all']!),
                        )
                      : null;
                  final infoColumn = Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Wrap(
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          Text(
                            settings.t('downloads_summary_files', {
                              'count': '${allItems.length}',
                            }),
                            style: theme.textTheme.titleSmall?.copyWith(
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          Text(
                            '· ${formatSize(service.totalBytes)}',
                            style: theme.textTheme.bodyMedium?.copyWith(
                              color: cs.onSurfaceVariant,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      exemptBadge,
                    ],
                  );
                  final topRow = Row(
                    children: [
                      const AppIconBadge(
                        icon: Icons.offline_pin_rounded,
                        size: 40,
                        iconSize: 20,
                        radius: 12,
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: infoColumn),
                      if (!compactSummary && clearButton != null) clearButton,
                    ],
                  );
                  if (!compactSummary || clearButton == null) {
                    return topRow;
                  }
                  return Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      topRow,
                      const SizedBox(height: 8),
                      Align(
                        alignment: Alignment.centerRight,
                        child: clearButton,
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),

        // Search input + rounded format dropdown (no horizontal scrolling chip bar)
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 4, hPad, 10),
          child: LayoutBuilder(
            builder: (context, constraints) {
              final stackControls = constraints.maxWidth < 360;
              final searchField = TextField(
                key: const ValueKey('downloads-search-field'),
                controller: _searchController,
                onChanged: (value) => setState(() => _query = value),
                decoration: InputDecoration(
                  hintText: s['downloads_search_hint']!,
                  prefixIcon: const Icon(Icons.search_rounded, size: 20),
                  suffixIcon: _query.isNotEmpty
                      ? IconButton(
                          icon: const Icon(Icons.close_rounded, size: 18),
                          onPressed: () {
                            _searchController.clear();
                            setState(() => _query = '');
                          },
                        )
                      : null,
                  isDense: true,
                  contentPadding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 10,
                  ),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.6),
                    ),
                  ),
                  enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(12),
                    borderSide: BorderSide(
                      color: cs.outlineVariant.withValues(alpha: 0.5),
                    ),
                  ),
                ),
              );
              final formatDropdown = Container(
                padding: const EdgeInsets.symmetric(horizontal: 10),
                decoration: BoxDecoration(
                  color: cs.surfaceContainerLow,
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: cs.outlineVariant.withValues(alpha: 0.55),
                  ),
                ),
                child: DropdownButtonHideUnderline(
                  child: DropdownButton<OfflineFilterCategory>(
                    key: const ValueKey('downloads-format-dropdown'),
                    value: _category,
                    isExpanded: stackControls,
                    borderRadius: BorderRadius.circular(12),
                    icon: const Icon(Icons.keyboard_arrow_down_rounded),
                    items: [
                      for (final cat in OfflineFilterCategory.values)
                        DropdownMenuItem(
                          value: cat,
                          child: Text(
                            _filterLabel(cat, s),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: theme.textTheme.bodySmall?.copyWith(
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                    ],
                    onChanged: (next) {
                      if (next != null) setState(() => _category = next);
                    },
                  ),
                ),
              );
              if (stackControls) {
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    searchField,
                    const SizedBox(height: 8),
                    formatDropdown,
                  ],
                );
              }
              return Row(
                children: [
                  Expanded(child: searchField),
                  const SizedBox(width: 10),
                  formatDropdown,
                ],
              );
            },
          ),
        ),

        const Divider(height: 1),

        // List body
        Expanded(
          child: allItems.isEmpty
              ? AppEmptyState(
                  icon: Icons.offline_pin_outlined,
                  title: s['downloads_empty_title']!,
                  subtitle: s['downloads_empty_subtitle']!,
                )
              : filtered.isEmpty
              ? AppEmptyState(
                  icon: Icons.search_off_rounded,
                  title: s['downloads_empty_filtered']!,
                )
              : ListView.separated(
                  padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 24),
                  itemCount: filtered.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 8),
                  itemBuilder: (context, index) {
                    final item = filtered[index];
                    final file = item.file;
                    final progress = item.progress;
                    final fraction = (progress?.progressFraction ?? 0.0).clamp(
                      0.0,
                      1.0,
                    );
                    final progressText = formatReadingProgressSummary(
                      file.kind,
                      progress,
                      settings.t,
                    );
                    final itemKey = '${file.chatId}-${file.messageId}';

                    return DecoratedBox(
                      decoration: BoxDecoration(
                        color: cs.surfaceContainerLow,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(
                          color: cs.outlineVariant.withValues(alpha: 0.45),
                        ),
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Container(
                                  width: 40,
                                  height: 40,
                                  decoration: BoxDecoration(
                                    color: AppUiTokens.softPrimaryFill(
                                      cs,
                                      brightness,
                                    ),
                                    borderRadius: BorderRadius.circular(10),
                                  ),
                                  child: Icon(
                                    _kindIcon(
                                      file.kind,
                                      isEncrypted: file.isEncrypted,
                                    ),
                                    size: 20,
                                    color: cs.primary,
                                  ),
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment: CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        file.displayName,
                                        maxLines: 1,
                                        overflow: TextOverflow.ellipsis,
                                        style: theme.textTheme.titleSmall?.copyWith(
                                          fontWeight: FontWeight.w600,
                                        ),
                                      ),
                                      const SizedBox(height: 4),
                                      Wrap(
                                        crossAxisAlignment:
                                            WrapCrossAlignment.center,
                                        spacing: 6,
                                        runSpacing: 4,
                                        children: [
                                          Container(
                                            padding: const EdgeInsets.symmetric(
                                              horizontal: 6,
                                              vertical: 2,
                                            ),
                                            decoration: BoxDecoration(
                                              color: file.isEncrypted
                                                  ? cs.tertiaryContainer
                                                  : cs.surfaceContainerHighest,
                                              borderRadius: BorderRadius.circular(
                                                6,
                                              ),
                                            ),
                                            child: Text(
                                              _formatBadge(file, s),
                                              style: theme.textTheme.labelSmall
                                                  ?.copyWith(
                                                    fontWeight: FontWeight.w700,
                                                    color: file.isEncrypted
                                                        ? cs.onTertiaryContainer
                                                        : cs.onSurfaceVariant,
                                                  ),
                                            ),
                                          ),
                                          Text(
                                            _originLabel(file),
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color: cs.onSurfaceVariant,
                                                ),
                                          ),
                                          Text(
                                            '· ${formatSize(file.size)}',
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                                  color: cs.onSurfaceVariant,
                                                ),
                                          ),
                                        ],
                                      ),
                                    ],
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Row(
                              children: [
                                Expanded(
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(999),
                                    child: LinearProgressIndicator(
                                      value: fraction,
                                      minHeight: 5,
                                      backgroundColor:
                                          cs.surfaceContainerHighest,
                                    ),
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Flexible(
                                  child: Text(
                                    progressText,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: theme.textTheme.labelSmall?.copyWith(
                                      color: cs.onSurfaceVariant,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            const SizedBox(height: 10),
                            Wrap(
                              alignment: WrapAlignment.end,
                              crossAxisAlignment: WrapCrossAlignment.center,
                              spacing: 8,
                              runSpacing: 6,
                              children: [
                                TextButton.icon(
                                  key: ValueKey('downloads-remove-$itemKey'),
                                  onPressed: () => service.removeOfflineCopy(
                                    file.chatId,
                                    file.messageId,
                                  ),
                                  icon: const Icon(
                                    Icons.delete_outline_rounded,
                                    size: 16,
                                  ),
                                  label: Text(s['downloads_action_remove']!),
                                ),
                                // Tier 2 Soft Primary action button
                                OutlinedButton.icon(
                                  key: ValueKey('downloads-open-$itemKey'),
                                  onPressed: () => widget.onOpenItem(item),
                                  style: OutlinedButton.styleFrom(
                                    backgroundColor: AppUiTokens.softPrimaryFill(
                                      cs,
                                      brightness,
                                    ),
                                    foregroundColor: cs.primary,
                                    side: BorderSide(
                                      color: AppUiTokens.softPrimaryBorder(
                                        cs,
                                        brightness,
                                      ),
                                    ),
                                    shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(10),
                                    ),
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 12,
                                      vertical: 6,
                                    ),
                                    visualDensity: VisualDensity.compact,
                                  ),
                                  icon: Icon(
                                    file.kind == ViewerKind.video
                                        ? Icons.play_arrow_rounded
                                        : Icons.menu_book_rounded,
                                    size: 16,
                                  ),
                                  label: Text(
                                    _resumeLabel(file.kind, s),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  },
                ),
        ),
      ],
    );

    if (widget.showAppBar) {
      return Scaffold(
        appBar: AppBar(title: Text(s['downloads_title']!)),
        body: content,
      );
    }
    return content;
  }
}
