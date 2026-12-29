import 'dart:collection';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:archive/archive.dart';
import 'package:flutter/foundation.dart';

const _supportedImageExtensions = <String>{
  'jpg',
  'jpeg',
  'png',
  'webp',
  'gif',
  'bmp',
  'avif',
};

final RegExp _chunkPattern = RegExp(r'\d+|\D+');

/// Metadata for a single image page inside a `.cbz` archive.
class CbzPageEntry {
  final int index;
  final String archiveName;

  const CbzPageEntry({
    required this.index,
    required this.archiveName,
  });

  @override
  String toString() => 'CbzPageEntry(index: $index, archiveName: $archiveName)';
}

/// Exception thrown when a `.cbz` archive is malformed or contains no images.
class CbzFormatException implements Exception {
  final String message;

  const CbzFormatException(this.message);

  @override
  String toString() => 'CbzFormatException: $message';
}

String _stripLeadingZeros(String digits) {
  var i = 0;
  while (i < digits.length && digits.codeUnitAt(i) == 0x30) {
    i++;
  }
  return digits.substring(i);
}

bool _isDigitChunk(String chunk) {
  final code = chunk.codeUnitAt(0);
  return code >= 0x30 && code <= 0x39;
}

/// Compares two strings using chunked digit/non-digit natural ordering.
int naturalCompare(String a, String b) {
  if (a == b) return 0;

  final chunksA = _chunkPattern.allMatches(a).map((m) => m.group(0)!).toList();
  final chunksB = _chunkPattern.allMatches(b).map((m) => m.group(0)!).toList();
  final count = math.min(chunksA.length, chunksB.length);

  for (var i = 0; i < count; i++) {
    final ca = chunksA[i];
    final cb = chunksB[i];
    final aIsDigit = _isDigitChunk(ca);
    final bIsDigit = _isDigitChunk(cb);

    if (aIsDigit && bIsDigit) {
      final na = _stripLeadingZeros(ca);
      final nb = _stripLeadingZeros(cb);
      final lenCmp = na.length.compareTo(nb.length);
      if (lenCmp != 0) return lenCmp;
      final valCmp = na.compareTo(nb);
      if (valCmp != 0) return valCmp;
    } else {
      final cmp = ca.toLowerCase().compareTo(cb.toLowerCase());
      if (cmp != 0) return cmp;
    }
  }

  final lenCmp = chunksA.length.compareTo(chunksB.length);
  if (lenCmp != 0) return lenCmp;

  return a.compareTo(b);
}

bool _isValidPagePath(String rawName) {
  final normalized = rawName.replaceAll('\\', '/');
  if (normalized.isEmpty || normalized.endsWith('/')) {
    return false;
  }
  if (normalized.startsWith('__MACOSX/') ||
      normalized.startsWith('._') ||
      normalized.contains('/._')) {
    return false;
  }

  final baseName = normalized.split('/').last;
  final dot = baseName.lastIndexOf('.');
  if (dot < 0 || dot == baseName.length - 1) {
    return false;
  }
  final ext = baseName.substring(dot + 1).toLowerCase();
  return _supportedImageExtensions.contains(ext);
}

Future<T> _withZipStreamInIsolate<T>(
  String filePath,
  String contextLabel,
  T Function(InputFileStream input) action,
) {
  return Isolate.run(() async {
    final input = InputFileStream(filePath);
    try {
      return action(input);
    } on CbzFormatException {
      rethrow;
    } on ArchiveException catch (e) {
      throw CbzFormatException('$contextLabel: $e');
    } on FormatException catch (e) {
      throw CbzFormatException('$contextLabel: $e');
    } on RangeError catch (e) {
      throw CbzFormatException('$contextLabel: $e');
    } finally {
      await input.close();
    }
  });
}

Future<List<String>> _indexArchiveInIsolate(String filePath) {
  return _withZipStreamInIsolate(
    filePath,
    'Invalid CBZ archive',
    (input) {
      final decoder = ZipDecoder();
      final archive = decoder.decodeStream(input);
      if (decoder.directory.filePosition < 0) {
        throw const CbzFormatException('File is not a valid ZIP/CBZ archive.');
      }

      final names = <String>[];
      for (final file in archive.files) {
        if (!file.isFile) continue;
        if (_isValidPagePath(file.name)) {
          names.add(file.name);
        }
      }
      names.sort(naturalCompare);
      return names;
    },
  );
}

