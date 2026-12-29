import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../providers/session_provider.dart';
import '../providers/shared_vault_provider.dart';
import '../providers/vault_provider.dart';
import '../screens/transfers_screen.dart';
import '../services/transfer_service.dart';
import '../utils/search_history.dart';
import '../utils/trash.dart';
import 'app_ui_components.dart';
import 'browse_scope_dropdown.dart';

/// Unified Crawler Mobile-style 2-tier borderless top header:
/// - Row 1: Menu button + contextual pill (`BrowseScopeDropdown` on My Vault,
///   section pill on other tabs) + compact utility actions (Fetch covers, Sync,
///   View toggle, contextual actions).
/// - Row 2 (browsing tabs & active search): Borderless full-width search
///   capsule with inline trailing `Chỉ tên thư mục` toggle pill matching Desktop.
class DriveTopBar extends StatefulWidget {
  final bool showMenuButton;
  final VoidCallback? onMenuPressed;
  final bool showCompactMenuButton;
  final VoidCallback? onCompactMenuPressed;
  final VoidCallback? onRescanPressed;
  final VoidCallback? onPrefetchCoversPressed;
  final bool prefetchCoversRunning;

  const DriveTopBar({
    super.key,
    this.showMenuButton = false,
    this.onMenuPressed,
    this.showCompactMenuButton = false,
    this.onCompactMenuPressed,
    this.onRescanPressed,
    this.onPrefetchCoversPressed,
    this.prefetchCoversRunning = false,
  });

  @override
  State<DriveTopBar> createState() => _DriveTopBarState();
}

class _DriveTopBarState extends State<DriveTopBar> {
  late final TextEditingController _controller;
  late final FocusNode _focusNode;
  DriveSection? _lastSection;
  List<String> _searchHistory = const [];

  @override
  void initState() {
    super.initState();
    String initialQuery = '';
    try {
      initialQuery = context.read<DriveUiProvider>().searchQuery;
    } catch (_) {}
    _controller = TextEditingController(text: initialQuery);
    _focusNode = FocusNode()..addListener(_onFocusChange);
  }

  void _onFocusChange() {
    if (_focusNode.hasFocus) {
      _loadSearchHistory();
    }
    if (mounted) setState(() {});
  }

  Future<void> _loadSearchHistory() async {
    try {
      final session = context.read<SessionProvider>();
      if (!session.hasBoot) return;
      final loaded = await session.accountDb.getSearchHistory();
      if (mounted) setState(() => _searchHistory = loaded);
    } catch (_) {}
  }

  Future<void> _saveSearchTerm(String query) async {
    final trimmed = query.trim();
    if (trimmed.isEmpty) return;
    try {
      final session = context.read<SessionProvider>();
      if (!session.hasBoot) return;
      final latest = await session.accountDb.getSearchHistory();
      final next = addSearchHistory(latest, trimmed);
      await session.accountDb.setSearchHistory(next);
      if (mounted) setState(() => _searchHistory = next);
    } catch (_) {}
  }

  Future<void> _removeSearchTerm(String query) async {
    try {
      final session = context.read<SessionProvider>();
      if (!session.hasBoot) return;
      final latest = await session.accountDb.getSearchHistory();
      final next = removeSearchHistoryItem(latest, query);
      await session.accountDb.setSearchHistory(next);
      if (mounted) setState(() => _searchHistory = next);
    } catch (_) {}
  }

  @override
  void dispose() {
    _focusNode.removeListener(_onFocusChange);
    _focusNode.dispose();
    _controller.dispose();
    super.dispose();
  }

  TransferQueue? _maybeQueue(BuildContext context) {
    try {
      return context.read<SessionProvider>().queue;
    } catch (_) {
      return null;
    }
  }

  VaultProvider? _maybeVault(BuildContext context) {
    try {
      return Provider.of<VaultProvider>(context);
    } catch (_) {
      return null;
    }
  }

  SharedVaultProvider? _maybeSharedVault(BuildContext context) {
    try {
      return Provider.of<SharedVaultProvider>(context);
    } catch (_) {
      return null;
    }
  }

