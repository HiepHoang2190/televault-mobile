import '../models/vault_entry.dart';
import '../models/vault_tree.dart';
import 'search_text.dart';
import 'trash.dart';
import 'version_archive.dart';

const Set<String> kCoverImageExtensions = {
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'bmp',
  'avif',
};

const List<String> kVolumeFormatOrder = [
  'cbz',
  'mobi',
  'pdf',
  'epub',
  'cbr',
  'azw3',
  'azw',
  'zip',
  'rar',
  'cb7',
  '7z',
];

const Set<String> _kVolumeFormatSet = {
  'cbz',
  'mobi',
  'pdf',
  'epub',
  'cbr',
  'azw3',
  'azw',
  'zip',
  'rar',
  'cb7',
  '7z',
};

const List<String> _kExactCoverStems = [
  'cover',
  'poster',
  'folder',
  'thumb',
  'thumbnail',
  'front',
  'bia',
  'bìa',
];

final RegExp _kCoverHintRe = RegExp(
  r'\b(cover|poster|folder|thumb|thumbnail|front|bia|bìa)\b|(?:cover|poster|folder|thumb)',
  caseSensitive: false,
);

const int kMaxCoverSourceBytes = 20 * 1024 * 1024;

final RegExp _kBareFormatDirRe = RegExp(
  r'^(?:cbz|cbr|cb7|mobi|epub|pdf|azw3?|kfx|raws?|zip|rar|7z|jpg|png|webp|images?|covers?)$',
  caseSensitive: false,
);

final RegExp _kPureNumericDirRe = RegExp(
  r'^\d+(?:\.\d+)?(?:\s*[-–~]\s*\d+(?:\.\d+)?)?$',
);

final RegExp _kWrapperKeywordRe = RegExp(
  r'^(?:sub|subfolder|part|phan|pt|ch|chap|chapter|chuong|hoi|vol|volume|tap|quyen|cuon|book|season|ss|box|arc|act|extra|bonus|omake|oneshot|one\s+shot|side\s+story|gaiden|ngoai\s+truyen|phu\s+luc|tron\s+bo|tong\s+hop|full|complete|ban\s+(?:dep|dich|mau|goc|scan|pdf|cbz|mobi|epub|raw|hd|upscale|dong\s+gop))\b',
);

final RegExp _kShortPrefixRe = RegExp(r'^[spctv]\s*\d+(?:\b|$)');
final RegExp _kBracketSuffixRe = RegExp(r'\s*[([]\s*[^)\]]*\s*[)\]]\s*');
final RegExp _kNonAlnumRe = RegExp(r'[^\p{L}\p{N}]+', unicode: true);
final RegExp _kFormatTagInBracketsRe = RegExp(
  r'[([]\s*[^)\]]*(?:cbz|cbr|cb7|mobi|epub|pdf|azw3?|raw|zip|rar|7z|full|hd|mau|scan)[^)\]]*[)\]]',
  caseSensitive: false,
);
final RegExp _kFormatWordRe = RegExp(
  r'\b(?:cbz|cbr|cb7|mobi|epub|pdf|azw3?|raw|zip|rar|7z|vol|tap|chap|phan|season)\b',
  caseSensitive: false,
);
final RegExp _kDigitChunkRe = RegExp(r'\d+|\D+');

class FolderCoverMeta {
  final int? coverMessageId;
  final String? coverLocalPath;
  final List<String> formats;

  const FolderCoverMeta({
    this.coverMessageId,
    this.coverLocalPath,
    this.formats = const [],
  });

  bool get hasCover => coverMessageId != null;
  bool get hasFormats => formats.isNotEmpty;
}

class _CoverScore {
  final int rank;
  final int stemOrder;
  final String fileName;
  const _CoverScore(this.rank, this.stemOrder, this.fileName);
}

