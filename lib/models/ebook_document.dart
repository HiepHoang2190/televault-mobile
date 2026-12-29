import 'dart:typed_data';

/// Thrown when an ebook file is encrypted with DRM and cannot be opened.
class DrmProtectedBookException implements Exception {
  final String format;

  const DrmProtectedBookException(this.format);

  @override
  String toString() => 'DrmProtectedBookException: $format';
}

/// Thrown when an ebook file is malformed or uses an unsupported variant.
class EbookFormatException implements Exception {
  final String message;

  const EbookFormatException(this.message);

  @override
  String toString() => 'EbookFormatException: $message';
}

/// Styled run of inline text within an [EbookParagraphBlock].
class EbookInlineSpan {
  final String text;
  final bool bold;
  final bool italic;

  const EbookInlineSpan({
    required this.text,
    this.bold = false,
    this.italic = false,
  });

  @override
  String toString() =>
      'EbookInlineSpan(text: $text, bold: $bold, italic: $italic)';
}

/// Semantic block rendered inside an [EbookChapter].
sealed class EbookBlock {
  const EbookBlock();
}

/// Section or chapter heading block (`h1`–`h6`).
class EbookHeadingBlock extends EbookBlock {
  final int level;
  final String text;

  const EbookHeadingBlock(this.level, this.text);

  @override
  String toString() => 'EbookHeadingBlock(level: $level, text: $text)';
}

/// Paragraph containing one or more styled inline text spans.
class EbookParagraphBlock extends EbookBlock {
  final List<EbookInlineSpan> spans;

  const EbookParagraphBlock(this.spans);

  @override
  String toString() => 'EbookParagraphBlock(spans: $spans)';
}

/// Embedded image block referencing an entry in [EbookDocument.images].
class EbookImageBlock extends EbookBlock {
  final String imageKey;
  final String? alt;

  const EbookImageBlock(this.imageKey, this.alt);

  @override
  String toString() => 'EbookImageBlock(imageKey: $imageKey, alt: $alt)';
}

/// Horizontal thematic break (`<hr>`).
class EbookDividerBlock extends EbookBlock {
  const EbookDividerBlock();

  @override
  String toString() => 'EbookDividerBlock()';
}

/// Ordered chapter containing a title and parsed content blocks.
class EbookChapter {
  final String title;
  final List<EbookBlock> blocks;

  const EbookChapter({
    required this.title,
    required this.blocks,
  });
}

/// Unified parsed ebook representation shared across MOBI/AZW3 and EPUB.
class EbookDocument {
  final String title;
  final String? author;
  final List<EbookChapter> chapters;
  final Map<String, Uint8List> images;

  const EbookDocument({
    required this.title,
    this.author,
    required this.chapters,
    required this.images,
  });
}