  Widget _buildPrimaryPill(
    BuildContext context,
    DriveUiProvider ui,
    VaultProvider? vp,
    Map<String, String> s,
    bool inTrash,
  ) {
    if (ui.section == DriveSection.vault &&
        vp != null &&
        !inTrash &&
        !ui.isSearching) {
      return const BrowseScopeDropdown(compactOverride: false);
    }
    final (IconData icon, String label) = switch (ui.section) {
      DriveSection.vault when inTrash => (
          Icons.delete_outline_rounded,
          s['nav_trash'] ?? 'Trash',
        ),
      DriveSection.vault => (
          Icons.home_rounded,
          s['nav_vault'] ?? 'My Vault',
        ),
      DriveSection.sharedVaults => (
          Icons.people_rounded,
          s['shared_vault_title'] ?? 'Shared with me',
        ),
      DriveSection.tags => (
          Icons.label_rounded,
          s['nav_tags'] ?? 'Tags',
        ),
      DriveSection.transfers => (
          Icons.swap_vert_rounded,
          s['transfers_title'] ?? 'Transfers',
        ),
      DriveSection.downloads => (
          Icons.offline_pin_rounded,
          s['downloads_title'] ?? 'Downloads',
        ),
      DriveSection.settings => (
          Icons.settings_rounded,
          s['settings_title'] ?? 'Settings',
        ),
    };
    return _HeaderSectionPill(icon: icon, label: label);
  }

