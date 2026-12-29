import 'dart:io';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:html/dom.dart' as dom;
import 'package:html/parser.dart' as html_parser;
import 'package:path/path.dart' as p;

import '../../models/ebook_document.dart';
import 'epub_unpacker.dart';
import 'mobi_unpacker.dart';

const String _pageBreakAttr = 'data-tv-pagebreak';

const Set<String> _skippedTags = <String>{
  'script',
  'style',
  'head',
  'meta',
  'link',
  'title',
  'noscript',
};

const Set<String> _blockContainerTags = <String>{
  'p',
  'div',
  'section',
  'article',
  'header',
  'footer',
  'main',
  'aside',
  'blockquote',
  'pre',
  'ul',
  'ol',
  'li',
  'figure',
  'figcaption',
  'table',
  'thead',
  'tbody',
  'tr',
  'td',
  'th',
  'address',
};

final RegExp _pageBreakOpenTag =
    RegExp(r'<mbp:pagebreak\b[^>]*/?>', caseSensitive: false);
final RegExp _pageBreakCloseTag =
    RegExp(r'</mbp:pagebreak\s*>', caseSensitive: false);
final RegExp _whitespaceRun = RegExp(r'\s+');
final RegExp _mobiEmbedSrc = RegExp(r'^kindle:embed:([0-9a-zA-Z]+)');

class _HtmlBlockCollector {
  final String? Function(dom.Element element) resolveImageKey;
  final List<List<EbookBlock>> sections = <List<EbookBlock>>[];
  List<EbookBlock> _currentBlocks = <EbookBlock>[];
  final List<EbookInlineSpan> _spans = <EbookInlineSpan>[];

  _HtmlBlockCollector(this.resolveImageKey);

  void parseDocument(String html) {
    final normalized = html
        .replaceAll(_pageBreakOpenTag, '<hr $_pageBreakAttr="1">')
        .replaceAll(_pageBreakCloseTag, '');
    final document = html_parser.parse(normalized);
    final rootNodes = document.body?.nodes ?? const <dom.Node>[];
    for (final node in rootNodes) {
      _walkNode(node, bold: false, italic: false);
    }
    _finishSection();
  }

  void _finishSection() {
    _flushParagraph();
    if (_currentBlocks.isNotEmpty) {
      sections.add(_currentBlocks);
      _currentBlocks = <EbookBlock>[];
    }
  }

  void _walkNode(dom.Node node, {required bool bold, required bool italic}) {
    if (node is dom.Text) {
      _appendText(node.data, bold: bold, italic: italic);
      return;
    }
    if (node is! dom.Element) return;

    final tag = node.localName?.toLowerCase() ?? '';
    if (_skippedTags.contains(tag)) return;

    if (tag == 'br') {
      _appendRaw('\n', bold: bold, italic: italic);
      return;
    }

    if (tag == 'hr') {
      if (node.attributes.containsKey(_pageBreakAttr)) {
        _finishSection();
      } else {
        _flushParagraph();
        _currentBlocks.add(const EbookDividerBlock());
      }
      return;
    }

    if (tag == 'img' || tag == 'image') {
      _flushParagraph();
      final key = resolveImageKey(node);
      if (key != null) {
        final rawAlt = node.attributes['alt']?.trim();
        _currentBlocks.add(
          EbookImageBlock(key, (rawAlt == null || rawAlt.isEmpty) ? null : rawAlt),
        );
      }
      return;
    }

    if (tag.length == 2 && tag.codeUnitAt(0) == 0x68) {
      final level = tag.codeUnitAt(1) - 0x30;
      if (level >= 1 && level <= 6) {
        _flushParagraph();
        final headingText =
            node.text.replaceAll(_whitespaceRun, ' ').trim();
        if (headingText.isNotEmpty) {
          _currentBlocks.add(EbookHeadingBlock(level, headingText));
        }
        // Preserve any images embedded inside heading elements.
        for (final child in node.nodes) {
          if (child is dom.Element &&
              (child.localName == 'img' || child.localName == 'image')) {
            _walkNode(child, bold: bold, italic: italic);
          }
        }
        return;
      }
    }

    final nextBold = bold || tag == 'b' || tag == 'strong';
    final nextItalic =
        italic || tag == 'i' || tag == 'em' || tag == 'cite' || tag == 'dfn';

    if (_blockContainerTags.contains(tag)) {
      _flushParagraph();
      if (tag == 'li') {
        _appendRaw('• ', bold: false, italic: false);
      }
      for (final child in node.nodes) {
        _walkNode(child, bold: nextBold, italic: nextItalic);
      }
      _flushParagraph();
      return;
    }

    for (final child in node.nodes) {
      _walkNode(child, bold: nextBold, italic: nextItalic);
    }
  }