int _compareNatural(String a, String b) {
  final chunksA = _kDigitChunkRe.allMatches(a.toLowerCase()).map((m) => m.group(0)!).toList();
  final chunksB = _kDigitChunkRe.allMatches(b.toLowerCase()).map((m) => m.group(0)!).toList();
  final len = chunksA.length < chunksB.length ? chunksA.length : chunksB.length;
  for (var i = 0; i < len; i++) {
    final ca = chunksA[i];
    final cb = chunksB[i];
    final na = int.tryParse(ca);
    final nb = int.tryParse(cb);
    final cmp = (na != null && nb != null) ? na.compareTo(nb) : ca.compareTo(cb);
    if (cmp != 0) return cmp;
  }
  return chunksA.length.compareTo(chunksB.length);
}

String _normalizeComparable(String input) {
  return normalizeForSearch(input)
      .replaceAll(_kBracketSuffixRe, ' ')
      .replaceAll(_kNonAlnumRe, ' ')
      .trim();
}

({String stem, String ext}) _splitFileNameAndExt(String fileName) {
  final clean = fileName.trim();
  final dot = clean.lastIndexOf('.');
  if (dot <= 0 || dot == clean.length - 1) {
    return (stem: clean, ext: '');
  }
  return (
    stem: clean.substring(0, dot),
    ext: clean.substring(dot + 1).toLowerCase(),
  );
}

bool _isHiddenOrMetadataSegment(String segment) {
  if (segment.isEmpty) return true;
  final lower = segment.toLowerCase();
  return lower.startsWith('.') ||
      lower.startsWith('._') ||
      lower == '__macosx' ||
      lower == 'thumbs.db' ||
      lower == 'desktop.ini';
}

bool isCoverImageFile(String fileName) {
  final name = fileName.split('/').last;
  if (name.isEmpty || _isHiddenOrMetadataSegment(name)) return false;
  final ext = _splitFileNameAndExt(name).ext;
  return kCoverImageExtensions.contains(ext);
}

String? extractVolumeFormat(String fileName) {
  final name = fileName.split('/').last;
  if (name.isEmpty || _isHiddenOrMetadataSegment(name)) return null;
  final ext = _splitFileNameAndExt(name).ext;
  return _kVolumeFormatSet.contains(ext) ? ext : null;
}

List<String> sortVolumeFormats(Iterable<String> formats, {int maxCount = 3}) {
  final set = <String>{};
  for (final fmt in formats) {
    final lower = fmt.trim().toLowerCase();
    if (_kVolumeFormatSet.contains(lower)) set.add(lower);
  }
  final ordered = kVolumeFormatOrder.where(set.contains).toList();
  if (maxCount > 0 && ordered.length > maxCount) {
    return ordered.sublist(0, maxCount);
  }
  return ordered;
}

bool isCoverWrapperSubfolder(String subfolderName, [String parentFolderName = '']) {
  final raw = subfolderName.trim();
  if (raw.isEmpty || _isHiddenOrMetadataSegment(raw)) return false;
  if (_kPureNumericDirRe.hasMatch(raw)) return true;
  if (_kBareFormatDirRe.hasMatch(raw)) return true;

  final norm = _normalizeComparable(raw);
  if (norm.isEmpty) return false;
  if (_kWrapperKeywordRe.hasMatch(norm)) return true;
  if (_kShortPrefixRe.hasMatch(norm)) return true;

  if (parentFolderName.isNotEmpty) {
    final parentNorm = _normalizeComparable(parentFolderName);
    if (parentNorm.length >= 2) {
      if (norm == parentNorm) return true;
      final startsWithParent =
          raw.toLowerCase().startsWith(parentFolderName.trim().toLowerCase()) ||
              norm.startsWith('$parentNorm ');
      if (startsWithParent &&
          (_kFormatTagInBracketsRe.hasMatch(raw) || _kFormatWordRe.hasMatch(norm))) {
        return true;
      }
    }
  }
  return false;
}

