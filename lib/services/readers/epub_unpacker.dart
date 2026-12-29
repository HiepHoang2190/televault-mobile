import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:path/path.dart' as p;
import 'package:xml/xml.dart';

import '../../models/ebook_document.dart';

const Set<String> _allowedFontObfuscationAlgorithms = <String>{
  'http://www.idpf.org/2008/embedding',
  'http://ns.adobe.com/pdf/enc#RC',
};

const Set<String> _fontExtensions = <String>{
  '.ttf',
  '.otf',
  '.woff',
  '.woff2',
  '.ttc',
};

const Set<String> _htmlExtensions = <String>{
  '.xhtml',
  '.html',
  '.htm',
};

/// Raw chapter XHTML payload extracted from an EPUB spine item.
class UnpackedEpubChapter {
  final String archiveDir;
  final String? tocTitle;
  final String html;

  const UnpackedEpubChapter({
    required this.archiveDir,
    this.tocTitle,
    required this.html,
  });
}

/// Unpacked EPUB package prior to shared HTML-to-block conversion.
class UnpackedEpub {
  final String title;
  final String? author;
  final List<UnpackedEpubChapter> chapters;
  final Map<String, Uint8List> archiveFiles;

  const UnpackedEpub({
    required this.title,
    this.author,
    required this.chapters,
    required this.archiveFiles,
  });
}

class _ManifestItem {
  final String id;
  final String path;
  final String mediaType;
  final Set<String> properties;

  const _ManifestItem({
    required this.id,
    required this.path,
    required this.mediaType,
    required this.properties,
  });

  bool get isHtml {
    if (mediaType == 'application/xhtml+xml' || mediaType == 'text/html') {
      return true;
    }
    return _htmlExtensions.contains(p.posix.extension(path).toLowerCase());
  }
}

/// Normalizes an archive-relative href against [baseDir], stripping fragments.
String resolveEpubArchivePath(String baseDir, String rawHref) {
  final stripped = rawHref.split('#').first.split('?').first.trim();
  if (stripped.isEmpty) return '';

  String decoded;
  try {
    decoded = Uri.decodeFull(stripped);
  } on FormatException {
    decoded = stripped;
  }

  final slashPath = decoded.replaceAll('\\', '/');
  final joined = (baseDir.isEmpty || baseDir == '.' || slashPath.startsWith('/'))
      ? slashPath
      : p.posix.join(baseDir, slashPath);
  final normalized = p.posix.normalize(joined);
  if (normalized.startsWith('/')) {
    return normalized.substring(1);
  }
  return normalized.startsWith('./') ? normalized.substring(2) : normalized;
}

String _normalizeEntryName(String rawName) {
  final slash = rawName.replaceAll('\\', '/');
  final normalized = p.posix.normalize(slash);
  if (normalized.startsWith('/')) {
    return normalized.substring(1);
  }
  return normalized.startsWith('./') ? normalized.substring(2) : normalized;
}

ArchiveFile? _findArchiveFile(Map<String, ArchiveFile> byPath, String target) {
  final exact = byPath[target];
  if (exact != null) return exact;

  final lower = target.toLowerCase();
  for (final entry in byPath.entries) {
    if (entry.key.toLowerCase() == lower) {
      return entry.value;
    }
  }
  return null;
}

Uint8List _readRequiredBytes(ArchiveFile file, String path) {
  final bytes = file.readBytes();
  if (bytes == null) {
    throw EbookFormatException('Failed to read EPUB entry: $path');
  }
  return bytes;
}

XmlDocument _parseXml(Uint8List bytes, String path) {
  try {
    return XmlDocument.parse(utf8.decode(bytes, allowMalformed: true));
  } on XmlException catch (e) {
    throw EbookFormatException('Malformed XML in $path: $e');
  }
}

void _checkEncryptionXml(Map<String, ArchiveFile> byPath) {
  final encFile = _findArchiveFile(byPath, 'META-INF/encryption.xml');
  if (encFile == null) return;

  final xml = _parseXml(
    _readRequiredBytes(encFile, 'META-INF/encryption.xml'),
    'META-INF/encryption.xml',
  );

  for (final element in xml.descendants.whereType<XmlElement>()) {
    if (element.name.local != 'EncryptedData') continue;

    final method = element.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'EncryptionMethod')
        .firstOrNull;
    final algorithm = method?.getAttribute('Algorithm')?.trim() ?? '';

    if (!_allowedFontObfuscationAlgorithms.contains(algorithm)) {
      throw const DrmProtectedBookException('EPUB');
    }

    if (algorithm == 'http://ns.adobe.com/pdf/enc#RC') {
      final cipherRef = element.descendants
          .whereType<XmlElement>()
          .where((e) => e.name.local == 'CipherReference')
          .firstOrNull;
      final uri = cipherRef?.getAttribute('URI')?.trim() ?? '';
      final ext = uri.isEmpty ? '' : p.posix.extension(uri).toLowerCase();
      if (!_fontExtensions.contains(ext)) {
        throw const DrmProtectedBookException('EPUB');
      }
    }
  }
}

