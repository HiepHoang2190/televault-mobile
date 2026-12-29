import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/models/ebook_document.dart';
import 'package:televault/services/readers/ebook_loader.dart';
import 'package:televault/services/readers/mobi_unpacker.dart';

Uint8List _fakePngBytes(int marker) {
  return Uint8List.fromList([
    0x89,
    0x50,
    0x4E,
    0x47,
    0x0D,
    0x0A,
    0x1A,
    0x0A,
    marker & 0xFF,
    (marker >> 8) & 0xFF,
    0xDE,
    0xAD,
  ]);
}

/// Minimal PalmDOC LZ77 encoder for synthetic test fixtures.
Uint8List _palmDocCompress(Uint8List input) {
  final out = BytesBuilder(copy: false);
  var i = 0;
  while (i < input.length) {
    final b = input[i];
    if (b == 0x20 &&
        i + 1 < input.length &&
        input[i + 1] >= 0x40 &&
        input[i + 1] <= 0x7F) {
      out.addByte(input[i + 1] ^ 0x80);
      i += 2;
    } else if (b == 0x00 || (b >= 0x09 && b <= 0x7F)) {
      out.addByte(b);
      i++;
    } else {
      final runStart = i;
      while (i < input.length && (i - runStart) < 8) {
        final cur = input[i];
        if (cur == 0x00 || (cur >= 0x09 && cur <= 0x7F)) {
          break;
        }
        i++;
      }
      final runLen = i - runStart;
      out.addByte(runLen);
      out.add(input.sublist(runStart, i));
    }
  }
  return out.takeBytes();
}

Uint8List _buildExthHeader(List<({int type, Uint8List data})> records) {
  final body = BytesBuilder(copy: false);
  for (final rec in records) {
    final header = ByteData(8)
      ..setUint32(0, rec.type, Endian.big)
      ..setUint32(4, rec.data.length + 8, Endian.big);
    body.add(header.buffer.asUint8List());
    body.add(rec.data);
  }
  final bodyBytes = body.takeBytes();
  final totalLen = 12 + bodyBytes.length;
  final paddedLen = (totalLen + 3) & ~3;
  final out = Uint8List(paddedLen);
  out.setRange(0, 4, ascii.encode('EXTH'));
  ByteData.sublistView(out)
    ..setUint32(4, totalLen, Endian.big)
    ..setUint32(8, records.length, Endian.big);
  out.setRange(12, 12 + bodyBytes.length, bodyBytes);
  return out;
}

Uint8List _buildMobiHeaderRecord0({
  required int compression,
  required int textRecordCount,
  required int textLength,
  required int encryptionType,
  int textEncoding = 65001,
  int mobiVersion = 6,
  String title = 'Synthetic MOBI',
  String? author,
  int firstImageIndex = 0xFFFFFFFF,
  int? kf8BoundaryIndex,
}) {
  const mobiHeaderLen = 232;
  const exthStart = 16 + mobiHeaderLen;
  final titleBytes = utf8.encode(title);
  final exthEntries = <({int type, Uint8List data})>[
    if (author != null) (type: 100, data: Uint8List.fromList(utf8.encode(author))),
    if (kf8BoundaryIndex != null)
      (
        type: 121,
        data: (ByteData(4)..setUint32(0, kf8BoundaryIndex, Endian.big))
            .buffer
            .asUint8List(),
      ),
  ];
  final exthBytes =
      exthEntries.isEmpty ? Uint8List(0) : _buildExthHeader(exthEntries);
  final fullNameOffset = exthStart + exthBytes.length;
  final totalSize = fullNameOffset + titleBytes.length + 4;
  final record0 = Uint8List(totalSize);
  final view = ByteData.sublistView(record0);

  // PalmDOC header (0..15)
  view
    ..setUint16(0, compression, Endian.big)
    ..setUint32(4, textLength, Endian.big)
    ..setUint16(8, textRecordCount, Endian.big)
    ..setUint16(10, 4096, Endian.big)
    ..setUint16(12, encryptionType, Endian.big);

  // MOBI header (starts at 16)
  record0.setRange(16, 20, ascii.encode('MOBI'));
  view
    ..setUint32(20, mobiHeaderLen, Endian.big)
    ..setUint32(24, 2, Endian.big) // MOBI type = book
    ..setUint32(28, textEncoding, Endian.big)
    ..setUint32(36, mobiVersion, Endian.big)
    ..setUint32(84, fullNameOffset, Endian.big)
    ..setUint32(88, titleBytes.length, Endian.big)
    ..setUint32(108, firstImageIndex, Endian.big)
    ..setUint32(128, exthBytes.isEmpty ? 0 : 0x40, Endian.big);

  if (exthBytes.isNotEmpty) {
    record0.setRange(exthStart, exthStart + exthBytes.length, exthBytes);
  }
  record0.setRange(
    fullNameOffset,
    fullNameOffset + titleBytes.length,
    titleBytes,
  );
  return record0;
}