bool isEligibleCoverEntry(VaultEntry entry) {
  if (entry.isDir) return false;
  if (isArchivedVersionPath(entry.path)) return false;
  if (entry.size <= 0 || entry.size > kMaxCoverSourceBytes) return false;
  if (entry.parts != null && entry.parts!.length > 1) return false;
  return true;
}

_CoverScore? _scoreCoverCandidate(String relativePath, String folderName) {
  if (relativePath.isEmpty || relativePath.endsWith('/')) return null;
  final segments = relativePath.split('/');
  if (segments.isEmpty || segments.length > 2) return null;
  for (final seg in segments) {
    if (_isHiddenOrMetadataSegment(seg)) return null;
  }
  final fileName = segments.last;
  if (!isCoverImageFile(fileName)) return null;
  if (segments.length == 2 && !isCoverWrapperSubfolder(segments.first, folderName)) {
    return null;
  }

  final stem = _splitFileNameAndExt(fileName).stem;
  final stemLower = stem.trim().toLowerCase();
  final exactIdx = _kExactCoverStems.indexOf(stemLower);
  final isDirect = segments.length == 1;
  final folderNorm = folderName.isNotEmpty ? _normalizeComparable(folderName) : '';
  final stemNorm = _normalizeComparable(stem);
  final matchesTitle = folderNorm.isNotEmpty && stemNorm.isNotEmpty && stemNorm == folderNorm;
  final hasHint = _kCoverHintRe.hasMatch(stem);

  if (isDirect) {
    if (exactIdx != -1) return _CoverScore(0, exactIdx, fileName);
    if (matchesTitle || hasHint) return _CoverScore(1, matchesTitle ? 0 : 1, fileName);
    return _CoverScore(2, 0, fileName);
  }
  if (exactIdx != -1) return _CoverScore(3, exactIdx, relativePath);
  if (matchesTitle || hasHint) return _CoverScore(4, matchesTitle ? 0 : 1, relativePath);
  return _CoverScore(5, 0, relativePath);
}

int _compareScores(_CoverScore a, _CoverScore b) {
  if (a.rank != b.rank) return a.rank.compareTo(b.rank);
  if (a.stemOrder != b.stemOrder) return a.stemOrder.compareTo(b.stemOrder);
  return _compareNatural(a.fileName, b.fileName);
}

FolderCoverMeta? pickFolderCoverAndFormats(
  List<VaultEntry> entries,
  String folderPath, {
  String? folderName,
}) {
  if (entries.isEmpty || folderPath.isEmpty) return null;
  final normFolder = folderPath.endsWith('/') ? folderPath : '$folderPath/';
  final effectiveName = folderName ??
      normFolder.split('/').where((s) => s.isNotEmpty).lastOrNull ??
      '';

  VaultEntry? bestEntry;
  _CoverScore? bestScore;
  final formats = <String>{};

  for (final entry in entries) {
    if (entry.isDir || isArchivedVersionPath(entry.path)) continue;
    if (!entry.path.startsWith(normFolder) || entry.path == normFolder) continue;
    final rel = entry.path.substring(normFolder.length);

    final fmt = extractVolumeFormat(entry.name);
    if (fmt != null) {
      final segs = rel.split('/');
      if (segs.length == 1 ||
          (segs.length == 2 && isCoverWrapperSubfolder(segs.first, effectiveName))) {
        formats.add(fmt);
      }
    }

    if (!isEligibleCoverEntry(entry)) continue;
    final score = _scoreCoverCandidate(rel, effectiveName);
    if (score == null) continue;
    if (bestScore == null || _compareScores(score, bestScore) < 0) {
      bestScore = score;
      bestEntry = entry;
    }
  }

  final sortedFormats = sortVolumeFormats(formats, maxCount: 3);
  if (bestEntry == null && sortedFormats.isEmpty) return null;
  return FolderCoverMeta(
    coverMessageId: bestEntry?.messageId,
    coverLocalPath: bestEntry?.localPath,
    formats: sortedFormats,
  );
}