Map<String, String> _parseNcxToc(
  Map<String, ArchiveFile> byPath,
  _ManifestItem ncxItem,
) {
  final labels = <String, String>{};
  final file = _findArchiveFile(byPath, ncxItem.path);
  if (file == null) return labels;

  final ncxBytes = file.readBytes();
  if (ncxBytes == null) return labels;
  final xml = _parseXml(ncxBytes, ncxItem.path);
  final ncxDir = p.posix.dirname(ncxItem.path);

  for (final navPoint in xml.descendants.whereType<XmlElement>()) {
    if (navPoint.name.local != 'navPoint') continue;
    final labelText = navPoint.childElements
        .where((e) => e.name.local == 'navLabel')
        .firstOrNull
        ?.childElements
        .where((e) => e.name.local == 'text')
        .firstOrNull
        ?.innerText
        .trim();
    final contentSrc = navPoint.childElements
        .where((e) => e.name.local == 'content')
        .firstOrNull
        ?.getAttribute('src');

    if (labelText == null ||
        labelText.isEmpty ||
        contentSrc == null ||
        contentSrc.isEmpty) {
      continue;
    }
    final targetPath = resolveEpubArchivePath(
      ncxDir == '.' ? '' : ncxDir,
      contentSrc,
    );
    if (targetPath.isNotEmpty) {
      labels.putIfAbsent(targetPath, () => labelText);
    }
  }
  return labels;
}

Map<String, String> _parseNavToc(
  Map<String, ArchiveFile> byPath,
  _ManifestItem navItem,
) {
  final labels = <String, String>{};
  final file = _findArchiveFile(byPath, navItem.path);
  if (file == null) return labels;

  final navBytes = file.readBytes();
  if (navBytes == null) return labels;
  final xml = _parseXml(navBytes, navItem.path);
  final navDir = p.posix.dirname(navItem.path);

  final navElements = xml.descendants
      .whereType<XmlElement>()
      .where((e) => e.name.local == 'nav')
      .toList(growable: false);
  if (navElements.isEmpty) return labels;

  final tocNav = navElements.firstWhere(
    (nav) => nav.attributes.any(
      (a) => a.name.local == 'type' && a.value.split(' ').contains('toc'),
    ),
    orElse: () => navElements.first,
  );

  for (final link in tocNav.descendants.whereType<XmlElement>()) {
    if (link.name.local != 'a') continue;
    final href = link.getAttribute('href');
    final text = link.innerText.replaceAll(RegExp(r'\s+'), ' ').trim();
    if (href == null || href.isEmpty || text.isEmpty) continue;
    final targetPath = resolveEpubArchivePath(
      navDir == '.' ? '' : navDir,
      href,
    );
    if (targetPath.isNotEmpty) {
      labels.putIfAbsent(targetPath, () => text);
    }
  }
  return labels;
}

