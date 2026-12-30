import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/vault_tree.dart';
import 'package:televault/providers/vault_provider.dart';
import 'package:televault/services/index_db.dart';

import 'helpers/test_db.dart';

class _UnreadableFolderDb extends Fake implements IndexDb {
  _UnreadableFolderDb(this.db);
  final IndexDb db;

  @override
  Future<List<VaultEntry>> getAll() => db.getAll();

  @override
  Future<String?> getLastVaultFolder(int chatId) async {
    throw Exception('Cannot read saved folder');
  }
}

void main() {
  late IndexDb db;
  late VaultProvider p;
  late String dbPath;

  setUp(() async {
    sqfliteFfiInit();
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    await db.upsert(VaultEntry(messageId: 1, path: '/docs/a.pdf', size: 1,
        sha256: 'h', mtime: DateTime.utc(2026)));
    await db.upsert(VaultEntry(messageId: 2, path: '/b.txt', size: 1,
        sha256: 'h2', mtime: DateTime.utc(2026)));
    p = VaultProvider(db, activeChatId: -100);
    await p.refresh();
  });

  tearDown(() async {
    await db.close();
    await deleteTestDb(dbPath);
  });

  Future<void> restart() async {
    p.dispose();
    await db.close();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    p = VaultProvider(db, activeChatId: -100);
    await p.refresh();
  }

  test('reopens a nested folder with its listing and remembers going up', () async {
    await db.upsert(VaultEntry(messageId: 3, path: '/docs/sub/c.txt', size: 1,
        sha256: 'h3', mtime: DateTime.utc(2026)));
    await p.openFolder('docs');
    await p.openFolder('sub');
    await restart();
    expect(p.breadcrumbs, ['/', 'docs', 'sub']);
    expect(p.listing.files.single.name, 'c.txt');
    await p.goUp();
    await restart();
    expect(p.currentFolder, '/docs/');
    await p.goUp();
    await restart();
    expect(p.currentFolder, '/');
  });

  test('direct navigation is saved per chat and ignores missing folders', () async {
    await p.goTo('/docs/');
    final other = VaultProvider(db, activeChatId: -200);
    await other.refresh();
    expect(other.currentFolder, '/');
    other.dispose();
    await restart();
    expect(p.currentFolder, '/docs/');
    await p.goTo('/gone/');
    await restart();
    expect(p.currentFolder, '/');
  });

  test('unreadable folder preference still shows root entries', () async {
    final provider = VaultProvider(_UnreadableFolderDb(db), activeChatId: -100);
    addTearDown(provider.dispose);
    await provider.refresh();
    expect(provider.currentFolder, '/');
    expect(provider.listing.files.single.name, 'b.txt');
  });

  test('visiting trash preserves the last My Vault folder', () async {
    await p.goTo('/docs/');
    await p.goTo('/Rác/');
    await restart();
    expect(p.currentFolder, '/docs/');
  });

  test('starts at root with folders and files', () {
    expect(p.currentFolder, '/');
    expect(p.listing.folders, ['docs']);
    expect(p.listing.files.single.name, 'b.txt');
  });

  test('openFolder navigates down, goUp navigates up', () async {
    await p.openFolder('docs');
    expect(p.currentFolder, '/docs/');
    expect(p.listing.files.single.name, 'a.pdf');
    await p.goUp();
    expect(p.currentFolder, '/');
  });

  test('breadcrumbs derived from currentFolder', () async {
    await p.openFolder('docs');
    expect(p.breadcrumbs, ['/', 'docs']);
  });

  test('goTo jumps directly to folder path', () async {
    await p.goTo('/docs/');
    expect(p.currentFolder, '/docs/');
    expect(p.listing.files.single.name, 'a.pdf');
  });

  test('toggleFolderExpanded shows nested files in treeRows', () async {
    expect(p.treeRows.whereType<VaultTreeFileRow>().length, 1);
    p.toggleFolderExpanded('/docs/');
    final names = p.treeRows.whereType<VaultTreeFileRow>().map((r) => r.entry.name).toList();
    expect(names.length, 2);
    expect(names, contains('a.pdf'));
  });

  test('refresh safely ignores notifyListeners when disposed mid-flight', () async {
    final provider = VaultProvider(db);
    final refreshFut = provider.refresh();
    provider.dispose();
    await expectLater(refreshFut, completes);
  });

  test('switchVault swaps active IndexDb, resets navigation state, and refreshes entries', () async {
    final db2Path = nextTestDbPath();
    final db2 = await IndexDb.open(databaseFactoryFfi, db2Path);
    try {
      await db2.upsert(VaultEntry(
        messageId: 10,
        path: '/comics/one-piece.cbz',
        size: 42,
        sha256: 'c1',
        mtime: DateTime.utc(2026, 12, 29),
      ));

      await p.openFolder('docs');
      p.toggleFolderExpanded('/docs/');
      p.setScope(BrowseScope.files);

      await p.switchVault(db2, chatId: -200, title: 'Comics Vault');

      expect(p.activeChatId, -200);
      expect(p.activeVaultTitle, 'Comics Vault');
      expect(p.currentFolder, '/');
      expect(p.scope, BrowseScope.folders);
      expect(p.expandedFolders, isEmpty);
      expect(p.listing.folders, ['comics']);
      expect(p.listing.files, isEmpty);
    } finally {
      await db2.close();
      await deleteTestDb(db2Path);
    }
  });

  test('stale refresh from previous vault cannot overwrite entries after switchVault', () async {
    final db2Path = nextTestDbPath();
    final db2 = await IndexDb.open(databaseFactoryFfi, db2Path);
    try {
      await db2.upsert(VaultEntry(
        messageId: 99,
        path: '/new-vault/chapter1.cbz',
        size: 128,
        sha256: 'nv1',
        mtime: DateTime.utc(2026, 12, 29),
      ));

      final staleRefresh = p.refresh();
      await p.switchVault(db2, chatId: -300, title: 'New Vault');
      await staleRefresh;

      expect(p.activeChatId, -300);
      expect(p.listing.folders, ['new-vault']);
      expect(p.allEntries.map((e) => e.messageId), [99]);
    } finally {
      await db2.close();
      await deleteTestDb(db2Path);
    }
  });

  test('setSyncing updates syncing state and switchVault resets it', () async {
    final db2Path = nextTestDbPath();
    final db2 = await IndexDb.open(databaseFactoryFfi, db2Path);
    try {
      p.setSyncing(true, scanned: 42, error: 'temp');
      expect(p.syncing, isTrue);
      expect(p.scannedCount, 42);
      expect(p.syncError, 'temp');

      p.setSyncing(false);
      expect(p.syncing, isFalse);
      expect(p.scannedCount, 0);
      expect(p.syncError, isNull);

      p.setSyncing(true, scanned: 7, error: 'err');
      await p.switchVault(db2, chatId: -400, title: 'Ebook sách');
      expect(p.syncing, isFalse);
      expect(p.scannedCount, 0);
      expect(p.syncError, isNull);
    } finally {
      await db2.close();
      await deleteTestDb(db2Path);
    }
  });
}
