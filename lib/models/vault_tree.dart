import 'package:collection/collection.dart' show compareNatural;
import 'package:unorm_dart/unorm_dart.dart' as unicode;

import 'vault_entry.dart';
import '../utils/search_text.dart';
import '../utils/trash.dart';
import '../utils/version_archive.dart';

enum VaultSortField { name, mtime, size }

enum SortDirection { ascending, descending }

enum BrowseScope { folders, stories, files }

class FolderListing {
  final List<String> folders; // tên thư mục con, đã sort
  final List<VaultEntry> files; // file trực tiếp, sort theo tên
  const FolderListing(this.folders, this.files);
}

class FolderStats {
  final int size;
  final DateTime mtime;
  final int fileCount;
  final int folderCount;
  final int totalFiles;
  final int totalFolders;
  const FolderStats({
    required this.size, required this.mtime,
    this.fileCount = 0, this.folderCount = 0,
    this.totalFiles = 0, this.totalFolders = 0,
  });
}

class StoryFolder extends FolderStats {
  final String path;
  final String name;
  final String subtext;
  const StoryFolder({
    required this.path, required this.name, required this.subtext,
    required super.size, required super.mtime,
    super.fileCount, super.folderCount, super.totalFiles, super.totalFolders,
  });
}

class StoryListing extends FolderListing {
  final List<StoryFolder> stories;
  /// Count shared descendants only once across all stories.
  final int totalFiles;
  StoryListing(this.stories, this.totalFiles)
      : super([for (final story in stories) story.name], const []);
}

const _genericCategoryNames = {
  'truyen', 'truyen tranh', 'truyen chu', 'manga', 'manhwa', 'manhua',
  'comic', 'comics', 'book', 'books', 'ebook', 'ebooks', 'novel', 'novels',
  'light novel', 'ln', 'doujinshi', 'library', 'vault', 'kho', 'thu muc',
  'folder', 'folders', 'download', 'downloads',
};

const _editionTokens = {
  'cbz', 'cbr', 'cb7', 'mobi', 'epub', 'pdf', 'azw', 'azw3', 'kfx',
  'raw', 'raws', 'zip', 'rar', 'tar', '7z', 'jpg', 'jpeg', 'png', 'webp',
  'image', 'images', 'cover', 'covers', 'kindle', 'kobo', 'kcc', 'upscale',
  'scan', 'scans', 'hd', 'hq', 'full', 'complete', 'color', 'colored',
  'colour', 'mau', 'english', 'eng', 'vietsub', 'viet', 'vietnamese',
  'jp', 'jpn', 'japanese', 'file', 'files', 'dinh', 'dang', 'format',
  'ban', 'dep', 'dich', 'goc', 'dong', 'gop', 'remastered', 'v2', 'v3', 'ver',
  'artbook', 'fanbook', 'databook', 'guidebook', 'tron', 'bo', 'fullset',
  'prc', 'lit', 'djvu', 'txt', 'doc', 'docx',
};
final _yearFolder = RegExp(r'^\d{4}$');
final _volumeNumber = RegExp(r'^(?:\d{1,3}(?:\.\d+)?\s*[-–~]\s*\d{1,3}(?:\.\d+)?|0\d{1,3})$');
final _chapter = RegExp(
  r'^(?:sub|subfolder|pt|ch|chap|chapter|chuong|hoi|vol|volume|tap|quyen|cuon|extra|bonus|omake|oneshot|one\s+shot|side\s+story|gaiden|phu\s+luc|ngoai\s+truyen|tap\s+dac\s+biet|dac\s+biet|artbook|fanbook|databook|guidebook)\b'
  r'|^(?:part|phan|season|ss|special|sp|ova|arc)(?:$|\s*\d+|\s*[-–:])'
  r'|^[spctv]\s*\d+\b|\b(?:chap|chapter|chuong|vol|volume|tap|quyen|cuon|hoi)\s*\d+'
  r'|^\d{1,3}\s*[-–:]\s*[^\d]|^0\d{1,3}\s*[-–:]\s*\S',
);
final _tag = RegExp(r'[(\[][^)\]]*[)\]]');
final _separator = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final _titleSuffix = RegExp(
  r'^\d+(?: \d+)?$|(?:^| )(?:cbz|cbr|cb7|mobi|epub|pdf|azw3?|kfx|raws?|zip|rar|tar|7z|kindle|kobo|kcc|upscale|scans?|hd|hq|full|complete|colou?r(?:ed)?|mau|vol|volume|tap|quyen|cuon|chap|chapter|chuong|hoi|phan|part|season|ss|book|extra|bonus|omake|ban|dep|dich|goc|tron|cover|artbook|v\d+)\b',
);

