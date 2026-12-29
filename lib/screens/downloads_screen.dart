import 'dart:async';

import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';

import '../models/offline_file_record.dart';
import '../providers/app_settings_provider.dart';
import '../services/offline_download_service.dart';
import '../services/offline_thumbnail_service.dart';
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

  Future<void> _renameOfflineFile(
    BuildContext context,
    OfflineDownloadService service,
    OfflineFileRecord file,
    AppSettingsProvider settings,
  ) async {
    final s = settings.labels;
    final nextName = await showDialog<String>(
      context: context,
      builder: (_) => _RenameOfflineDialog(
        initialName: file.displayName,
        labels: s,
      ),
    );
    if (nextName == null || nextName == file.displayName || !mounted) return;
    await service.renameOfflineDisplayName(
      file.chatId,
      file.messageId,
      nextName,
    );
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          settings.t('downloads_renamed_snack', {'name': nextName}),
        ),
      ),
    );
  }

  Future<void> _confirmRemoveItem(
    BuildContext context,
    OfflineDownloadService service,
    OfflineFileRecord file,
    AppSettingsProvider settings,
  ) async {
    final s = settings.labels;
    final cs = Theme.of(context).colorScheme;
    final thumbService = _resolveThumbService(context);
    final displayName = _displayTitleFor(file);
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(s['downloads_remove_confirm_title']!),
        content: Text(
          settings.t('downloads_remove_confirm_body', {'name': displayName}),
        ),
        actions: [
          TextButton(
            key: const ValueKey('downloads-remove-cancel-btn'),
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(s['action_cancel']!),
          ),
          FilledButton(
            key: const ValueKey('downloads-remove-confirm-btn'),
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s['downloads_action_remove']!),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await service.removeOfflineCopy(file.chatId, file.messageId);
    if (thumbService != null) {
      await thumbService.removeThumbnail(file.chatId, file.messageId);
    }
    if (!context.mounted) return;
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        behavior: SnackBarBehavior.floating,
        content: Text(
          settings.t('offline_unpinned_snack', {'name': displayName}),
        ),
      ),
    );
  }

  Future<void> _confirmClearAll(
    BuildContext context,
    OfflineDownloadService service,
    AppSettingsProvider settings,
  ) async {
    final s = settings.labels;
    final cs = Theme.of(context).colorScheme;
    final thumbService = _resolveThumbService(context);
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
            style: FilledButton.styleFrom(
              backgroundColor: cs.error,
              foregroundColor: cs.onError,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(s['downloads_clear_all']!),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) {
      await service.clearAllOfflineCopies();
      if (thumbService != null) {
        await thumbService.clearAllThumbnails();
      }
    }
  }

  OfflineThumbnailService? _resolveThumbService(BuildContext context) {
    try {
      return context.read<OfflineThumbnailService?>();
    } catch (_) {
      return null;
    }
  }

  OfflineThumbnailService? _watchThumbService(BuildContext context) {
    try {
      return context.watch<OfflineThumbnailService?>();
    } catch (_) {
      return null;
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

  String _displayTitleFor(OfflineFileRecord file) {
    final name = file.displayName;
    if (file.isEncrypted && name.toLowerCase().endsWith('.tvenc')) {
      final stripped = name.substring(0, name.length - 6).trim();
      if (stripped.isNotEmpty) return stripped;
    }
    return name;
  }

  String _formatBadge(OfflineFileRecord file, Map<String, String> s) {
    if (file.isEncrypted) return s['downloads_encrypted_badge']!;
    final ext = p.extension(_displayTitleFor(file)).replaceFirst('.', '').toUpperCase();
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
    final thumbService = _watchThumbService(context);
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final hPad = AppBreakpoints.horizontalInset(context);

    final allItems = service.items;
    final filtered = _filtered(allItems);

    final content = Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        // Compact 1-row storage summary strip
        Padding(
          padding: EdgeInsets.fromLTRB(hPad, 10, hPad, 6),
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: cs.surfaceContainerLow,
              borderRadius: BorderRadius.circular(12),
              border: Border.all(
                color: cs.outlineVariant.withValues(alpha: 0.45),
              ),
            ),
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
              child: Row(
                children: [
                  const AppIconBadge(
                    icon: Icons.offline_pin_rounded,
                    size: 34,
                    iconSize: 18,
                    radius: 10,
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text.rich(
                          TextSpan(
                            children: [
                              TextSpan(
                                text: settings.t('downloads_summary_files', {
                                  'count': '${allItems.length}',
                                }),
                                style: theme.textTheme.labelLarge?.copyWith(
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                              TextSpan(
                                text: ' · ${formatSize(service.totalBytes)}',
                                style: theme.textTheme.bodySmall?.copyWith(
                                  color: cs.onSurfaceVariant,
                                  fontWeight: FontWeight.w600,
                                ),
                              ),
                            ],
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        const SizedBox(height: 2),
                        Row(
                          children: [
                            Icon(
                              Icons.shield_outlined,
                              size: 12,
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
                      ],
                    ),
                  ),
                  if (allItems.isNotEmpty) ...[
                    const SizedBox(width: 6),
                    TextButton(
                      key: const ValueKey('downloads-clear-all-btn'),
                      onPressed: () =>
                          _confirmClearAll(context, service, settings),
                      style: TextButton.styleFrom(
                        foregroundColor: cs.onSurfaceVariant,
                        visualDensity: VisualDensity.compact,
                        padding: const EdgeInsets.symmetric(
                          horizontal: 10,
                          vertical: 6,
                        ),
                        minimumSize: const Size(0, 32),
                        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                      ),
                      child: Text(
                        s['downloads_clear_all']!,
                        style: theme.textTheme.labelSmall?.copyWith(
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ],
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
                    final displayTitle = _displayTitleFor(file);

                    return Material(
                      color: cs.surfaceContainerLow,
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(12),
                        side: BorderSide(
                          color: cs.outlineVariant.withValues(alpha: 0.42),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: ValueKey('downloads-card-$itemKey'),
                        onTap: () => widget.onOpenItem(item),
                        child: Padding(
                          padding: const EdgeInsets.fromLTRB(10, 10, 4, 10),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.center,
                            children: [
                              _OfflineThumbTile(
                                key: ValueKey('offline-thumb-$itemKey'),
                                file: file,
                                thumbService: thumbService,
                                progressFraction: fraction,
                                fallbackIcon: _kindIcon(
                                  file.kind,
                                  isEncrypted: file.isEncrypted,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Text(
                                      displayTitle,
                                      maxLines: 2,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.bodyMedium
                                          ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            height: 1.2,
                                          ),
                                    ),
                                    const SizedBox(height: 4),
                                    Wrap(
                                      crossAxisAlignment:
                                          WrapCrossAlignment.center,
                                      spacing: 6,
                                      runSpacing: 2,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                            horizontal: 5,
                                            vertical: 1.5,
                                          ),
                                          decoration: BoxDecoration(
                                            color: file.isEncrypted
                                                ? cs.tertiaryContainer
                                                : cs.surfaceContainerHighest,
                                            borderRadius:
                                                BorderRadius.circular(5),
                                          ),
                                          child: Text(
                                            _formatBadge(file, s),
                                            style: theme.textTheme.labelSmall
                                                ?.copyWith(
                                                  fontSize: 10,
                                                  fontWeight: FontWeight.w700,
                                                  color: file.isEncrypted
                                                      ? cs.onTertiaryContainer
                                                      : cs.onSurfaceVariant,
                                                ),
                                          ),
                                        ),
                                        Text(
                                          '${_originLabel(file)} · ${formatSize(file.size)}',
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: theme.textTheme.labelSmall
                                              ?.copyWith(
                                                color: cs.onSurfaceVariant,
                                              ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(height: 2),
                                    Text(
                                      progressText,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: theme.textTheme.labelSmall
                                          ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                            fontWeight: FontWeight.w600,
                                          ),
                                    ),
                                  ],
                                ),
                              ),
                              PopupMenuButton<String>(
                                key: ValueKey('downloads-menu-$itemKey'),
                                icon: Icon(
                                  Icons.more_vert_rounded,
                                  size: 20,
                                  color: cs.onSurfaceVariant,
                                ),
                                padding: EdgeInsets.zero,
                                splashRadius: 20,
                                onSelected: (action) {
                                  switch (action) {
                                    case 'open':
                                      widget.onOpenItem(item);
                                    case 'rename':
                                      unawaited(
                                        _renameOfflineFile(
                                          context,
                                          service,
                                          file,
                                          settings,
                                        ),
                                      );
                                    case 'remove':
                                      unawaited(
                                        _confirmRemoveItem(
                                          context,
                                          service,
                                          file,
                                          settings,
                                        ),
                                      );
                                  }
                                },
                                itemBuilder: (ctx) => [
                                  PopupMenuItem<String>(
                                    key: ValueKey('downloads-open-$itemKey'),
                                    value: 'open',
                                    child: Row(
                                      children: [
                                        Icon(
                                          file.kind == ViewerKind.video
                                              ? Icons.play_arrow_rounded
                                              : Icons.menu_book_rounded,
                                          size: 18,
                                          color: cs.primary,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(_resumeLabel(file.kind, s)),
                                      ],
                                    ),
                                  ),
                                  PopupMenuItem<String>(
                                    key: ValueKey('downloads-rename-$itemKey'),
                                    value: 'rename',
                                    child: Row(
                                      children: [
                                        const Icon(
                                          Icons
                                              .drive_file_rename_outline_rounded,
                                          size: 18,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(s['downloads_action_rename']!),
                                      ],
                                    ),
                                  ),
                                  const PopupMenuDivider(height: 8),
                                  PopupMenuItem<String>(
                                    key: ValueKey('downloads-remove-$itemKey'),
                                    value: 'remove',
                                    child: Row(
                                      children: [
                                        Icon(
                                          Icons.delete_outline_rounded,
                                          size: 18,
                                          color: cs.error,
                                        ),
                                        const SizedBox(width: 10),
                                        Text(
                                          s['downloads_action_remove']!,
                                          style: TextStyle(color: cs.error),
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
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

class _OfflineThumbTile extends StatefulWidget {
  const _OfflineThumbTile({
    super.key,
    required this.file,
    required this.thumbService,
    required this.progressFraction,
    required this.fallbackIcon,
  });

  final OfflineFileRecord file;
  final OfflineThumbnailService? thumbService;
  final double progressFraction;
  final IconData fallbackIcon;

  @override
  State<_OfflineThumbTile> createState() => _OfflineThumbTileState();
}

class _OfflineThumbTileState extends State<_OfflineThumbTile> {
  int _lastRequestedKeyHash = 0;
  bool? _lastUnlocked;

  bool get _supportsThumb =>
      widget.file.kind == ViewerKind.video ||
      widget.file.kind == ViewerKind.comic;

  void _maybeRequestThumbnail() {
    final service = widget.thumbService;
    if (service == null || !_supportsThumb) return;
    if (widget.file.isEncrypted && !service.isVaultUnlocked) return;
    final cached = service.getCachedBytes(
      widget.file,
      isVaultUnlocked: service.isVaultUnlocked,
    );
    if (cached != null) return;
    final reqHash = Object.hash(
      widget.file.chatId,
      widget.file.messageId,
      service.isVaultUnlocked,
    );
    if (reqHash == _lastRequestedKeyHash) return;
    _lastRequestedKeyHash = reqHash;
    unawaited(service.requestThumbnail(widget.file));
  }

  @override
  void initState() {
    super.initState();
    _lastUnlocked = widget.thumbService?.isVaultUnlocked;
    _maybeRequestThumbnail();
  }

  @override
  void didUpdateWidget(covariant _OfflineThumbTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    final unlockedNow = widget.thumbService?.isVaultUnlocked;
    if (oldWidget.file.chatId != widget.file.chatId ||
        oldWidget.file.messageId != widget.file.messageId ||
        oldWidget.thumbService != widget.thumbService ||
        _lastUnlocked != unlockedNow) {
      _lastRequestedKeyHash = 0;
      _lastUnlocked = unlockedNow;
    }
    _maybeRequestThumbnail();
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final service = widget.thumbService;
    final isUnlocked = service?.isVaultUnlocked ?? false;
    final thumbBytes = (_supportsThumb && service != null)
        ? service.getCachedBytes(widget.file, isVaultUnlocked: isUnlocked)
        : null;

    final progressBar = widget.progressFraction > 0
        ? Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: SizedBox(
              height: 3,
              child: LinearProgressIndicator(
                value: widget.progressFraction,
                backgroundColor: Colors.black.withValues(alpha: 0.35),
                valueColor: AlwaysStoppedAnimation<Color>(cs.primary),
              ),
            ),
          )
        : const SizedBox.shrink();

    if (thumbBytes != null && thumbBytes.isNotEmpty) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: SizedBox(
          width: 96,
          height: 58,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Image.memory(
                thumbBytes,
                fit: BoxFit.cover,
                gaplessPlayback: true,
              ),
              if (widget.file.kind == ViewerKind.video)
                Center(
                  child: DecoratedBox(
                    decoration: BoxDecoration(
                      color: Colors.black.withValues(alpha: 0.48),
                      shape: BoxShape.circle,
                    ),
                    child: const Padding(
                      padding: EdgeInsets.all(4),
                      child: Icon(
                        Icons.play_arrow_rounded,
                        size: 18,
                        color: Colors.white,
                      ),
                    ),
                  ),
                ),
              progressBar,
            ],
          ),
        ),
      );
    }

    final effectiveFallbackIcon =
        (widget.file.isEncrypted &&
            isUnlocked &&
            widget.file.kind == ViewerKind.video)
        ? Icons.play_circle_outline_rounded
        : widget.fallbackIcon;

    return ClipRRect(
      borderRadius: BorderRadius.circular(10),
      child: SizedBox(
        width: _supportsThumb ? 96 : 48,
        height: _supportsThumb ? 58 : 48,
        child: Stack(
          fit: StackFit.expand,
          children: [
            ColoredBox(
              color: AppUiTokens.softPrimaryFill(cs, brightness),
              child: Center(
                child: Icon(
                  effectiveFallbackIcon,
                  size: 22,
                  color: cs.primary,
                ),
              ),
            ),
            progressBar,
          ],
        ),
      ),
    );
  }
}

class _RenameOfflineDialog extends StatefulWidget {
  const _RenameOfflineDialog({
    required this.initialName,
    required this.labels,
  });

  final String initialName;
  final Map<String, String> labels;

  @override
  State<_RenameOfflineDialog> createState() => _RenameOfflineDialogState();
}

class _RenameOfflineDialogState extends State<_RenameOfflineDialog> {
  late final TextEditingController _controller =
      TextEditingController(text: widget.initialName);
  String? _errorText;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  void _submit() {
    final trimmed = _controller.text.trim();
    if (trimmed.isEmpty) {
      setState(() => _errorText = widget.labels['downloads_rename_hint']!);
      return;
    }
    Navigator.pop(context, trimmed);
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.labels;
    return AlertDialog(
      title: Text(s['downloads_rename_title']!),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            s['downloads_rename_subtitle']!,
            style: Theme.of(context).textTheme.bodySmall?.copyWith(
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
          ),
          const SizedBox(height: 12),
          TextField(
            key: const ValueKey('downloads-rename-input'),
            controller: _controller,
            autofocus: true,
            textInputAction: TextInputAction.done,
            onChanged: (_) {
              if (_errorText != null) setState(() => _errorText = null);
            },
            onSubmitted: (_) => _submit(),
            decoration: InputDecoration(
              hintText: s['downloads_rename_hint']!,
              errorText: _errorText,
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(s['action_cancel']!),
        ),
        FilledButton(
          key: const ValueKey('downloads-rename-save-btn'),
          onPressed: _submit,
          child: Text(s['action_save']!),
        ),
      ],
    );
  }
}
