import 'package:flutter/foundation.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../services/index_db.dart';
import '../utils/cover_picker.dart';
import '../utils/trash.dart';
import '../utils/version_archive.dart';

const _backgroundThreshold = 5000;
const _coverBackgroundThreshold = 1000;

typedef _FolderData = (FolderListing, Map<String, FolderStats>);

_FolderData _loadFolder((List<VaultEntry>, String) input) {
  final (all, folder) = input;
  final listing = listFolder(all, folder);
  return (
    listing,
    listing.folders.isEmpty
        ? const <String, FolderStats>{}
        : computeSubfolderStats(all, folder),
  );
}

Map<String, FolderCoverMeta> _loadCovers(
  (List<VaultEntry>, String, List<StoryFolder>?) input,
) {
  final (entries, folder, stories) = input;
  return stories == null
      ? computeSubfolderCovers(entries, folder)
      : computeStoryCovers(entries, stories);
}

class VaultProvider extends ChangeNotifier {
  IndexDb _db;
  IndexDb get db => _db;
  int? activeChatId;
  String activeVaultTitle = 'My Vault';
  String currentFolder = '/';
  List<VaultEntry> _all = [];
  FolderListing listing = const FolderListing([], []);
  int _listingGeneration = 0;
  bool loadingListing = false;
  Map<String, FolderStats> folderStats = const {};
  StoryListing? _storyListing;
  List<StoryFolder> get _stories =>
      listing is StoryListing ? (listing as StoryListing).stories : const [];
  ({VaultSortField field, SortDirection direction, FolderListing result})?
  _sort;
  Future<Map<String, FolderCoverMeta>>? _covers;

  // Only grid mode requests cover metadata. Rebuilds share the in-flight job.
  Future<Map<String, FolderCoverMeta>> get gridCovers {
    if (_covers != null) return _covers!;
    if (listing.folders.isEmpty) return _covers = SynchronousFuture(const {});
    final input = (
      _all,
      currentFolder,
      scope == BrowseScope.stories ? _stories : null,
    );
    return _covers = _all.length >= _coverBackgroundThreshold
        ? compute(_loadCovers, input)
        : SynchronousFuture(_loadCovers(input));
  }

  final expandedFolders = <String>{};
  bool syncing = false;
  int scannedCount = 0;
  String? syncError;

  VaultProvider(
    this._db, {
    this.activeChatId,
    this.activeVaultTitle = 'My Vault',
  });

  void setSyncing(bool value, {int scanned = 0, String? error}) {
    syncing = value;
    scannedCount = value ? scanned : 0;
    syncError = error;
    _safeNotify();
  }

  Future<void> switchVault(
    IndexDb newDb, {
    required int chatId,
    required String title,
  }) async {
    _refreshGeneration++;
    _db = newDb;
    activeChatId = chatId;
    _restorePending = true;
    activeVaultTitle = title;
    currentFolder = '/';
    scope = BrowseScope.folders;
    expandedFolders.clear();
    _all = [];
    _listingGeneration++;
    loadingListing = false;
    _sort = null;
    _covers = null;
    folderStats = const {};
    _storyListing = null;
    listing = const FolderListing([], []);
    syncing = false;
    scannedCount = 0;
    syncError = null;
    await refresh();
  }

  List<VaultEntry> get allEntries => _all;

  List<String> get breadcrumbs => [
    '/',
    ...currentFolder.split('/').where((s) => s.isNotEmpty),
  ];

  List<VaultTreeRow> get treeRows =>
      buildVisibleTreeRows(_all, expandedFolders);

  void toggleFolderExpanded(String folderPath) {
    if (expandedFolders.contains(folderPath)) {
      expandedFolders.remove(folderPath);
    } else {
      expandedFolders.add(folderPath);
    }
    notifyListeners();
  }

  void expandAll() {
    expandedFolders
      ..clear()
      ..addAll(_allFolderPaths(_all));
    notifyListeners();
  }

  static Set<String> _allFolderPaths(List<VaultEntry> all) {
    final paths = <String>{};
    for (final e in all) {
      if (e.isDir) paths.add(e.path);
      var path = e.parent;
      while (path != '/') {
        paths.add(path);
        final trimmed = path.substring(0, path.length - 1);
        path = trimmed.substring(0, trimmed.lastIndexOf('/') + 1);
      }
    }
    return paths;
  }

  void collapseAll() {
    expandedFolders.clear();
    notifyListeners();
  }

  BrowseScope scope = BrowseScope.folders;
  bool _disposed = false;
  int _refreshGeneration = 0;
  bool _restorePending = true;

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  Future<void> setScope(BrowseScope s) async {
    if (scope == s) return;
    scope = s;
    await _updateListing();
  }