Uint8List _buildPalmDb(String dbName, List<Uint8List> records) {
  final header = Uint8List(78 + records.length * 8);
  final nameBytes = ascii.encode(dbName);
  header.setRange(
    0,
    nameBytes.length > 31 ? 31 : nameBytes.length,
    nameBytes,
  );
  header.setRange(60, 68, ascii.encode('BOOKMOBI'));
  ByteData.sublistView(header).setUint16(76, records.length, Endian.big);

  var offset = header.length;
  for (var i = 0; i < records.length; i++) {
    ByteData.sublistView(header)
      ..setUint32(78 + i * 8, offset, Endian.big)
      ..setUint32(78 + i * 8 + 4, i, Endian.big);
    offset += records[i].length;
  }

  final out = BytesBuilder(copy: false)..add(header);
  for (final rec in records) {
    out.add(rec);
  }
  return out.takeBytes();
}

Future<File> _writeTempEpub(
  Directory dir,
  String filename,
  List<ArchiveFile> entries,
) async {
  final archive = Archive();
  for (final entry in entries) {
    archive.add(entry);
  }
  final encoded = ZipEncoder().encode(archive);
  final file = File(p.join(dir.path, filename));
  await file.writeAsBytes(encoded, flush: true);
  return file;
}

String _paragraphText(EbookBlock block) {
  expect(block, isA<EbookParagraphBlock>());
  final para = block as EbookParagraphBlock;
  return para.spans.map((s) => s.text).join();
}

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('ebook_loader_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('palmDocLz77Decompress', () {
    test('decodes literals, literal runs, space-XOR, and overlapping back-refs', () {
      final compressed = Uint8List.fromList([
        0x03, 0xE1, 0xBB, 0x87, // literal run: 'ệ' (3 UTF-8 bytes)
        0x41, // 'A'
        0x00, // literal null byte
        0xE1, // ' ' + ('a')
        0x80 | 0x00, 0x08 | 0x01, // distance=1, length=4 -> repeats 'a' 4 times
      ]);
      final result = palmDocLz77Decompress(compressed);
      expect(
        result,
        equals(Uint8List.fromList([
          0xE1, 0xBB, 0x87,
          0x41,
          0x00,
          0x20, 0x61,
          0x61, 0x61, 0x61, 0x61,
        ])),
      );
    });

    test('throws EbookFormatException on truncated or invalid streams', () {
      expect(
        () => palmDocLz77Decompress(Uint8List.fromList([0x04, 0x01, 0x02])),
        throwsA(isA<EbookFormatException>()),
      );
      expect(
        () => palmDocLz77Decompress(Uint8List.fromList([0x80])),
        throwsA(isA<EbookFormatException>()),
      );
      expect(
        () => palmDocLz77Decompress(Uint8List.fromList([0x80, 0x20])), // dist=4 on empty output
        throwsA(isA<EbookFormatException>()),
      );
    });
  });

  group('MOBI / AZW3 loader', () {
    test(
      'preserves Vietnamese UTF-8 split across 4096-byte PalmDOC LZ77 record boundary, splits chapters, and extracts images',
      () async {
        // 'ệ' in UTF-8 is [0xE1, 0xBB, 0x87]. Put 0xE1 at byte 4095 of record 1,
        // and [0xBB, 0x87] at bytes 0..1 of record 2.
        const prefixHtml = '<html><body><h1>Chương 1</h1><p>';
        final splitMarkerBytes = utf8.encode('Tiếng Vi');
        final eBytes = utf8.encode('ệ');
        expect(eBytes, equals([0xE1, 0xBB, 0x87]));

        final suffixAfterSplit = utf8.encode(
          't sắc nét</p>'
          '<img recindex="0001" alt="Minh họa"/>'
          '<mbp:pagebreak/>'
          '<h1>Chương 2</h1>'
          '<p>Nội dung chương hai.</p>'
          '</body></html>',
        );

        final prefixBytes = utf8.encode(prefixHtml);
        final padLen = 4096 - prefixBytes.length - splitMarkerBytes.length - 1;
        expect(padLen, greaterThan(0));

        final record1Plain = BytesBuilder(copy: false)
          ..add(prefixBytes)
          ..add(List<int>.filled(padLen, 0x20)) // spaces inside <p> collapsed
          ..add(splitMarkerBytes)
          ..addByte(eBytes[0]); // byte 4095 == 0xE1
        final r1Bytes = record1Plain.takeBytes();
        expect(r1Bytes.length, 4096);
        expect(r1Bytes[4095], 0xE1);

        final record2Plain = BytesBuilder(copy: false)
          ..add(eBytes.sublist(1)) // bytes 0..1 == [0xBB, 0x87]
          ..add(suffixAfterSplit);
        final r2Bytes = record2Plain.takeBytes();

        final pngBytes = _fakePngBytes(42);
        final r0 = _buildMobiHeaderRecord0(
          compression: 2, // PalmDOC LZ77
          textRecordCount: 2,
          textLength: r1Bytes.length + r2Bytes.length,
          encryptionType: 0,
          title: 'Sách Tiếng Việt',
          author: 'Nguyễn Văn A',
          firstImageIndex: 3,
        );

        final mobiBytes = _buildPalmDb('SachViet', [
          r0,
          _palmDocCompress(r1Bytes),
          _palmDocCompress(r2Bytes),
          pngBytes,
        ]);

        final file = File(p.join(tempDir.path, 'viet_split.mobi'));
        await file.writeAsBytes(mobiBytes, flush: true);

        final doc = await loadEbookFromFile(file.path);

        expect(doc.title, 'Sách Tiếng Việt');
        expect(doc.author, 'Nguyễn Văn A');
        expect(doc.chapters.length, 2);

        final ch1 = doc.chapters[0];
        expect(ch1.title, 'Chương 1');
        expect(ch1.blocks.length, greaterThanOrEqualTo(3));
        expect(ch1.blocks[0], isA<EbookHeadingBlock>());
        final paraText = _paragraphText(ch1.blocks[1]);
        expect(paraText, 'Tiếng Việt sắc nét');
        expect(paraText.contains('\uFFFD'), isFalse);

        final imgBlock = ch1.blocks[2] as EbookImageBlock;
        expect(imgBlock.alt, 'Minh họa');
        expect(doc.images[imgBlock.imageKey], equals(pngBytes));

        final ch2 = doc.chapters[1];
        expect(ch2.title, 'Chương 2');
        expect(_paragraphText(ch2.blocks[1]), 'Nội dung chương hai.');
      },
    );

    test('prefers KF8 section in dual MOBI+AZW3 files with BOUNDARY record', () async {
      final mobiHtml = utf8.encode('<html><body><p>Old MOBI6 text</p></body></html>');
      final kf8Html = utf8.encode('<html><body><h1>KF8</h1><p>Bản KF8 mới</p></body></html>');
      final pngBytes = _fakePngBytes(7);

      final mobiR0 = _buildMobiHeaderRecord0(
        compression: 1,
        textRecordCount: 1,
        textLength: mobiHtml.length,
        encryptionType: 0,
        title: 'Old Title',
        author: 'Tác giả chung',
        kf8BoundaryIndex: 2,
      );
      final boundaryRec = Uint8List.fromList(ascii.encode('BOUNDARY'));
      final kf8R0 = _buildMobiHeaderRecord0(
        compression: 1,
        textRecordCount: 1,
        textLength: kf8Html.length,
        encryptionType: 0,
        mobiVersion: 8,
        title: 'KF8 Title',
        firstImageIndex: 5,
      );

      final azw3Bytes = _buildPalmDb('DualBook', [
        mobiR0,
        Uint8List.fromList(mobiHtml),
        boundaryRec,
        kf8R0,
        Uint8List.fromList(kf8Html),
        pngBytes,
      ]);

      final file = File(p.join(tempDir.path, 'dual.azw3'));
      await file.writeAsBytes(azw3Bytes, flush: true);

      final doc = await loadEbookFromFile(file.path);
      expect(doc.title, 'KF8 Title');
      expect(doc.author, 'Tác giả chung');
      expect(doc.chapters.length, 1);
      expect(doc.chapters.first.title, 'KF8');
      expect(_paragraphText(doc.chapters.first.blocks[1]), 'Bản KF8 mới');
    });

    test(
      'resolves shared pre-BOUNDARY images when KF8 repeats mobi6 firstImageIndex',
      () async {
        final mobiHtml = utf8.encode('<html><body><p>MOBI6</p></body></html>');
        final kf8Html = utf8.encode(
          '<html><body><h1>KF8</h1><img recindex="0001" alt="Shared"/></body></html>',
        );
        final sharedPng = _fakePngBytes(55);
        final decoysAtRelativeOffset = _fakePngBytes(999);

        // Record layout:
        // 0: mobi6 header (firstImageIndex=2, boundary=3)
        // 1: mobi6 HTML
        // 2: sharedPng (real image before BOUNDARY)
        // 3: BOUNDARY
        // 4: kf8 header (repeats firstImageIndex=2)
        // 5: kf8 HTML
        // 6: decoysAtRelativeOffset (4 + 2 = 6; must NOT be selected)
        final mobiR0 = _buildMobiHeaderRecord0(
          compression: 1,
          textRecordCount: 1,
          textLength: mobiHtml.length,
          encryptionType: 0,
          title: 'Shared Image Book',
          firstImageIndex: 2,
          kf8BoundaryIndex: 3,
        );
        final kf8R0 = _buildMobiHeaderRecord0(
          compression: 1,
          textRecordCount: 1,
          textLength: kf8Html.length,
          encryptionType: 0,
          mobiVersion: 8,
          title: 'Shared Image Book KF8',
          firstImageIndex: 2,
        );

        final azw3Bytes = _buildPalmDb('SharedDual', [
          mobiR0,
          Uint8List.fromList(mobiHtml),
          sharedPng,
          Uint8List.fromList(ascii.encode('BOUNDARY')),
          kf8R0,
          Uint8List.fromList(kf8Html),
          decoysAtRelativeOffset,
        ]);

        final file = File(p.join(tempDir.path, 'dual_shared_images.azw3'));
        await file.writeAsBytes(azw3Bytes, flush: true);

        final doc = await loadEbookFromFile(file.path);
        expect(doc.title, 'Shared Image Book KF8');
        expect(doc.chapters.length, 1);
        final imgBlock = doc.chapters.first.blocks[1] as EbookImageBlock;
        expect(imgBlock.alt, 'Shared');
        expect(doc.images[imgBlock.imageKey], equals(sharedPng));
      },
    );

    test('throws EbookFormatException when PalmDB first record overlaps table', () async {
      final badBytes = _buildPalmDb('BadOffset', [Uint8List(16)]);
      // tableEnd is 78 + 8 = 86; corrupt offsets[0] to 80.
      ByteData.sublistView(badBytes).setUint32(78, 80, Endian.big);

      final file = File(p.join(tempDir.path, 'bad_offset.mobi'));
      await file.writeAsBytes(badBytes, flush: true);

      await expectLater(
        () => loadEbookFromFile(file.path),
        throwsA(isA<EbookFormatException>()),
      );
    });

    test('throws DrmProtectedBookException when encryptionType != 0', () async {
      final drmR0 = _buildMobiHeaderRecord0(
        compression: 2,
        textRecordCount: 1,
        textLength: 10,
        encryptionType: 2,
        title: 'Locked Book',
      );
      final mobiBytes = _buildPalmDb('Locked', [
        drmR0,
        Uint8List(10),
      ]);
      final file = File(p.join(tempDir.path, 'drm.mobi'));
      await file.writeAsBytes(mobiBytes, flush: true);

      await expectLater(
        () => loadEbookFromFile(file.path),
        throwsA(
          isA<DrmProtectedBookException>().having((e) => e.format, 'format', 'MOBI'),
        ),
      );
    });
  });

  group('EPUB loader', () {
    test(
      'parses metadata, spine order, NCX TOC titles, inline formatting, dividers, and images',
      () async {
        final pngBytes = _fakePngBytes(99);
        const containerXml = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

        const opfXml = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="2.0" unique-identifier="uid">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Truyện Kiều</dc:title>
    <dc:creator>Nguyễn Du</dc:creator>
  </metadata>
  <manifest>
    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
    <item id="ch1" href="text/ch1.xhtml" media-type="application/xhtml+xml"/>
    <item id="ch2" href="text/ch2.xhtml" media-type="application/xhtml+xml"/>
    <item id="fig1" href="images/fig1.png" media-type="image/png"/>
  </manifest>
  <spine toc="ncx">
    <itemref idref="ch2"/>
    <itemref idref="ch1"/>
  </spine>
</package>''';

        const ncxXml = '''<?xml version="1.0" encoding="UTF-8"?>
<ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
  <navMap>
    <navPoint id="p1" playOrder="1">
      <navLabel><text>Lời mở đầu</text></navLabel>
      <content src="text/ch2.xhtml"/>
    </navPoint>
    <navPoint id="p2" playOrder="2">
      <navLabel><text>Hồi kết</text></navLabel>
      <content src="text/ch1.xhtml#top"/>
    </navPoint>
  </navMap>
</ncx>''';

        const ch2Html = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <body>
    <h1>Mở</h1>
    <p>Trăm năm trong cõi <b>người ta</b>, chữ tài chữ mệnh <i>khéo là ghét nhau</i>.</p>
    <img src="../images/fig1.png" alt="Tranh minh họa"/>
  </body>
</html>''';

        const ch1Html = '''<?xml version="1.0" encoding="UTF-8"?>
<html xmlns="http://www.w3.org/1999/xhtml">
  <body>
    <p>Đoạn trước</p>
    <hr/>
    <p>Đoạn sau</p>
  </body>
</html>''';

        final epub = await _writeTempEpub(tempDir, 'kieu.epub', [
          ArchiveFile.string('mimetype', 'application/epub+zip'),
          ArchiveFile.string('META-INF/container.xml', containerXml),
          ArchiveFile.string('OEBPS/content.opf', opfXml),
          ArchiveFile.string('OEBPS/toc.ncx', ncxXml),
          ArchiveFile.string('OEBPS/text/ch1.xhtml', ch1Html),
          ArchiveFile.string('OEBPS/text/ch2.xhtml', ch2Html),
          ArchiveFile.bytes('OEBPS/images/fig1.png', pngBytes),
        ]);

        final doc = await loadEbookFromFile(epub.path);

        expect(doc.title, 'Truyện Kiều');
        expect(doc.author, 'Nguyễn Du');
        expect(doc.chapters.length, 2);

        // Spine order is ch2 then ch1, with NCX titles overriding heading/fallback.
        final first = doc.chapters[0];
        expect(first.title, 'Lời mở đầu');
        expect(first.blocks[0], isA<EbookHeadingBlock>());
        final para = first.blocks[1] as EbookParagraphBlock;
        expect(
          para.spans.any((s) => s.bold && s.text.contains('người ta')),
          isTrue,
        );
        expect(
          para.spans.any((s) => s.italic && s.text.contains('khéo là ghét nhau')),
          isTrue,
        );
        final img = first.blocks[2] as EbookImageBlock;
        expect(img.alt, 'Tranh minh họa');
        expect(doc.images[img.imageKey], equals(pngBytes));

        final second = doc.chapters[1];
        expect(second.title, 'Hồi kết');
        expect(_paragraphText(second.blocks[0]), 'Đoạn trước');
        expect(second.blocks[1], isA<EbookDividerBlock>());
        expect(_paragraphText(second.blocks[2]), 'Đoạn sau');
      },
    );

    test('throws DrmProtectedBookException for non-font encryption.xml entries', () async {
      const encryptionXml = '''<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
    <enc:CipherData>
      <enc:CipherReference URI="OEBPS/text/ch1.xhtml"/>
    </enc:CipherData>
  </enc:EncryptedData>
</encryption>''';

      final epub = await _writeTempEpub(tempDir, 'drm.epub', [
        ArchiveFile.string('mimetype', 'application/epub+zip'),
        ArchiveFile.string('META-INF/encryption.xml', encryptionXml),
      ]);

      await expectLater(
        () => loadEbookFromFile(epub.path),
        throwsA(
          isA<DrmProtectedBookException>().having((e) => e.format, 'format', 'EPUB'),
        ),
      );
    });

    test('throws DrmProtectedBookException for Adobe font RC without CipherReference URI', () async {
      const encryptionXml = '''<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://ns.adobe.com/pdf/enc#RC"/>
    <enc:CipherData/>
  </enc:EncryptedData>
</encryption>''';

      final epub = await _writeTempEpub(tempDir, 'adobe_rc_empty.epub', [
        ArchiveFile.string('mimetype', 'application/epub+zip'),
        ArchiveFile.string('META-INF/encryption.xml', encryptionXml),
      ]);

      await expectLater(
        () => loadEbookFromFile(epub.path),
        throwsA(
          isA<DrmProtectedBookException>().having((e) => e.format, 'format', 'EPUB'),
        ),
      );
    });

    test('allows EPUB with IDPF font obfuscation only in encryption.xml', () async {
      const encryptionXml = '''<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.idpf.org/2008/embedding"/>
    <enc:CipherData>
      <enc:CipherReference URI="OEBPS/fonts/body.woff2"/>
    </enc:CipherData>
  </enc:EncryptedData>
</encryption>''';
      const containerXml = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';
      const opfXml = '''<?xml version="1.0" encoding="UTF-8"?>
<package xmlns="http://www.idpf.org/2007/opf" version="3.0">
  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
    <dc:title>Font Obfuscated Book</dc:title>
  </metadata>
  <manifest>
    <item id="ch1" href="ch1.xhtml" media-type="application/xhtml+xml"/>
  </manifest>
  <spine>
    <itemref idref="ch1"/>
  </spine>
</package>''';

      final epub = await _writeTempEpub(tempDir, 'obfuscated_font.epub', [
        ArchiveFile.string('mimetype', 'application/epub+zip'),
        ArchiveFile.string('META-INF/encryption.xml', encryptionXml),
        ArchiveFile.string('META-INF/container.xml', containerXml),
        ArchiveFile.string('OEBPS/content.opf', opfXml),
        ArchiveFile.string(
          'OEBPS/ch1.xhtml',
          '<html><body><p>Readable chapter</p></body></html>',
        ),
      ]);

      final doc = await loadEbookFromFile(epub.path);
      expect(doc.title, 'Font Obfuscated Book');
      expect(doc.chapters.length, 1);
      expect(_paragraphText(doc.chapters.first.blocks.first), 'Readable chapter');
    });
  });
}
