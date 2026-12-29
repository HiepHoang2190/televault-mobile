import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/vault_tree.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/vault_ops.dart';
import 'package:televault/utils/version_archive.dart';

import 'helpers/test_db.dart';

VaultEntry _entry(int id, String path, {int size = 100}) => VaultEntry(
      messageId: id,
      path: path,
      size: size,
      sha256: 'sha$id',
      mtime: DateTime.utc(2026, 12, 26),
    );

void main() {
  test('isArchivedVersionPath detects Desktop v2.2 archive paths', () {
    expect(
      isArchivedVersionPath(
        '/.televault-versions/v1/gdrive/changed/1735000000000-abc/Manga/One Piece.cbz',
      ),
      isTrue,
    );
    expect(isArchivedVersionPath('/.televault-versions'), isTrue);
    expect(isArchivedVersionPath('/.televault-versions/'), isTrue);
    expect(isArchivedVersionPath('/.televault-versions/v1/'), isTrue);
    expect(isArchivedVersionPath('/Manga/One Piece.cbz'), isFalse);
    expect(isArchivedVersionPath('/Rác/old.cbz'), isFalse);
  });

  test('vault_tree hides archived versions from folders, stories, files, and stats', () {
    final all = [
      _entry(1, '/Manga/One Piece.cbz', size: 100),
      _entry(
        2,
        '/.televault-versions/v1/gdrive/changed/1735000000000-abc/Manga/One Piece.cbz',
        size: 500,
      ),
      VaultEntry.dirMarker(messageId: 3, path: '/.televault-versions/'),
    ];

    final rootListing = listFolder(all, '/');
    expect(rootListing.folders, ['Manga']);
    expect(rootListing.files, isEmpty);

    final flatFiles = listFlatFiles(all);
    expect(flatFiles.files.map((e) => e.messageId), [1]);

    final stories = listStoryFolders(all);
    expect(stories.map((s) => s.path), ['/Manga/']);
    expect(stories.single.size, 100);

    final stats = computeSubfolderStats(all, '/');
    expect(stats.keys, ['Manga']);
    expect(stats['Manga']!.size, 100);

    expect(folderSize(all, '/'), 100);
  });

  test('IndexDb.search and allTags exclude archived versions', () async {
    sqfliteFfiInit();
    final dbPath = nextTestDbPath();
    final db = await IndexDb.open(databaseFactoryFfi, dbPath);
    try {
      await db.upsert(_entry(1, '/Manga/Naruto.cbz'));
      await db.upsert(_entry(
        2,
        '/.televault-versions/v1/local/deleted/1735000000000-def/Manga/Naruto.cbz',
      ));
      await db.setFolderTags('/Manga/', ['action']);
      await db.setFolderTags('/.televault-versions/', ['internal']);

      final results = await db.search(query: 'Naruto');
      expect(results.map((e) => e.messageId), [1]);

      final tags = await db.allTags();
      expect(tags, {'action': 1});
    } finally {
      await db.close();
      await deleteTestDb(dbPath);
    }
  });

  test('resolvePathConflicts ignores duplicate archived version paths', () {
    const archivePath =
        '/.televault-versions/v1/gdrive/changed/1735000000000-abc/Manga/One Piece.cbz';
    final fixes = resolvePathConflicts(
      [
        _entry(10, archivePath),
        _entry(11, archivePath),
        _entry(20, '/Manga/One Piece.cbz'),
        _entry(21, '/Manga/One Piece.cbz'),
      ],
      today: DateTime.utc(2026, 12, 29),
    );
    expect(fixes.length, 1);
    expect(fixes.single.entry.messageId, 20);
  });
}
