import 'package:flutter/foundation.dart';

import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import '../services/index_db.dart';

class VaultProvider extends ChangeNotifier {
  IndexDb _db;
  IndexDb get db => _db;
  int? activeChatId;
  String activeVaultTitle = 'My Vault';
  String currentFolder = '/';
  List<VaultEntry> _all = [];
  FolderListing listing = const FolderListing([], []);
  List<StoryFolder> _stories = const [];
  // Only retain the current flat sort, shared by list and grid rebuilds.
  ({VaultSortField field, SortDirection direction, FolderListing result})? _flatSort;
  final expandedFolders = <String>{};
  bool syncing = false;
  int scannedCount = 0;
  String? syncError;

  VaultProvider(this._db, {this.activeChatId, this.activeVaultTitle = 'My Vault'});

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
    activeVaultTitle = title;
    currentFolder = '/';
    scope = BrowseScope.folders;
    expandedFolders.clear();
    _all = [];
    _flatSort = null;
    _stories = const [];
    listing = const FolderListing([], []);
    syncing = false;
    scannedCount = 0;
    syncError = null;
    await refresh();
  }

  List<VaultEntry> get allEntries => _all;

  List<String> get breadcrumbs =>
      ['/', ...currentFolder.split('/').where((s) => s.isNotEmpty)];

  List<VaultTreeRow> get treeRows => buildVisibleTreeRows(_all, expandedFolders);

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

  void _safeNotify() {
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }

  void setScope(BrowseScope s) {
    if (scope == s) return;
    scope = s;
    _updateListing();
    _safeNotify();
  }

  void _updateListing() {
    _flatSort = null;
    switch (scope) {
      case BrowseScope.folders:
        listing = listFolder(_all, currentFolder);
        _stories = const [];
      case BrowseScope.stories:
        _stories = listStoryFolders(_all);
        listing = listStories(_all);
      case BrowseScope.files:
        listing = listFlatFiles(_all);
        _stories = const [];
    }
  }

  Future<void> refresh() async {
    final gen = ++_refreshGeneration;
    final targetDb = _db;
    final loaded = await targetDb.getAll();
    if (_disposed || gen != _refreshGeneration) return;
    _all = loaded;
    _updateListing();
    _safeNotify();
  }

  List<StoryFolder> sortedStories(VaultSortField field, SortDirection direction) {
    return sortStoryFolders(_stories, field: field, direction: direction);
  }

  FolderListing sortedListing(VaultSortField field, SortDirection direction) {
    if (scope == BrowseScope.files) {
      final cached = _flatSort;
      if (cached != null && cached.field == field && cached.direction == direction) {
        return cached.result;
      }
      final sorted = FolderListing(
        const [],
        sortVaultEntries(listing.files, field: field, direction: direction),
      );
      _flatSort = (field: field, direction: direction, result: sorted);
      return sorted;
    }
    if (scope == BrowseScope.stories) {
      final sortedFolders = [...listing.folders]..sort((a, b) {
        final c = a.compareTo(b);
        return direction == SortDirection.ascending ? c : -c;
      });
      return FolderListing(sortedFolders, const []);
    }
    return sortFolderListing(listing, _all, currentFolder, field: field, direction: direction);
  }

  Future<void> openFolder(String name) async {
    if (scope == BrowseScope.stories) {
      final story = _stories.where((s) => s.name == name).firstOrNull;
      currentFolder = story?.path ?? '/$name/';
      scope = BrowseScope.folders;
    } else {
      currentFolder = '$currentFolder$name/';
    }
    _updateListing();
    _safeNotify();
  }

  Future<void> goUp() async {
    if (currentFolder == '/') return;
    final trimmed = currentFolder.substring(0, currentFolder.length - 1);
    currentFolder = trimmed.substring(0, trimmed.lastIndexOf('/') + 1);
    _updateListing();
    _safeNotify();
  }

  Future<void> goTo(String folder) async {
    currentFolder = folder;
    scope = BrowseScope.folders;
    _updateListing();
    _safeNotify();
  }
}