String _titleKey(String plain) =>
    plain.replaceAll(_tag, ' ').replaceAll(_separator, ' ').trim();

List<String> _stripEdgeEditionTokens(List<String> tokens) {
  var start = 0;
  var end = tokens.length;
  while (start < end && _editionTokens.contains(tokens[start])) {
    start++;
  }
  while (end > start && _editionTokens.contains(tokens[end - 1])) {
    end--;
  }
  return tokens.sublist(start, end);
}

String _coreTitle(String plain) {
  final tokens = _titleKey(plain)
      .split(' ')
      .where((w) => w.isNotEmpty)
      .toList();
  return _stripEdgeEditionTokens(tokens).join(' ');
}

bool _hasFormatOrEditionMarker(String plain) {
  for (final match in _tag.allMatches(plain)) {
    final inner = match.group(0)!.substring(1, match.group(0)!.length - 1);
    final tokens = inner
        .split(_separator)
        .where((w) => w.isNotEmpty)
        .toList();
    if (tokens.isNotEmpty && tokens.every(_editionTokens.contains)) {
      return true;
    }
  }
  final untagged = _titleKey(plain)
      .split(' ')
      .where((w) => w.isNotEmpty)
      .toList();
  if (untagged.isEmpty) return false;
  return _editionTokens.contains(untagged.first) ||
      _editionTokens.contains(untagged.last);
}

bool isSubfolderOrFormat(String folderName, [String potentialStoryName = '']) {
  final plain = normalizeForSearch(folderName).trim();
  if (plain.isEmpty) return false;
  if (_volumeNumber.hasMatch(plain) || _chapter.hasMatch(plain)) return true;

  // Tagged titles must match the parent unless the entire name describes a format.
  final tokens = plain.split(_separator).where((word) => word.isNotEmpty);
  if (tokens.isNotEmpty && tokens.every(_editionTokens.contains)) return true;

  final parentPlain = normalizeForSearch(potentialStoryName).trim();
  if (parentPlain.isEmpty) return false;
  final parent = _titleKey(parentPlain);
  final child = _titleKey(plain);
  final parentCore = _coreTitle(parentPlain);
  final childCore = _coreTitle(plain);

  final parentIsCategory = _genericCategoryNames.contains(parentCore) ||
      _genericCategoryNames.contains(parent);
  if (parentIsCategory || parentCore.isEmpty || childCore.isEmpty) return false;

  final hasMarker = _hasFormatOrEditionMarker(plain);
  if (childCore == parentCore && (parentCore.length >= 2 || hasMarker)) {
    return true;
  }
  if (parent.length >= 2 &&
      child.startsWith('$parent ') &&
      _titleSuffix.hasMatch(child.substring(parent.length + 1))) {
    return true;
  }
  if (hasMarker && childCore.length >= 2 && parentCore.length >= 2) {
    if (parentCore.startsWith('$childCore ') ||
        parentCore.endsWith(' $childCore') ||
        childCore.endsWith(' $parentCore')) {
      return true;
    }
  }
  return false;
}

final _epoch = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);

StoryFolder? extractStoryFolder(String filePath) {
  if (filePath.endsWith('/')) return null;
  final parts = canonicalVaultPath(filePath).split('/').where((p) => p.isNotEmpty).toList();
  if (parts.length <= 1) return null;
  var index = parts.length - 2;
  while (index > 0 && isSubfolderOrFormat(parts[index], parts[index - 1])) {
    index--;
  }
  final prefix = parts.take(index + 1).join('/');
  return StoryFolder(
    path: '/$prefix/', name: parts[index], subtext: parts.take(index).join(' / '),
    size: 0, mtime: _epoch,
  );
}

// Fast path for the usual precomposed names. Keep the stored paths untouched.
// Avoid the expensive Unicode property matcher for Latin, Vietnamese,
// precomposed Hangul and common CJK paths. NFC handles all other scripts.
final _needsComposition = RegExp(
  r'[^\x00-\u02ff\u1e00-\u1eff\u2000-\u206f\u3400-\u9fff\uac00-\ud7a3]',
);