Map<String, FolderCoverMeta> computeSubfolderCovers(
  List<VaultEntry> all,
  String currentFolder,
) {
  final bySubfolder = <String, List<VaultEntry>>{};
  for (final e in all) {
    if (e.isDir || isArchivedVersionPath(e.path)) continue;
    if (!e.path.startsWith(currentFolder) || e.path == currentFolder) continue;
    final rest = e.path.substring(currentFolder.length);
    final slash = rest.indexOf('/');
    if (slash == -1) continue;
    final subName = rest.substring(0, slash);
    if (currentFolder == '/' &&
        (subName == kTrashFolderName || subName == kVersionArchiveRootName)) {
      continue;
    }
    bySubfolder.putIfAbsent(subName, () => []).add(e);
  }

  final result = <String, FolderCoverMeta>{};
  for (final entry in bySubfolder.entries) {
    final meta = pickFolderCoverAndFormats(
      entry.value,
      '$currentFolder${entry.key}/',
      folderName: entry.key,
    );
    if (meta != null) result[entry.key] = meta;
  }
  return result;
}

  /// Collects unique folder cover targets across all non-trash, non-archived entries.
  ///
  /// Deterministic sorted order by `folderPath`, deduplicated by `messageId`.
class CoverPrefetchTarget {
  final String folderPath;
  final String folderName;
  final int messageId;
  final String? localPath;

  const CoverPrefetchTarget({
    required this.folderPath,
    required this.folderName,
    required this.messageId,
    this.localPath,
  });
}

List<CoverPrefetchTarget> collectVaultCoverTargets(List<VaultEntry> all) {
  final byFolder = <String, List<VaultEntry>>{};
  for (final e in all) {
    if (e.isDir || isInTrash(e.path) || isArchivedVersionPath(e.path)) continue;
    var parent = e.parent;
    while (parent.isNotEmpty && parent != '/') {
      byFolder.putIfAbsent(parent, () => []).add(e);
      final trimmed = parent.endsWith('/') ? parent.substring(0, parent.length - 1) : parent;
      final slash = trimmed.lastIndexOf('/');
      if (slash <= 0) break;
      parent = trimmed.substring(0, slash + 1);
    }
  }

  final sortedFolders = byFolder.keys.toList()..sort();
  final seenMessageIds = <int>{};
  final targets = <CoverPrefetchTarget>[];
  for (final folderPath in sortedFolders) {
    final folderName = folderPath.split('/').where((s) => s.isNotEmpty).lastOrNull ?? folderPath;
    final meta = pickFolderCoverAndFormats(
      byFolder[folderPath]!,
      folderPath,
      folderName: folderName,
    );
    final msgId = meta?.coverMessageId;
    if (msgId != null && seenMessageIds.add(msgId)) {
      targets.add(CoverPrefetchTarget(
        folderPath: folderPath,
        folderName: folderName,
        messageId: msgId,
        localPath: meta!.coverLocalPath,
      ));
    }
  }
  return targets;
}

Map<String, FolderCoverMeta> computeStoryCovers(
  List<VaultEntry> all,
  List<StoryFolder> stories,
) {
  final byStory = <String, List<VaultEntry>>{};
  final storyPaths = {for (final s in stories) s.path: s.name};
  for (final e in all) {
    if (e.isDir || isInTrash(e.path) || isArchivedVersionPath(e.path)) continue;
    final story = extractStoryFolder(e.path);
    if (story != null && storyPaths.containsKey(story.path)) {
      byStory.putIfAbsent(story.path, () => []).add(e);
    }
  }
  final result = <String, FolderCoverMeta>{};
  for (final s in stories) {
    final meta = pickFolderCoverAndFormats(
      byStory[s.path] ?? const [],
      s.path,
      folderName: s.name,
    );
    if (meta != null) result[s.path] = meta;
  }
  return result;
}