  Future<void> _updateListing({bool refreshing = false}) async {
    final generation = ++_listingGeneration;
    final background =
        _all.length >= _backgroundThreshold &&
        scope != BrowseScope.files &&
        !(scope == BrowseScope.stories && _storyListing != null);
    // Keep the current rows visible during a sync of the same folder.
    if (background &&
        (!refreshing ||
            loadingListing ||
            listing.folders.isEmpty && listing.files.isEmpty)) {
      loadingListing = true;
      _sort = null;
      _covers = null;
      folderStats = const {};
      listing = const FolderListing([], []);
      _safeNotify();
    }
    switch (scope) {
      case BrowseScope.folders:
        final input = (_all, currentFolder);
        final data = background
            ? await compute(_loadFolder, input)
            : _loadFolder(input);
        if (_disposed || generation != _listingGeneration) return;
        listing = data.$1;
        folderStats = data.$2;
      case BrowseScope.stories:
        final result =
            _storyListing ??
            (background
                ? await compute<List<VaultEntry>, StoryListing>(
                    listStories,
                    _all,
                  )
                : listStories(_all));
        if (_disposed || generation != _listingGeneration) return;
        listing = result;
        _storyListing = result;
      case BrowseScope.files:
        listing = listFlatFiles(_all);
    }
    if (scope != BrowseScope.folders) folderStats = const {};
    loadingListing = false;
    _sort = null;
    _covers = null;
    _safeNotify();
  }

  Future<void> refresh() async {
    final gen = ++_refreshGeneration;
    final targetDb = _db;
    final loaded = await targetDb.getAll();
    if (_disposed || gen != _refreshGeneration) return;
    final chatId = activeChatId;
    if (_restorePending && chatId != null) {
      var saved = '/';
      try {
        saved = await targetDb.getLastVaultFolder(chatId) ?? '/';
      } on Exception {
        // A failed preference read must not hide the loaded vault entries.
      }
      if (_disposed || gen != _refreshGeneration) return;
      final savedPath = canonicalVaultPath(saved);
      // Explicit navigation during startup takes precedence.
      if (_restorePending &&
          saved != '/' &&
          _isVaultFolder(saved) &&
          loaded.any(
            (entry) => canonicalVaultPath(entry.path).startsWith(savedPath),
          )) {
        currentFolder = saved;
      }
      _restorePending = false;
    }
    _all = loaded;
    _storyListing = null;
    await _updateListing(refreshing: true);
  }

  List<StoryFolder> sortedStories(
    VaultSortField field,
    SortDirection direction,
  ) {
    if (listing is! StoryListing) return const [];
    return (sortedListing(field, direction) as StoryListing).stories;
  }

  FolderListing sortedListing(VaultSortField field, SortDirection direction) {
    final cached = _sort;
    if (cached != null &&
        cached.field == field &&
        cached.direction == direction) {
      return cached.result;
    }
    if (loadingListing) return listing;
    final ascendingName =
        field == VaultSortField.name && direction == SortDirection.ascending;
    final result = switch (scope) {
      BrowseScope.files => FolderListing(
        const [],
        sortVaultEntries(listing.files, field: field, direction: direction),
      ),
      BrowseScope.stories =>
        ascendingName
            ? listing
            : StoryListing(
                sortStoryFolders(_stories, field: field, direction: direction),
                (listing as StoryListing).totalFiles,
              ),
      BrowseScope.folders =>
        ascendingName
            ? listing
            : sortFolderListing(
                listing,
                _all,
                currentFolder,
                field: field,
                direction: direction,
                folderStats: folderStats,
              ),
    };
    _sort = (field: field, direction: direction, result: result);
    return result;
  }

  static bool _isVaultFolder(String path) =>
      path.startsWith('/') &&
      path.endsWith('/') &&
      !isTrashOrInTrash(path) &&
      !isArchivedVersionPath(path);

  Future<void> _folderChanged() async {
    _restorePending = false;
    final chatId = activeChatId;
    final folder = currentFolder;
    final db = _db;
    final pending = _updateListing();
    if (chatId == null || !_isVaultFolder(folder)) return pending;
    try {
      await db.setLastVaultFolder(chatId, folder);
    } on Exception {
      // Navigation still works if the local preference cannot be saved.
    }
    await pending;
  }

  Future<void> openFolder(String name) async {
    if (scope == BrowseScope.stories) {
      final story = _stories.where((s) => s.name == name).firstOrNull;
      currentFolder = story?.path ?? '/$name/';
      scope = BrowseScope.folders;
    } else {
      currentFolder = '$currentFolder$name/';
    }
    await _folderChanged();
  }

  Future<void> goUp() async {
    if (currentFolder == '/') return;
    final trimmed = currentFolder.substring(0, currentFolder.length - 1);
    currentFolder = trimmed.substring(0, trimmed.lastIndexOf('/') + 1);
    await _folderChanged();
  }

  Future<void> goTo(String folder) async {
    currentFolder = folder;
    scope = BrowseScope.folders;
    await _folderChanged();
  }
}