String canonicalVaultPath(String path) =>
    _needsComposition.hasMatch(path) ? unicode.nfc(path) : path;

/// SQLite keys entries by message ID. Count each path once per vault.
Iterable<VaultEntry> uniqueFolderEntries(List<VaultEntry> all, String folder) {
  folder = canonicalVaultPath(folder);
  final byPath = <String, VaultEntry>{};
  for (final entry in all) {
    final path = canonicalVaultPath(entry.path);
    if (!path.startsWith(folder) || isArchivedVersionPath(path)) continue;
    if (folder == '/' && isTrashOrInTrash(path)) continue;
    final prior = byPath[path];
    if (prior == null || entry.messageId > prior.messageId) {
      byPath[path] = path == entry.path ? entry : entry.copyWith(path: path);
    }
  }
  return byPath.values;
}

Iterable<String> folderPrefixes(String path) sync* {
  for (var i = path.indexOf('/', 1); i >= 0; i = path.indexOf('/', i + 1)) {
    yield path.substring(0, i + 1);
  }
}

class _FolderTotals {
  final String path;
  _FolderTotals(this.path);

  int size = 0;
  int directFiles = 0;
  int totalFiles = 0;
  int directFolders = 0;
  final folders = <String>{};
  DateTime? latest;
  DateTime? marker;

  void add(VaultEntry entry) {
    if (entry.path == path) {
      marker = entry.mtime;
      return;
    }
    var slash = entry.path.indexOf('/', path.length);
    if (!entry.isDir) {
      size += entry.size;
      totalFiles++;
      if (slash == -1) directFiles++;
      if (latest == null || entry.mtime.isAfter(latest!)) latest = entry.mtime;
    }
    while (slash >= 0) {
      final sub = entry.path.substring(path.length, slash);
      if (folders.add(sub) && !sub.contains('/')) directFolders++;
      slash = entry.path.indexOf('/', slash + 1);
    }
  }

  FolderStats get stats => FolderStats(
    size: size, mtime: latest ?? marker ?? _epoch,
    fileCount: directFiles, folderCount: directFolders,
    totalFiles: totalFiles, totalFolders: folders.length,
  );
}

void _collapseSiblingFormatStories(
  Map<String, ({StoryFolder story, _FolderTotals totals})> rows,
) {
  final byParent = <String, List<StoryFolder>>{};
  final descendantCounts = <String, int>{};
  for (final row in rows.values) {
    final path = row.story.path;
    final trimmed = path.substring(0, path.length - 1);
    final slash = trimmed.lastIndexOf('/');
    if (slash <= 0) continue; // direct child of root '/'
    final parentPath = trimmed.substring(0, slash + 1);
    byParent.putIfAbsent(parentPath, () => []).add(row.story);
    for (final ancestor in folderPrefixes(path)) {
      if (ancestor == path) continue;
      descendantCounts[ancestor] = (descendantCounts[ancestor] ?? 0) + 1;
    }
  }

  for (final entry in byParent.entries) {
    final parentPath = entry.key;
    final children = entry.value;
    if (children.length < 2) continue;

    final parentParts =
        parentPath.split('/').where((p) => p.isNotEmpty).toList();
    if (parentParts.isEmpty) continue;
    final parentName = parentParts.last;
    final parentPlain = normalizeForSearch(parentName).trim();
    final parentCore = _coreTitle(parentPlain);
    if (_genericCategoryNames.contains(parentPlain) ||
        _genericCategoryNames.contains(parentCore) ||
        _yearFolder.hasMatch(parentPlain)) {
      continue;
    }

    String? sharedCore;
    var canCollapse = true;
    for (final child in children) {
      final childPlain = normalizeForSearch(child.name).trim();
      final core = _coreTitle(childPlain);
      if (core.isEmpty || !_hasFormatOrEditionMarker(childPlain)) {
        canCollapse = false;
        break;
      }
      if (sharedCore == null) {
        sharedCore = core;
      } else if (sharedCore != core) {
        canCollapse = false;
        break;
      }
    }
    if (!canCollapse) continue;

    // O(1) check: ensure no unrelated deeper descendant row exists under parentPath.
    if ((descendantCounts[parentPath] ?? 0) != children.length) continue;

    for (final child in children) {
      rows.remove(child.path);
    }
    final subtext = parentParts.take(parentParts.length - 1).join(' / ');
    rows.putIfAbsent(
      parentPath,
      () => (
        story: StoryFolder(
          path: parentPath,
          name: parentName,
          subtext: subtext,
          size: 0,
          mtime: _epoch,
        ),
        totals: _FolderTotals(parentPath),
      ),
    );
  }
}