/// Streams and unpacks an `.epub` archive into metadata, spine XHTML, and files.
Future<UnpackedEpub> unpackEpubFile(
  String filePath, {
  String? fallbackTitle,
}) async {
  final input = InputFileStream(filePath);
  try {
    final decoder = ZipDecoder();
    final archive = decoder.decodeStream(input);
    if (decoder.directory.filePosition < 0) {
      throw const EbookFormatException('File is not a valid ZIP/EPUB archive.');
    }

    final byPath = <String, ArchiveFile>{};
    for (final file in archive.files) {
      if (!file.isFile) continue;
      byPath[_normalizeEntryName(file.name)] = file;
    }

    _checkEncryptionXml(byPath);

    final containerFile = _findArchiveFile(byPath, 'META-INF/container.xml');
    if (containerFile == null) {
      throw const EbookFormatException(
        'EPUB is missing META-INF/container.xml.',
      );
    }
    final containerXml = _parseXml(
      _readRequiredBytes(containerFile, 'META-INF/container.xml'),
      'META-INF/container.xml',
    );
    final rootfile = containerXml.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'rootfile')
        .firstOrNull;
    final opfPathRaw = rootfile?.getAttribute('full-path')?.trim() ?? '';
    if (opfPathRaw.isEmpty) {
      throw const EbookFormatException(
        'EPUB container.xml does not specify a rootfile full-path.',
      );
    }
    final opfPath = _normalizeEntryName(opfPathRaw);
    final opfDirRaw = p.posix.dirname(opfPath);
    final opfDir = opfDirRaw == '.' ? '' : opfDirRaw;

    final opfFile = _findArchiveFile(byPath, opfPath);
    if (opfFile == null) {
      throw EbookFormatException('EPUB package file not found: $opfPath');
    }
    final opfXml = _parseXml(_readRequiredBytes(opfFile, opfPath), opfPath);

    String? title;
    final creators = <String>[];
    final metadataEl = opfXml.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'metadata')
        .firstOrNull;
    if (metadataEl != null) {
      for (final child in metadataEl.descendants.whereType<XmlElement>()) {
        if (child.name.local == 'title' && title == null) {
          final text = child.innerText.trim();
          if (text.isNotEmpty) title = text;
        } else if (child.name.local == 'creator') {
          final text = child.innerText.trim();
          if (text.isNotEmpty) creators.add(text);
        }
      }
    }

    final manifest = <String, _ManifestItem>{};
    _ManifestItem? ncxItem;
    _ManifestItem? navItem;
    for (final itemEl in opfXml.descendants.whereType<XmlElement>()) {
      if (itemEl.name.local != 'item') continue;
      final id = itemEl.getAttribute('id')?.trim() ?? '';
      final href = itemEl.getAttribute('href')?.trim() ?? '';
      final mediaType = itemEl.getAttribute('media-type')?.trim() ?? '';
      final props = (itemEl.getAttribute('properties') ?? '')
          .split(RegExp(r'\s+'))
          .where((s) => s.isNotEmpty)
          .toSet();
      if (id.isEmpty || href.isEmpty) continue;
      final item = _ManifestItem(
        id: id,
        path: resolveEpubArchivePath(opfDir, href),
        mediaType: mediaType,
        properties: props,
      );
      manifest[id] = item;
      if (mediaType == 'application/x-dtbncx+xml') {
        ncxItem ??= item;
      }
      if (props.contains('nav')) {
        navItem ??= item;
      }
    }

    final spineEl = opfXml.descendants
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'spine')
        .firstOrNull;
    if (spineEl == null) {
      throw const EbookFormatException('EPUB package document has no spine.');
    }
    final spineTocId = spineEl.getAttribute('toc')?.trim();
    if (spineTocId != null && manifest.containsKey(spineTocId)) {
      ncxItem = manifest[spineTocId];
    }

    final tocLabels = <String, String>{};
    if (ncxItem != null) {
      tocLabels.addAll(_parseNcxToc(byPath, ncxItem));
    }
    if (navItem != null) {
      for (final entry in _parseNavToc(byPath, navItem).entries) {
        tocLabels.putIfAbsent(entry.key, () => entry.value);
      }
    }

    final chapters = <UnpackedEpubChapter>[];
    for (final itemRef in spineEl.descendants.whereType<XmlElement>()) {
      if (itemRef.name.local != 'itemref') continue;
      final idRef = itemRef.getAttribute('idref')?.trim();
      if (idRef == null) continue;
      final item = manifest[idRef];
      if (item == null || !item.isHtml) continue;
      final file = _findArchiveFile(byPath, item.path);
      if (file == null) continue;

      final htmlBytes = file.readBytes();
      if (htmlBytes == null) continue;
      final chapterDirRaw = p.posix.dirname(item.path);
      chapters.add(
        UnpackedEpubChapter(
          archiveDir: chapterDirRaw == '.' ? '' : chapterDirRaw,
          tocTitle: tocLabels[item.path],
          html: utf8.decode(htmlBytes, allowMalformed: true),
        ),
      );
    }

    // Lazily materialize binary non-HTML assets keyed by normalized path so
    // the shared converter can pull only images referenced by spine HTML.
    final assetBytes = <String, Uint8List>{};
    for (final item in manifest.values) {
      if (item.isHtml || item.mediaType == 'application/x-dtbncx+xml') continue;
      if (!item.mediaType.startsWith('image/')) continue;
      final file = _findArchiveFile(byPath, item.path);
      final bytes = file?.readBytes();
      if (bytes != null) {
        assetBytes[item.path] = bytes;
      }
    }
    // Also index any image archive entries omitted from the manifest.
    for (final entry in byPath.entries) {
      if (assetBytes.containsKey(entry.key)) continue;
      final ext = p.posix.extension(entry.key).toLowerCase();
      if (ext == '.png' ||
          ext == '.jpg' ||
          ext == '.jpeg' ||
          ext == '.webp' ||
          ext == '.gif' ||
          ext == '.bmp') {
        final bytes = entry.value.readBytes();
        if (bytes != null) {
          assetBytes[entry.key] = bytes;
        }
      }
    }

    return UnpackedEpub(
      title: title ?? fallbackTitle ?? 'Untitled',
      author: creators.isEmpty ? null : creators.join(', '),
      chapters: chapters,
      archiveFiles: assetBytes,
    );
  } on DrmProtectedBookException {
    rethrow;
  } on EbookFormatException {
    rethrow;
  } on ArchiveException catch (e) {
    throw EbookFormatException('Invalid EPUB archive: $e');
  } on FormatException catch (e) {
    throw EbookFormatException('Invalid EPUB archive: $e');
  } on RangeError catch (e) {
    throw EbookFormatException('Invalid EPUB archive: $e');
  } finally {
    await input.close();
  }
}
