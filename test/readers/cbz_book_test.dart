import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/readers/cbz_book.dart';

Uint8List _fakePngBytes(int marker) {
  return Uint8List.fromList([
    0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
    marker & 0xFF,
    (marker >> 8) & 0xFF,
  ]);
}

Future<File> _writeTempCbz(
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

void main() {
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('cbz_book_test_');
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('naturalCompare', () {
    test('orders numeric chunks numerically and handles prefixes', () {
      expect(naturalCompare('ch1/page_2.png', 'ch1/page_10.png'), lessThan(0));
      expect(naturalCompare('ch1/page_10.png', 'ch1/page_2.png'), greaterThan(0));
      expect(naturalCompare('page_1.png', 'page_1.png'), 0);
      expect(naturalCompare('vol2/p1.jpg', 'vol10/p1.jpg'), lessThan(0));
      expect(naturalCompare('a1b', 'a1b2'), lessThan(0));
      expect(naturalCompare('Page_2.PNG', 'page_10.png'), lessThan(0));
    });
  });

  group('CbzBook', () {
    test(
      'filters macOS metadata and non-images, sorts naturally, and reads exact bytes',
      () async {
        final p1Bytes = _fakePngBytes(1);
        final p2Bytes = _fakePngBytes(2);
        final p10Bytes = _fakePngBytes(10);

        final cbz = await _writeTempCbz(tempDir, 'comic.cbz', [
          ArchiveFile.directory('ch1/'),
          ArchiveFile.bytes('__MACOSX/._page_1.png', [1, 2, 3]),
          ArchiveFile.bytes('._cover.png', [4, 5, 6]),
          ArchiveFile.bytes('ch1/._hidden.png', [7, 8, 9]),
          ArchiveFile.bytes('.DS_Store', [0, 1]),
          ArchiveFile.string('notes.txt', 'hello'),
          ArchiveFile.bytes('ch1/page_10.png', p10Bytes),
          ArchiveFile.bytes('ch1/page_2.png', p2Bytes),
          ArchiveFile.bytes('ch1/page_1.png', p1Bytes),
        ]);

        final book = await CbzBook.openFile(cbz.path);
        addTearDown(book.close);

        expect(book.pageCount, 3);
        expect(
          book.pages.map((e) => e.archiveName).toList(),
          ['ch1/page_1.png', 'ch1/page_2.png', 'ch1/page_10.png'],
        );
        expect(book.pages.map((e) => e.index).toList(), [0, 1, 2]);

        expect(await book.getPageBytes(1), equals(p2Bytes));
        expect(await book.getPageBytes(0), equals(p1Bytes));
        expect(await book.getPageBytes(2), equals(p10Bytes));
      },
    );

    test('evicts oldest cached pages past maxCachedPages', () async {
      final entries = List.generate(
        10,
        (i) => ArchiveFile.bytes('page_${i + 1}.png', _fakePngBytes(i + 1)),
      );
      final cbz = await _writeTempCbz(tempDir, 'ten_pages.cbz', entries);

      final book = await CbzBook.openFile(cbz.path, maxCachedPages: 4);
      addTearDown(book.close);

      expect(book.pageCount, 10);

      for (var i = 0; i < 10; i++) {
        final bytes = await book.getPageBytes(i);
        expect(bytes, equals(_fakePngBytes(i + 1)));
        expect(book.cachedPageIndices.length, lessThanOrEqualTo(4));
      }

      // Oldest pages (0..5) must have been evicted, keeping only 6..9.
      expect(book.cachedPageIndices, equals([6, 7, 8, 9]));

      // Accessing page 6 promotes it to most-recently-used; accessing page 0
      // then evicts page 7 instead of page 6.
      await book.getPageBytes(6);
      await book.getPageBytes(0);
      expect(book.cachedPageIndices, equals([8, 9, 6, 0]));
    });

    test('prefetchAround populates nearby pages within bounds', () async {
      final entries = List.generate(
        6,
        (i) => ArchiveFile.bytes('p_$i.webp', _fakePngBytes(i)),
      );
      final cbz = await _writeTempCbz(tempDir, 'prefetch.cbz', entries);

      final book = await CbzBook.openFile(cbz.path, maxCachedPages: 8);
      addTearDown(book.close);

      await book.prefetchAround(1, radius: 2);
      expect(book.cachedPageIndices.toSet(), equals({0, 1, 2, 3}));
    });

    test('throws CbzFormatException when archive contains zero image files', () async {
      final cbz = await _writeTempCbz(tempDir, 'no_images.cbz', [
        ArchiveFile.directory('empty_dir/'),
        ArchiveFile.bytes('__MACOSX/._page_1.png', [1, 2, 3]),
        ArchiveFile.bytes('.DS_Store', [0]),
        ArchiveFile.string('notes.txt', 'no images here'),
      ]);

      await expectLater(
        () => CbzBook.openFile(cbz.path),
        throwsA(isA<CbzFormatException>()),
      );
    });

    test('throws CbzFormatException for non-zip corrupt file', () async {
      final badFile = File(p.join(tempDir.path, 'corrupt.cbz'));
      await badFile.writeAsString('not a zip file at all');

      await expectLater(
        () => CbzBook.openFile(badFile.path),
        throwsA(isA<CbzFormatException>()),
      );
    });

    test('throws RangeError on out-of-bounds pageIndex and StateError after close', () async {
      final cbz = await _writeTempCbz(tempDir, 'bounds.cbz', [
        ArchiveFile.bytes('01.jpg', _fakePngBytes(1)),
      ]);
      final book = await CbzBook.openFile(cbz.path);

      await expectLater(
        () => book.getPageBytes(-1),
        throwsA(isA<RangeError>()),
      );
      await expectLater(
        () => book.getPageBytes(1),
        throwsA(isA<RangeError>()),
      );

      await book.close();
      expect(book.cachedPageIndices, isEmpty);

      await expectLater(
        () => book.getPageBytes(0),
        throwsA(isA<StateError>()),
      );
    });
  });
}