StoryListing listStories(List<VaultEntry> all) {
  final entries = uniqueFolderEntries(all, '/');
  final rows = <String, ({StoryFolder story, _FolderTotals totals})>{};
  final parents = <String>{};
  for (final file in entries) {
    if (file.isDir || !parents.add(file.parent)) continue;
    final story = extractStoryFolder(file.path);
    if (story == null) continue;
    rows.putIfAbsent(story.path, () => (story: story, totals: _FolderTotals(story.path)));
  }

  _collapseSiblingFormatStories(rows);

  // A file contributes once to each matching ancestor, but only once overall.
  var matchedFiles = 0;
  for (final entry in entries) {
    var matched = false;
    for (final path in folderPrefixes(entry.path)) {
      final row = rows[path];
      if (row == null) continue;
      row.totals.add(entry);
      matched = true;
    }
    if (matched && !entry.isDir) matchedFiles++;
  }
  final stories = rows.values.map((row) {
    final stats = row.totals.stats;
    return StoryFolder(
      path: row.story.path, name: row.story.name, subtext: row.story.subtext,
      size: stats.size, mtime: stats.mtime, fileCount: stats.fileCount,
      folderCount: stats.folderCount, totalFiles: stats.totalFiles,
      totalFolders: stats.totalFolders,
    );
  }).toList();
  return StoryListing(sortStoryFolders(stories, field: VaultSortField.name,
      direction: SortDirection.ascending), matchedFiles);
}

List<StoryFolder> listStoryFolders(List<VaultEntry> all) => listStories(all).stories;

List<StoryFolder> sortStoryFolders(
  List<StoryFolder> stories, {
  required VaultSortField field,
  required SortDirection direction,
}) {
  final sorted = [...stories];
  sorted.sort((a, b) {
    var cmp = switch (field) {
      VaultSortField.name => 0,
      VaultSortField.size => a.size.compareTo(b.size),
      VaultSortField.mtime => a.mtime.compareTo(b.mtime),
    };
    if (cmp == 0) cmp = compareNatural(a.name.toLowerCase(), b.name.toLowerCase());
    if (cmp == 0) cmp = a.path.compareTo(b.path);
    return direction == SortDirection.ascending ? cmp : -cmp;
  });
  return sorted;
}

FolderListing listFlatFiles(List<VaultEntry> all) {
  final files = all
      .where((e) => !e.isDir && !isInTrash(e.path) && !isArchivedVersionPath(e.path))
      .toList();
  return FolderListing(const [], files);
}

/// [folder] luôn kết thúc '/'. Trả về nội dung trực tiếp của thư mục đó.
FolderListing listFolder(List<VaultEntry> all, String folder) {
  assert(folder.endsWith('/'));
  folder = canonicalVaultPath(folder);
  final folders = <String>{};
  final files = <VaultEntry>[];
  for (final e in all) {
    final path = canonicalVaultPath(e.path);
    if (isArchivedVersionPath(path)) continue;
    if (!path.startsWith(folder) || path == folder) continue;
    final rest = path.substring(folder.length);
    final slash = rest.indexOf('/');
    if (slash == -1) {
      files.add(e); // file trực tiếp
    } else {
      final name = rest.substring(0, slash);
      if (folder == '/' &&
          (name == kTrashFolderName || name == kVersionArchiveRootName)) {
        continue;
      }
      folders.add(name); // con gián tiếp -> chỉ lấy tên thư mục con cấp 1
    }
  }
  final sortedFolders = folders.toList()..sort();
  files.sort((a, b) => a.name.compareTo(b.name));
  return FolderListing(sortedFolders, files);
}

FolderStats _folderStats(List<VaultEntry> all, String path) {
  final row = _FolderTotals(canonicalVaultPath(path));
  for (final entry in uniqueFolderEntries(all, path)) {
    row.add(entry);
  }
  return row.stats;
}

DateTime folderMtime(List<VaultEntry> all, String folderPath) =>
    _folderStats(all, folderPath).mtime;

int folderSize(List<VaultEntry> all, String folderPath) =>
    _folderStats(all, folderPath).size;