  void _appendText(String raw, {required bool bold, required bool italic}) {
    if (raw.isEmpty) return;
    final collapsed = raw.replaceAll(_whitespaceRun, ' ');
    _appendRaw(collapsed, bold: bold, italic: italic);
  }

  void _appendRaw(String text, {required bool bold, required bool italic}) {
    if (text.isEmpty) return;
    if (_spans.isEmpty) {
      final trimmedStart = text.replaceFirst(RegExp(r'^ +'), '');
      if (trimmedStart.isEmpty) return;
      _spans.add(EbookInlineSpan(text: trimmedStart, bold: bold, italic: italic));
      return;
    }

    final prev = _spans.last;
    if (prev.text.endsWith(' ') && text.startsWith(' ')) {
      text = text.replaceFirst(RegExp(r'^ +'), '');
      if (text.isEmpty) return;
    }
    if (prev.bold == bold && prev.italic == italic) {
      _spans[_spans.length - 1] = EbookInlineSpan(
        text: '${prev.text}$text',
        bold: bold,
        italic: italic,
      );
    } else {
      _spans.add(EbookInlineSpan(text: text, bold: bold, italic: italic));
    }
  }

  void _flushParagraph() {
    if (_spans.isEmpty) return;

    while (_spans.isNotEmpty) {
      final first = _spans.first;
      final trimmed = first.text.replaceFirst(RegExp(r'^ +'), '');
      if (trimmed.isEmpty) {
        _spans.removeAt(0);
      } else {
        _spans[0] = EbookInlineSpan(
          text: trimmed,
          bold: first.bold,
          italic: first.italic,
        );
        break;
      }
    }

    while (_spans.isNotEmpty) {
      final last = _spans.last;
      final trimmed = last.text.replaceFirst(RegExp(r' +$'), '');
      if (trimmed.isEmpty) {
        _spans.removeLast();
      } else {
        _spans[_spans.length - 1] = EbookInlineSpan(
          text: trimmed,
          bold: last.bold,
          italic: last.italic,
        );
        break;
      }
    }

    if (_spans.isNotEmpty) {
      _currentBlocks
          .add(EbookParagraphBlock(List<EbookInlineSpan>.unmodifiable(_spans)));
    }
    _spans.clear();
  }
}

List<List<EbookBlock>> _htmlToSections(
  String html, {
  required String? Function(dom.Element element) resolveImageKey,
}) {
  final collector = _HtmlBlockCollector(resolveImageKey);
  collector.parseDocument(html);
  return collector.sections;
}

/// Converts raw HTML into semantic [EbookBlock]s via `package:html`.
List<EbookBlock> htmlToEbookBlocks(
  String html, {
  required String? Function(dom.Element element) resolveImageKey,
}) {
  final sections = _htmlToSections(html, resolveImageKey: resolveImageKey);
  return <EbookBlock>[for (final section in sections) ...section];
}

String _resolveChapterTitle(
  List<EbookBlock> blocks,
  int chapterIndex, {
  String? preferredTitle,
}) {
  if (preferredTitle != null && preferredTitle.trim().isNotEmpty) {
    return preferredTitle.trim();
  }
  for (final block in blocks) {
    if (block is EbookHeadingBlock && block.text.isNotEmpty) {
      return block.text;
    }
  }
  return 'Chapter ${chapterIndex + 1}';
}

List<EbookChapter> _splitMobiSectionsIntoChapters(
  List<List<EbookBlock>> sections,
) {
  final chapters = <EbookChapter>[];

  for (final section in sections) {
    var current = <EbookBlock>[];
    var hasBodyContent = false;
    int? currentHeadingLevel;

    void finalize() {
      if (current.isEmpty) return;
      chapters.add(
        EbookChapter(
          title: _resolveChapterTitle(current, chapters.length),
          blocks: List<EbookBlock>.unmodifiable(current),
        ),
      );
      current = <EbookBlock>[];
      hasBodyContent = false;
      currentHeadingLevel = null;
    }

    for (final block in section) {
      if (block is EbookHeadingBlock && block.level <= 2) {
        final prevHeadingLevel = currentHeadingLevel;
        final startsNewChapter =
            hasBodyContent ||
            (prevHeadingLevel != null && block.level <= prevHeadingLevel);
        if (startsNewChapter && current.isNotEmpty) {
          finalize();
        }
        currentHeadingLevel = block.level;
        current.add(block);
        continue;
      }

      if (block is! EbookHeadingBlock) {
        hasBodyContent = true;
      }
      current.add(block);
    }
    finalize();
  }

  return chapters;
}