Future<Uint8List> _readPageInIsolate(String filePath, String archiveName) {
  return _withZipStreamInIsolate(
    filePath,
    'Failed to decompress CBZ page $archiveName',
    (input) {
      final archive = ZipDecoder().decodeStream(input);
      final entry = archive.findFile(archiveName);
      if (entry == null || !entry.isFile) {
        throw CbzFormatException('Missing CBZ page entry: $archiveName');
      }
      final bytes = entry.readBytes();
      if (bytes == null) {
        throw CbzFormatException('Failed to read CBZ page entry: $archiveName');
      }
      return bytes;
    },
  );
}

/// Pure-Dart streaming `.cbz` comic archive reader with bounded LRU caching.
class CbzBook {
  final String _filePath;
  final int _maxCachedPages;
  final List<CbzPageEntry> _pages;
  final LinkedHashMap<int, Uint8List> _cache = LinkedHashMap<int, Uint8List>();
  final Map<int, Future<Uint8List>> _inFlight = <int, Future<Uint8List>>{};
  bool _closed = false;

  CbzBook._({
    required String filePath,
    required int maxCachedPages,
    required List<CbzPageEntry> pages,
  })  : _filePath = filePath,
        _maxCachedPages = maxCachedPages,
        _pages = List<CbzPageEntry>.unmodifiable(pages);

  /// Opens a `.cbz` file, indexes image entries in natural order, and closes
  /// the directory stream without decompressing page payloads.
  static Future<CbzBook> openFile(
    String filePath, {
    int maxCachedPages = 8,
  }) async {
    if (maxCachedPages < 1) {
      throw ArgumentError.value(
        maxCachedPages,
        'maxCachedPages',
        'Must be at least 1',
      );
    }

    final sortedNames = await _indexArchiveInIsolate(filePath);
    if (sortedNames.isEmpty) {
      throw const CbzFormatException('CBZ archive contains no image pages.');
    }

    final entries = <CbzPageEntry>[
      for (var i = 0; i < sortedNames.length; i++)
        CbzPageEntry(index: i, archiveName: sortedNames[i]),
    ];

    return CbzBook._(
      filePath: filePath,
      maxCachedPages: maxCachedPages,
      pages: entries,
    );
  }

  /// Total number of image pages in the archive.
  int get pageCount => _pages.length;

  /// Ordered list of image page entries in reading order.
  List<CbzPageEntry> get pages => _pages;

  /// Currently cached page indices ordered from least- to most-recently used.
  @visibleForTesting
  List<int> get cachedPageIndices => _cache.keys.toList(growable: false);

  /// Returns the raw image bytes for [pageIndex], decompressing on a background
  /// isolate when not present in the LRU cache.
  Future<Uint8List> getPageBytes(int pageIndex) async {
    if (_closed) {
      throw StateError('CbzBook is closed');
    }
    RangeError.checkValidIndex(pageIndex, _pages, 'pageIndex');

    final cached = _cache.remove(pageIndex);
    if (cached != null) {
      _cache[pageIndex] = cached;
      return cached;
    }

    final pending = _inFlight[pageIndex];
    if (pending != null) {
      return pending;
    }

    final archiveName = _pages[pageIndex].archiveName;
    final future = _readPageInIsolate(_filePath, archiveName);
    _inFlight[pageIndex] = future;

    try {
      final bytes = await future;
      if (_closed) {
        throw StateError('CbzBook is closed');
      }
      _putCache(pageIndex, bytes);
      return bytes;
    } finally {
      _inFlight.remove(pageIndex);
    }
  }

  void _putCache(int pageIndex, Uint8List bytes) {
    _cache.remove(pageIndex);
    _cache[pageIndex] = bytes;
    while (_cache.length > _maxCachedPages) {
      _cache.remove(_cache.keys.first);
    }
  }

  /// Pre-decodes uncached pages within `[pageIndex - radius, pageIndex + radius]`.
  Future<void> prefetchAround(int pageIndex, {int radius = 2}) async {
    if (_closed) return;
    RangeError.checkNotNegative(radius, 'radius');

    final start = math.max(0, pageIndex - radius);
    final end = math.min(_pages.length - 1, pageIndex + radius);
    if (start > end) return;

    final targets = <int>[];
    for (var i = start; i <= end; i++) {
      if (!_cache.containsKey(i)) {
        targets.add(i);
      }
    }
    if (targets.isEmpty) return;

    await Future.wait(targets.map(getPageBytes));
  }

  /// Releases cached page buffers and marks the book closed.
  Future<void> close() async {
    _closed = true;
    _cache.clear();
  }
}