  @override
  Widget build(BuildContext context) {
    final ui = context.watch<DriveUiProvider>();
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final queue = _maybeQueue(context);
    final vp = _maybeVault(context);
    final sv = _maybeSharedVault(context);
    final inTrash = ui.section == DriveSection.vault &&
        vp != null &&
        isTrashOrInTrash(vp.currentFolder);

    if (_lastSection != null && _lastSection != ui.section && _focusNode.hasFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _focusNode.hasFocus) _focusNode.unfocus();
      });
    }
    _lastSection = ui.section;

    if (_controller.text != ui.searchQuery) {
      final targetQuery = ui.searchQuery;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _controller.text == targetQuery) return;
        _controller.value = TextEditingValue(
          text: targetQuery,
          selection: TextSelection.collapsed(offset: targetQuery.length),
        );
      });
    }

    final showSearchRow = ui.isSearching ||
        ui.section == DriveSection.vault ||
        ui.section == DriveSection.sharedVaults ||
        ui.section == DriveSection.tags;

    final showRescanBtn = ui.section == DriveSection.vault &&
        !inTrash &&
        !ui.isSearching &&
        widget.onRescanPressed != null;

    final showPrefetchCoversBtn = widget.onPrefetchCoversPressed != null &&
        ((ui.section == DriveSection.vault && !inTrash && !ui.isSearching) ||
            (ui.section == DriveSection.sharedVaults &&
                sv?.activeVaultId != null &&
                !ui.isSearching));

    final showViewToggle = ui.section == DriveSection.vault ||
        (ui.section == DriveSection.sharedVaults && sv?.activeVaultId != null) ||
        ui.isSearching;

    final showSharedScanBtn = ui.section == DriveSection.sharedVaults &&
        sv != null &&
        sv.activeVaultId == null &&
        sv.vaults.isNotEmpty &&
        !ui.isSearching;

    final showClearTransfersBtn =
        ui.section == DriveSection.transfers && queue != null;

    final ButtonStyle compactIconStyle = IconButton.styleFrom(
      minimumSize: const Size(36, 36),
      fixedSize: const Size(36, 36),
      padding: EdgeInsets.zero,
      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
    );

    return Material(
      elevation: 0,
      color: cs.surface,
      child: SafeArea(
        bottom: false,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(
                minHeight: AppUiTokens.shellToolbarHeight,
              ),
              child: Padding(
                padding: EdgeInsets.fromLTRB(
                  (widget.showCompactMenuButton || widget.showMenuButton)
                      ? 8
                      : 12,
                  6,
                  8,
                  showSearchRow ? 4 : 6,
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    if (widget.showCompactMenuButton) ...[
                      IconButton(
                        key: const ValueKey<String>('compact-menu-btn'),
                        style: compactIconStyle,
                        tooltip: s['menu_tooltip'] ?? 'Menu',
                        icon: const Icon(Icons.menu_rounded, size: 22),
                        onPressed: widget.onCompactMenuPressed,
                      ),
                      const SizedBox(width: 4),
                    ] else if (widget.showMenuButton) ...[
                      IconButton(
                        style: compactIconStyle,
                        tooltip: s['menu_tooltip'] ?? 'Menu',
                        icon: const Icon(Icons.menu_rounded, size: 22),
                        onPressed: widget.onMenuPressed,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Expanded(
                      child: Align(
                        alignment: Alignment.centerLeft,
                        child: _buildPrimaryPill(context, ui, vp, s, inTrash),
                      ),
                    ),
                    const SizedBox(width: 4),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (showSharedScanBtn)
                          IconButton(
                            key: const ValueKey<String>(
                                'header-shared-scan-btn'),
                            style: compactIconStyle,
                            tooltip: s['shared_vault_scan'] ?? 'Scan',
                            onPressed: sv.scanning ? null : () => sv.discover(),
                            icon: sv.scanning
                                ? SizedBox(
                                    width: 18,
                                    height: 18,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: cs.primary,
                                    ),
                                  )
                                : const Icon(Icons.refresh_rounded, size: 20),
                          ),
                        if (showClearTransfersBtn)
                          IconButton(
                            key: const ValueKey<String>(
                                'transfers_clear_finished_btn'),
                            style: compactIconStyle,
                            tooltip: s['upload_clear_finished'],
                            icon: const Icon(
                              Icons.cleaning_services_outlined,
                              size: 20,
                            ),
                            onPressed: () => clearFinishedTransfersWithFeedback(
                              context,
                              queue,
                              settings,
                            ),
                          ),
                        if (showPrefetchCoversBtn)
                          IconButton(
                            key: const ValueKey<String>(
                                'header-prefetch-covers-btn'),
                            style: compactIconStyle,
                            tooltip: s['cover_prefetch_tooltip'] ??
                                s['cover_prefetch_button'],
                            onPressed: widget.prefetchCoversRunning
                                ? null
                                : widget.onPrefetchCoversPressed,
                            icon: widget.prefetchCoversRunning
                                ? SizedBox(
                                    width: 16,
                                    height: 16,
                                    child: CircularProgressIndicator(
                                      strokeWidth: 2,
                                      color: cs.primary,
                                    ),
                                  )
                                : const Icon(
                                    Icons.photo_library_outlined,
                                    size: 20,
                                  ),
                          ),
                        if (showRescanBtn)
                          IconButton(
                            key: const ValueKey<String>('header-rescan-btn'),
                            style: compactIconStyle,
                            tooltip: s['rescan_vault'] ?? 'Rescan Vault',
                            icon: const Icon(Icons.sync_rounded, size: 20),
                            onPressed: widget.onRescanPressed,
                          ),
                        if (showViewToggle)
                          IconButton(
                            key: const ValueKey<String>(
                                'header-view-toggle-btn'),
                            style: compactIconStyle,
                            tooltip: ui.viewMode == VaultViewMode.list
                                ? s['view_grid_tooltip']
                                : s['view_list_tooltip'],
                            icon: Icon(
                              ui.viewMode == VaultViewMode.list
                                  ? Icons.grid_view_rounded
                                  : Icons.view_list_rounded,
                              size: 20,
                            ),
                            onPressed: ui.toggleViewMode,
                          ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            if (showSearchRow)
              Padding(
                padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
                child: LayoutBuilder(
                  builder: (context, bx) {
                    final maxScopeWidth =
                        (bx.maxWidth * 0.44).clamp(96.0, 168.0);
                    final showFoldersOnlyToggle = vp != null &&
                        ui.section == DriveSection.vault &&
                        !inTrash;
                    final searchHint =
                        (showFoldersOnlyToggle && ui.searchFoldersOnly)
                            ? (s['search_folder_hint'] ?? s['search_hint']!)
                            : s['search_hint']!;
                    return Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        AppSearchCapsule(
                          controller: _controller,
                          focusNode: _focusNode,
                          hintText: searchHint,
                          clearTooltip:
                              s['search_clear_tooltip'] ?? s['deselect_tooltip'],
                          onChanged: ui.setSearchQuery,
                          onSubmitted: (q) => _saveSearchTerm(q),
                          onCleared: ui.clearSearch,
                          trailing: showFoldersOnlyToggle
                              ? _FolderSearchTogglePill(
                                  foldersOnly: ui.searchFoldersOnly,
                                  maxWidth: maxScopeWidth,
                                  labels: s,
                                  onTap: ui.toggleSearchFoldersOnly,
                                )
                              : null,
                        ),
                        if (_focusNode.hasFocus &&
                            ui.searchQuery.trim().isEmpty &&
                            _searchHistory.isNotEmpty)
                          Padding(
                            padding: const EdgeInsets.only(top: 6),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Text(
                                  s['search_recent_title'] ?? 'Recent searches',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.labelSmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                                const SizedBox(height: 4),
                                Wrap(
                                  spacing: 6,
                                  runSpacing: 6,
                                  children: [
                                    for (final term in _searchHistory.take(6))
                                      InputChip(
                                        label: Text(
                                          term,
                                          maxLines: 1,
                                          overflow: TextOverflow.ellipsis,
                                          style: const TextStyle(fontSize: 12),
                                        ),
                                        avatar: const Icon(Icons.history_rounded, size: 14),
                                        visualDensity: VisualDensity.compact,
                                        materialTapTargetSize: MaterialTapTargetSize.shrinkWrap,
                                        onPressed: () {
                                          _controller.value = TextEditingValue(
                                            text: term,
                                            selection: TextSelection.collapsed(offset: term.length),
                                          );
                                          ui.setSearchQuery(term);
                                          _saveSearchTerm(term);
                                        },
                                        onDeleted: () => _removeSearchTerm(term),
                                      ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                      ],
                    );
                  },
                ),
              ),
          ],
        ),
      ),
    );
  }
}

final class _HeaderSectionPill extends StatelessWidget {
  const _HeaderSectionPill({
    required this.icon,
    required this.label,
  });

  final IconData icon;
  final String label;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final double maxLabelWidth =
        screenWidth >= 600 ? 220.0 : (screenWidth < 360 ? 124.0 : 168.0);

    return DecoratedBox(
      decoration: BoxDecoration(
        color: cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(20),
      ),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 36),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 11, vertical: 6),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 16, color: cs.primary),
              const SizedBox(width: 6),
              Flexible(
                child: ConstrainedBox(
                  constraints: BoxConstraints(maxWidth: maxLabelWidth),
                  child: Text(
                    label,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleSmall?.copyWith(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w700,
                      color: cs.onSurface,
                      height: 1.2,
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

final class _FolderSearchTogglePill extends StatelessWidget {
  const _FolderSearchTogglePill({
    required this.foldersOnly,
    required this.maxWidth,
    required this.labels,
    required this.onTap,
  });

  final bool foldersOnly;
  final double maxWidth;
  final Map<String, String> labels;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final String label =
        labels['search_folders_only'] ?? 'Folder names only';

    return Semantics(
      button: true,
      selected: foldersOnly,
      label: label,
      child: Tooltip(
        message: label,
        excludeFromSemantics: true,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxWidth: maxWidth,
            minHeight: 36,
          ),
          child: Material(
            color: foldersOnly
                ? AppUiTokens.softPrimaryFill(cs, brightness)
                : cs.surfaceContainerHighest,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(18),
              side: foldersOnly
                  ? BorderSide(
                      color: AppUiTokens.softPrimaryBorder(cs, brightness),
                      width: 1,
                    )
                  : BorderSide.none,
            ),
            clipBehavior: Clip.antiAlias,
            child: InkWell(
              key: const ValueKey<String>('vault_search_folders_only_pill'),
              onTap: onTap,
              child: ExcludeSemantics(
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: 7,
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        foldersOnly
                            ? Icons.folder_rounded
                            : Icons.folder_outlined,
                        size: 14,
                        color: foldersOnly ? cs.primary : cs.onSurfaceVariant,
                      ),
                      const SizedBox(width: 5),
                      Flexible(
                        child: Text(
                          label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.labelMedium?.copyWith(
                            fontWeight: FontWeight.w600,
                            fontSize: 11.5,
                            color: foldersOnly ? cs.primary : cs.onSurface,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
