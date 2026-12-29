import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/vault_tree.dart';
import 'package:televault/utils/cover_picker.dart';

VaultEntry _file(
  int id,
  String path, {
  int size = 1024,
  String? localPath,
  List<VaultFilePart>? parts,
}) =>
    VaultEntry(
      messageId: id,
      path: path,
      size: size,
      sha256: 's$id',
      mtime: DateTime.utc(2026, 12, 29),
      localPath: localPath,
      parts: parts,
    );

void main() {
  test('isCoverImageFile excludes hidden and macOS metadata files', () {
    expect(isCoverImageFile('cover.jpg'), isTrue);
    expect(isCoverImageFile('poster.WEBP'), isTrue);
    expect(isCoverImageFile('._cover.jpg'), isFalse);
    expect(isCoverImageFile('.DS_Store'), isFalse);
    expect(isCoverImageFile('vol1.cbz'), isFalse);
  });

  test('sortVolumeFormats orders by Desktop priority and caps at maxCount', () {
    expect(
      sortVolumeFormats(['epub', 'pdf', 'cbz', 'mobi', 'zip'], maxCount: 3),
      ['cbz', 'mobi', 'pdf'],
    );
    expect(extractVolumeFormat('One Piece 01.CBZ'), 'cbz');
    expect(extractVolumeFormat('notes.txt'), isNull);
  });

  test('pickFolderCoverAndFormats prefers exact stem, then wrapper subfolder, and ignores unrelated nested folders', () {
    final entries = [
      _file(1, '/Manga/002.jpg'),
      _file(2, '/Manga/001.jpg'),
      _file(3, '/Manga/cover.png', localPath: '/cache/cover.png'),
      _file(4, '/Manga/UnrelatedSeries/cover.jpg'),
      _file(5, '/Manga/CBZ/vol1.cbz'),
      _file(6, '/Manga/MOBI/vol1.mobi'),
      _file(7, '/Manga/PDF/vol1.pdf'),
      _file(8, '/Manga/EPUB/vol1.epub'),
    ];
    final meta = pickFolderCoverAndFormats(entries, '/Manga/');
    expect(meta, isNotNull);
    expect(meta!.coverMessageId, 3);
    expect(meta.coverLocalPath, '/cache/cover.png');
    expect(meta.formats, ['cbz', 'mobi', 'pdf']);

    // Category folder with only an unrelated child series must NOT hijack its cover.
    final categoryEntries = [
      _file(10, '/Category/One Piece/cover.jpg'),
    ];
    expect(pickFolderCoverAndFormats(categoryEntries, '/Category/'), isNull);
  });

  test('isEligibleCoverEntry rejects >20MB, multipart, 0-byte, and archived versions', () {
    expect(isEligibleCoverEntry(_file(1, '/A/cover.jpg', size: kMaxCoverSourceBytes)), isTrue);
    expect(isEligibleCoverEntry(_file(2, '/A/cover.jpg', size: kMaxCoverSourceBytes + 1)), isFalse);
    expect(isEligibleCoverEntry(_file(3, '/A/cover.jpg', size: 0)), isFalse);
    expect(
      isEligibleCoverEntry(_file(4, '/A/cover.jpg', parts: [
        const VaultFilePart(messageId: 4, offset: 0, size: 100),
        const VaultFilePart(messageId: 5, offset: 100, size: 100),
      ])),
      isFalse,
    );
    expect(
      isEligibleCoverEntry(_file(6, '/.televault-versions/v1/local/deleted/1-a/A/cover.jpg')),
      isFalse,
    );
  });

  test('computeSubfolderCovers and computeStoryCovers find wrapper covers', () {
    final all = [
      _file(1, '/Naruto/CBZ/002.jpg'),
      _file(2, '/Naruto/CBZ/001.jpg'),
      _file(3, '/Naruto/CBZ/vol1.cbz'),
      _file(4, '/Rác/deleted.jpg'),
      _file(5, '/.televault-versions/v1/gdrive/changed/1-x/Naruto/cover.jpg'),
    ];
    final sub = computeSubfolderCovers(all, '/');
    expect(sub.keys, ['Naruto']);
    expect(sub['Naruto']!.coverMessageId, 2);
    expect(sub['Naruto']!.formats, ['cbz']);

    final stories = listStoryFolders(all);
    final sc = computeStoryCovers(all, stories);
    expect(sc['/Naruto/']!.coverMessageId, 2);
  });

  test('collectVaultCoverTargets gathers nested folders deterministically, skips trash/versions, and dedups messageId', () {
    final all = [
      _file(1, '/Manga/One Piece/cover.jpg'),
      _file(2, '/Manga/One Piece/ch1.cbz'),
      _file(3, '/Books/Dune/poster.png'),
      _file(4, '/Rác/deleted/cover.jpg'),
      _file(5, '/.televault-versions/v1/local/deleted/1-x/Books/cover.jpg'),
      _file(6, '/Comics/Batman/CBZ/001.jpg'),
      _file(7, '/Comics/Batman/CBZ/vol1.cbz'),
    ];
    final targets = collectVaultCoverTargets(all);
    expect(targets.map((t) => t.folderPath).toList(), [
      '/Books/Dune/',
      '/Comics/Batman/',
      '/Manga/One Piece/',
    ]);
    expect(targets.map((t) => t.messageId).toList(), [3, 6, 1]);
  });
}