String? _resolveMobiImageKey(dom.Element element, Map<String, Uint8List> images) {
  final recIndexAttr = element.attributes['recindex']?.trim();
  if (recIndexAttr != null && recIndexAttr.isNotEmpty) {
    final parsed = int.tryParse(recIndexAttr, radix: 10);
    if (parsed != null && parsed > 0) {
      final key = 'mobi_img_$parsed';
      if (images.containsKey(key)) return key;
    }
  }

  final src = element.attributes['src']?.trim();
  if (src != null) {
    final match = _mobiEmbedSrc.firstMatch(src);
    if (match != null) {
      final parsed = int.tryParse(match.group(1)!, radix: 32);
      if (parsed != null && parsed > 0) {
        final key = 'mobi_img_$parsed';
        if (images.containsKey(key)) return key;
      }
    }
  }

  return null;
}

String? _findElementImageRef(dom.Element element) {
  final src = element.attributes['src'];
  if (src != null && src.trim().isNotEmpty) return src;
  final href = element.attributes['href'];
  if (href != null && href.trim().isNotEmpty) return href;
  final xlinkHref = element.attributes['xlink:href'];
  if (xlinkHref != null && xlinkHref.trim().isNotEmpty) return xlinkHref;
  return null;
}

Future<EbookDocument> _loadEbookInIsolate(String filePath) async {
  final fallbackTitle = p.basenameWithoutExtension(filePath);
  final ext = p.extension(filePath).toLowerCase();

  if (ext == '.epub') {
    return _loadEpub(filePath, fallbackTitle);
  }
  if (ext == '.mobi' || ext == '.azw3' || ext == '.azw' || ext == '.prc') {
    return _loadMobi(filePath, fallbackTitle);
  }

  final file = File(filePath);
  final raf = await file.open();
  final Uint8List magic;
  try {
    magic = await raf.read(4);
  } finally {
    await raf.close();
  }

  if (magic.length >= 4 &&
      magic[0] == 0x50 &&
      magic[1] == 0x4B &&
      magic[2] == 0x03 &&
      magic[3] == 0x04) {
    return _loadEpub(filePath, fallbackTitle);
  }
  throw EbookFormatException('Unsupported ebook format: $ext');
}

EbookDocument _loadMobi(String filePath, String fallbackTitle) {
  final bytes = File(filePath).readAsBytesSync();
  final unpacked = unpackMobiBytes(bytes, fallbackTitle: fallbackTitle);
  final sections = _htmlToSections(
    unpacked.html,
    resolveImageKey: (el) => _resolveMobiImageKey(el, unpacked.images),
  );
  final chapters = _splitMobiSectionsIntoChapters(sections);

  return EbookDocument(
    title: unpacked.title,
    author: unpacked.author,
    chapters: List<EbookChapter>.unmodifiable(chapters),
    images: Map<String, Uint8List>.unmodifiable(unpacked.images),
  );
}

Future<EbookDocument> _loadEpub(String filePath, String fallbackTitle) async {
  final unpacked = await unpackEpubFile(filePath, fallbackTitle: fallbackTitle);
  final usedImages = <String, Uint8List>{};
  final chapters = <EbookChapter>[];

  for (final rawChapter in unpacked.chapters) {
    final blocks = htmlToEbookBlocks(
      rawChapter.html,
      resolveImageKey: (el) {
        final ref = _findElementImageRef(el);
        if (ref == null) return null;
        final resolved = resolveEpubArchivePath(rawChapter.archiveDir, ref);
        final bytes = unpacked.archiveFiles[resolved];
        if (bytes == null) return null;
        usedImages[resolved] = bytes;
        return resolved;
      },
    );

    if (blocks.isEmpty) continue;
    chapters.add(
      EbookChapter(
        title: _resolveChapterTitle(
          blocks,
          chapters.length,
          preferredTitle: rawChapter.tocTitle,
        ),
        blocks: List<EbookBlock>.unmodifiable(blocks),
      ),
    );
  }

  return EbookDocument(
    title: unpacked.title,
    author: unpacked.author,
    chapters: List<EbookChapter>.unmodifiable(chapters),
    images: Map<String, Uint8List>.unmodifiable(usedImages),
  );
}

/// Loads a `.mobi`, `.azw3`, or `.epub` file into an [EbookDocument] on a
/// background isolate.
Future<EbookDocument> loadEbookFromFile(String filePath) {
  return Isolate.run(() => _loadEbookInIsolate(filePath));
}