Map<String, FolderStats> computeSubfolderStats(List<VaultEntry> all, String currentFolder) {
  currentFolder = canonicalVaultPath(currentFolder);
  final rows = <String, _FolderTotals>{};
  for (final entry in uniqueFolderEntries(all, currentFolder)) {
    final slash = entry.path.indexOf('/', currentFolder.length);
    if (slash < 0) continue;
    final name = entry.path.substring(currentFolder.length, slash);
    rows.putIfAbsent(name, () => _FolderTotals('$currentFolder$name/')).add(entry);
  }
  return rows.map((name, row) => MapEntry(name, row.stats));
}

int _compareByDirection<T extends Comparable<T>>(T a, T b, SortDirection direction) {
  final c = a.compareTo(b);
  return direction == SortDirection.ascending ? c : -c;
}

FolderListing sortFolderListing(
  FolderListing listing,
  List<VaultEntry> all,
  String currentFolder, {
  Map<String, FolderStats>? folderStats,
  required VaultSortField field,
  required SortDirection direction,
}) {
  final folders = [...listing.folders];
  final files = [...listing.files];

  switch (field) {
    case VaultSortField.name:
      folders.sort((a, b) => _compareByDirection(a, b, direction));
      files.sort((a, b) => _compareByDirection(a.name, b.name, direction));
    case VaultSortField.mtime:
      final epoch0 = DateTime.fromMillisecondsSinceEpoch(0, isUtc: true);
      final stats = folderStats ?? computeSubfolderStats(all, currentFolder);
      folders.sort((a, b) => _compareByDirection(
            stats[a]?.mtime ?? epoch0,
            stats[b]?.mtime ?? epoch0,
            direction,
          ));
      files.sort((a, b) => _compareByDirection(a.mtime, b.mtime, direction));
    case VaultSortField.size:
      final stats = folderStats ?? computeSubfolderStats(all, currentFolder);
      folders.sort((a, b) => _compareByDirection(
            stats[a]?.size ?? 0,
            stats[b]?.size ?? 0,
            direction,
          ));
      files.sort((a, b) => _compareByDirection(a.size, b.size, direction));
  }

  return FolderListing(folders, files);
}

List<VaultEntry> sortVaultEntries(
  List<VaultEntry> entries, {
  required VaultSortField field,
  required SortDirection direction,
}) {
  final files = [...entries];
  switch (field) {
    case VaultSortField.name:
      files.sort((a, b) => _compareByDirection(a.name, b.name, direction));
    case VaultSortField.mtime:
      files.sort((a, b) => _compareByDirection(a.mtime, b.mtime, direction));
    case VaultSortField.size:
      files.sort((a, b) => _compareByDirection(a.size, b.size, direction));
  }
  return files;
}

/// Một dòng trong cây thư mục (browser expand/collapse).
sealed class VaultTreeRow {
  const VaultTreeRow(this.depth);
  final int depth;
}

class VaultTreeFolderRow extends VaultTreeRow {
  final String path;
  final String name;
  final bool hasChildren;
  final bool expanded;
  const VaultTreeFolderRow({
    required int depth,
    required this.path,
    required this.name,
    required this.hasChildren,
    required this.expanded,
  }) : super(depth);
}

class VaultTreeFileRow extends VaultTreeRow {
  final VaultEntry entry;
  const VaultTreeFileRow({required int depth, required this.entry}) : super(depth);
}

bool folderHasContents(List<VaultEntry> all, String folderPath) {
  final listing = listFolder(all, folderPath);
  return listing.folders.isNotEmpty || listing.files.any((e) => !e.isDir);
}

/// Duyệt cây theo trạng thái [expanded] (path folder đang mở).
List<VaultTreeRow> buildVisibleTreeRows(List<VaultEntry> all, Set<String> expanded) {
  final rows = <VaultTreeRow>[];

  void walk(String folderPath, int depth) {
    final listing = listFolder(all, folderPath);
    for (final name in listing.folders) {
      final path = '$folderPath$name/';
      final hasChildren = folderHasContents(all, path);
      final isExpanded = expanded.contains(path);
      rows.add(VaultTreeFolderRow(
        depth: depth,
        path: path,
        name: name,
        hasChildren: hasChildren,
        expanded: isExpanded,
      ));
      if (isExpanded) walk(path, depth + 1);
    }
    for (final file in listing.files) {
      if (!file.isDir) rows.add(VaultTreeFileRow(depth: depth, entry: file));
    }
  }

  walk('/', 0);
  return rows;
}
