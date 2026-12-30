import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/vault_tree.dart';
import 'package:televault/utils/cover_picker.dart';

VaultEntry file(int id, String path, int bytes) => VaultEntry(
  messageId: id,
  path: path,
  size: bytes,
  sha256: '',
  mtime: DateTime.utc(2026, 1, id),
);

void main() {
  final entries = [
    file(1, '/2024/Story/cover.jpg', 100000),
    file(2, '/2024/Story/CustomArc/1.cbz', 50000000),
    file(3, '/2024/Story/CustomArc/Deep/2.epub', 60000000),
    file(4, '/2024/Story B/1.cbz', 20000000),
    file(5, '/2024/readme.txt', 1000),
    file(6, '/Rác/2024/Story/old.pdf', 500000000),
    file(7, '/.televault-versions/v1/Story/old.pdf', 900000000),
    file(8, '/2024/Story/Empty/', 0),
    file(9, '/root.txt', 900),
  ];

  test('equivalent Unicode spellings count once and keep the newest file', () {
    final all = [
      file(1, '/Books/Café/cover.jpg', 10),
      file(2, '/Books/Café/CBZ/tập.cbz', 100),
      file(3, '/Books/Cafe\u0301/CBZ/tập.cbz', 200),
      file(4, '/Books/Cafe\u0301/EPUB/2.epub', 300),
    ];
    final rows = listStoryFolders(all);
    expect(rows.single.path, '/Books/Café/');
    expect(rows.single.size, 510);
    expect(rows.single.totalFiles, 3);
    expect(computeStoryCovers(all, rows)[rows.single.path]!.formats, [
      'cbz',
      'epub',
    ]);
    expect(listFolder(all, rows.single.path).folders, ['CBZ', 'EPUB']);
  });

  test('names sort naturally, keeping same titles at distinct paths', () {
    final rows = listStoryFolders([
      file(1, '/Books/Story 10/a.pdf', 10),
      file(2, '/Books/story 2/a.pdf', 20),
      file(3, '/Other/story 2/a.pdf', 30),
    ]);
    expect(rows.map((s) => s.path), [
      '/Books/story 2/',
      '/Other/story 2/',
      '/Books/Story 10/',
    ]);
  });

  test(
    'counts direct and recursive entries separately without summing overlapping rows',
    () {
      final listing = listStories([
        ...entries,
        file(10, '/2024/Story/CustomArc/Deep/2.epub', 60),
      ]);
      final story = listing.stories.singleWhere(
        (s) => s.path == '/2024/Story/',
      );
      expect(story.size, 50100060);
      expect(story.fileCount, 1);
      expect(story.totalFiles, 3);
      expect(story.folderCount, 2);
      expect(story.totalFolders, 3);
      expect(story.mtime, DateTime.utc(2026, 1, 10));
      expect(listing.totalFiles, 5);
      expect(
        listing.stories.singleWhere((s) => s.path == '/2024/').totalFiles,
        5,
      );
      final stats = computeSubfolderStats(entries, '/2024/')['Story']!;
      expect(stats.totalFiles, 3);
      expect(stats.totalFolders, 3);
      expect(stats.size, 110100000);
      expect(folderSize(entries, '/'), 130101900);
      final trash = computeSubfolderStats(entries, '/Rác/');
      expect(trash['2024']!.totalFiles, 1);
      expect(trash['2024']!.totalFolders, 1);
      expect(trash['2024']!.size, 500000000);
      expect(listing.stories.any((s) => s.path.startsWith('/Rác/')), isFalse);
    },
  );

  test('a nested wrapper cover is eligible, a sibling title is not', () {
    final all = [
      file(1, '/Books/Foo/CBZ - Upscale/Vol 01/cover.jpg', 10),
      file(2, '/Books/Foo/CBZ - Upscale/Vol 01/1.cbz', 20),
      file(3, '/Books/note.txt', 1),
      file(4, '/Books/86/cover.jpg', 50),
    ];
    final rows = listStoryFolders(all);
    final meta = computeStoryCovers(all, rows);
    expect(meta['/Books/Foo/']!.coverMessageId, 1);
    expect(meta['/Books/']?.coverMessageId, isNull);
    expect(rows.singleWhere((s) => s.path == '/Books/Foo/').totalFiles, 2);
  });

  test('cover plus unknown descendants sorts by recursive bytes both ways', () {
    final rows = listStoryFolders(entries);
    final story = rows.singleWhere((s) => s.path == '/2024/Story/');
    final sibling = rows.singleWhere((s) => s.path == '/2024/Story B/');
    expect(story.size, 110100000);
    expect(story.mtime, DateTime.utc(2026, 1, 3));
    expect(sibling.size, 20000000);
    for (final direction in SortDirection.values) {
      final sorted = sortStoryFolders(
        rows,
        field: VaultSortField.size,
        direction: direction,
      );
      expect(
        sorted.indexOf(story) < sorted.indexOf(sibling),
        direction == SortDirection.descending,
      );
    }
  });

  test('recognizes edition folders and protected titles', () {
    for (final title in [
      'Seeds (English Upscale)',
      'Hanzawa (Scan)',
      'Doraemon (CBZ)',
      '[CBZ] One Piece',
      '2024',
      '86',
      'Act-Age',
      'Truyện Kiều',
      'Book of Life',
      '2020-2024',
    ]) {
      expect(
        extractStoryFolder('/Truyện/$title/01.cbz')?.path,
        '/Truyện/$title/',
        reason: title,
      );
    }
    const root = '/Manga/Seeds of Anxiety (English Upscale)/';
    for (final child in [
      'CBZ - Upscale',
      'Seeds of Anxiety CBZ Deluxe',
      'EPUB (Kindle)',
      'Seeds of Anxiety (Kindle)',
      '[CBZ] Seeds of Anxiety',
      '01-10',
      '001',
      'Bản đẹp',
      'Chương 01/Tập 2',
      'Phần 3/CBZ',
    ]) {
      expect(
        extractStoryFolder('$root$child/01.cbz')?.path,
        root,
        reason: child,
      );
    }
  });

  test(
    'formats include deep descendants while covers stay local to their story',
    () {
      final meta = computeStoryCovers(entries, listStoryFolders(entries));
      expect(meta['/2024/Story/']!.formats, ['cbz', 'epub']);
      expect(meta['/2024/Story/']!.coverMessageId, 1);
      expect(meta['/2024/']?.coverMessageId, isNull);
    },
  );

  group('flat main-story grouping', () {
    test('collapses Abc > Abc (MOBI) + Abc (CBZ) into single main story', () {
      final rootAll = [
        file(1, '/Abc/Abc (MOBI)/01.mobi', 100),
        file(2, '/Abc/Abc (CBZ)/01.cbz', 200),
      ];
      final rootStories = listStoryFolders(rootAll);
      expect(rootStories.map((s) => s.path), ['/Abc/']);
      expect(rootStories.single.totalFiles, 2);
      expect(rootStories.single.folderCount, 2);
      expect(computeStoryCovers(rootAll, rootStories)['/Abc/']!.formats, [
        'cbz',
        'mobi',
      ]);

      final nestedAll = [
        file(1, '/Truyện/Abc/Abc (MOBI)/01.mobi', 100),
        file(2, '/Truyện/Abc/Abc (CBZ)/01.cbz', 200),
      ];
      final nestedStories = listStoryFolders(nestedAll);
      expect(nestedStories.map((s) => s.path), ['/Truyện/Abc/']);
    });

    test('handles parent metadata, subtitles, numeric prefixes, and suffixes', () {
      final all = [
        file(1, '/Truyện/Abc - Full/Abc (MOBI)/01.mobi', 100),
        file(2, '/Truyện/Abc - Full/Abc (CBZ)/01.cbz', 200),
        file(3, '/Truyện/Abc - Full/Abc (CBZ)/cover.jpg', 50),
        file(4, '/Truyện/One Piece - Đảo Hải Tặc/One Piece (MOBI)/01.mobi', 100),
        file(5, '/Truyện/One Piece - Đảo Hải Tặc/One Piece (CBZ)/01.cbz', 200),
        file(6, '/Truyện/01. Doraemon/Doraemon (MOBI)/01.mobi', 100),
        file(7, '/Truyện/Conan/Thám Tử Lừng Danh Conan (MOBI)/01.mobi', 100),
      ];
      final stories = listStoryFolders(all);
      expect(stories.map((s) => s.path).toSet(), {
        '/Truyện/Abc - Full/',
        '/Truyện/One Piece - Đảo Hải Tặc/',
        '/Truyện/01. Doraemon/',
        '/Truyện/Conan/',
      });
      final covers = computeStoryCovers(all, stories);
      expect(covers['/Truyện/Abc - Full/']!.coverMessageId, 3);
      expect(covers['/Truyện/Abc - Full/']!.formats, ['cbz', 'mobi']);
    });

    test('handles format prefixes, 1-char titles, and extra story subfolders', () {
      final all = [
        file(1, '/Truyện/Abc/MOBI - Abc/01.mobi', 100),
        file(2, '/Truyện/Abc/CBZ - Abc/01.cbz', 200),
        file(3, '/Truyện/Abc/Ngoại truyện/01.cbz', 100),
        file(4, '/Truyện/Abc/Artbook/01.cbz', 100),
        file(5, '/Truyện/Abc/Arc 1/01.cbz', 100),
        file(6, '/Truyện/Abc/01 - Khởi đầu/01.cbz', 100),
        file(7, '/Truyện/X/X (MOBI)/01.mobi', 100),
        file(8, '/Truyện/X/X (CBZ)/01.cbz', 200),
      ];
      final stories = listStoryFolders(all);
      expect(stories.map((s) => s.path).toSet(), {
        '/Truyện/Abc/',
        '/Truyện/X/',
      });
      expect(stories.singleWhere((s) => s.path == '/Truyện/Abc/').totalFiles, 6);
      expect(stories.singleWhere((s) => s.path == '/Truyện/X/').totalFiles, 2);
    });

    test('collapses sibling format editions under alias parent folder', () {
      final all = [
        file(1, '/Truyện/7 Viên Ngọc Rồng/Dragon Ball (MOBI)/01.mobi', 100),
        file(2, '/Truyện/7 Viên Ngọc Rồng/Dragon Ball (CBZ)/01.cbz', 200),
      ];
      final stories = listStoryFolders(all);
      expect(stories.map((s) => s.path), ['/Truyện/7 Viên Ngọc Rồng/']);
      expect(stories.single.totalFiles, 2);
      expect(stories.single.size, 300);
      expect(
        computeStoryCovers(all, stories)['/Truyện/7 Viên Ngọc Rồng/']!.formats,
        ['cbz', 'mobi'],
      );
    });

    test('does not collapse category folders or unrelated story titles', () {
      final all = [
        file(1, '/Truyện/Naruto (MOBI)/01.mobi', 100),
        file(2, '/Truyện/Naruto (CBZ)/01.cbz', 200),
        file(3, '/Truyện/One Piece (CBZ)/01.cbz', 300),
        file(4, '/Truyện/Truyện Kiều (CBZ)/01.cbz', 400),
        file(5, '/Truyện/Doraemon (CBZ)/01.cbz', 500),
      ];
      final stories = listStoryFolders(all);
      expect(stories.map((s) => s.path).toSet(), {
        '/Truyện/Naruto (MOBI)/',
        '/Truyện/Naruto (CBZ)/',
        '/Truyện/One Piece (CBZ)/',
        '/Truyện/Truyện Kiều (CBZ)/',
        '/Truyện/Doraemon (CBZ)/',
      });
    });

    test('does not treat standalone year or numeric titles as chapter folders', () {
      expect(extractStoryFolder('/Truyện/2020-2024/01.cbz')?.path, '/Truyện/2020-2024/');
      expect(extractStoryFolder('/Truyện/86/01.cbz')?.path, '/Truyện/86/');
      expect(extractStoryFolder('/Truyện/2024/01.cbz')?.path, '/Truyện/2024/');
    });
  });
}
