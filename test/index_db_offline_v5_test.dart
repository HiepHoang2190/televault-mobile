import 'package:flutter_test/flutter_test.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/offline_file_record.dart';
import 'package:televault/models/reading_progress.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/utils/file_viewer_kind.dart';

import 'helpers/test_db.dart';

void main() {
  late String dbPath;

  setUp(() {
    sqfliteFfiInit();
    dbPath = nextTestDbPath();
  });

  tearDown(() async {
    await deleteTestDb(dbPath);
  });

  test('migrates v4 database to v5 without losing existing files', () async {
    final rawV4 = await databaseFactoryFfi.openDatabase(
      dbPath,
      options: OpenDatabaseOptions(
        version: 4,
        onCreate: (db, _) async {
          await db.execute('''
            CREATE TABLE files(
              message_id INTEGER PRIMARY KEY,
              path TEXT NOT NULL,
              size INTEGER NOT NULL,
              sha256 TEXT NOT NULL,
              mtime TEXT NOT NULL,
              local_path TEXT,
              last_used TEXT,
              td_file_id INTEGER,
              parts TEXT
            )''');
          await db.execute('''
            CREATE TABLE file_tags(
              message_id INTEGER NOT NULL,
              tag TEXT NOT NULL,
              PRIMARY KEY(message_id, tag)
            )''');
          await db.execute('''
            CREATE TABLE folder_tags(
              folder_path TEXT NOT NULL,
              tag TEXT NOT NULL,
              PRIMARY KEY(folder_path, tag)
            )''');
          await db.execute('''
            CREATE TABLE journal(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              op TEXT NOT NULL,
              args TEXT NOT NULL
            )''');
          await db.execute(
            'CREATE TABLE kv(key TEXT PRIMARY KEY, value TEXT NOT NULL)',
          );
          await db.execute('''
            CREATE TABLE transfers(
              id INTEGER PRIMARY KEY AUTOINCREMENT,
              kind TEXT NOT NULL,
              label TEXT NOT NULL,
              status TEXT NOT NULL DEFAULT 'queued',
              local_path TEXT,
              dest_path TEXT,
              message_id INTEGER,
              size INTEGER NOT NULL DEFAULT 0,
              error TEXT,
              created_at TEXT NOT NULL
            )''');
          await db.insert('files', {
            'message_id': 42,
            'path': '/Books/Dune.epub',
            'size': 2048,
            'sha256': 'abc',
            'mtime': DateTime.utc(2026, 1, 1).toIso8601String(),
          });
        },
      ),
    );
    await rawV4.close();

    final db = await IndexDb.open(databaseFactoryFfi, dbPath);
    try {
      final entries = await db.getAll();
      expect(entries.length, 1);
      expect(entries.single.messageId, 42);
      expect(entries.single.path, '/Books/Dune.epub');

      expect(await db.listOfflineFilesWithProgress(), isEmpty);
      expect(await db.totalOfflineBytes(), 0);
    } finally {
      await db.close();
    }
  });

  test(
    'upsertOfflineFile, upsertReadingProgress, listOfflineFilesWithProgress sorting, and removeOfflineFileRecord preserves progress',
    () async {
      final db = await IndexDb.open(databaseFactoryFfi, dbPath);
      try {
        final olderDownload = OfflineFileRecord(
          chatId: 100,
          messageId: 1,
          vaultTitle: 'Main Vault',
          vaultPath: '/Comics/Vol1.cbz',
          displayName: 'Vol1.cbz',
          offlinePath: '/offline/100_1.cbz',
          size: 1000,
          sha256: 'sha1',
          kind: ViewerKind.comic,
          downloadedAt: DateTime.utc(2026, 2, 1, 10),
        );
        final newerDownload = OfflineFileRecord(
          chatId: 100,
          messageId: 2,
          vaultTitle: 'Main Vault',
          vaultPath: '/Books/Novel.epub',
          displayName: 'Novel.epub',
          offlinePath: '/offline/100_2.epub',
          size: 2500,
          sha256: 'sha2',
          kind: ViewerKind.ebook,
          downloadedAt: DateTime.utc(2026, 2, 2, 10),
        );
        final encryptedVideo = OfflineFileRecord(
          chatId: -200,
          messageId: 3,
          vaultTitle: 'Shared Vault',
          vaultPath: '/Videos/clip.mp4.tvenc',
          displayName: 'clip.mp4.tvenc',
          offlinePath: '/offline/-200_3.mp4.tvenc',
          size: 5000,
          sha256: 'sha3',
          kind: ViewerKind.video,
          isEncrypted: true,
          downloadedAt: DateTime.utc(2026, 2, 1, 12),
        );

        await db.upsertOfflineFile(olderDownload);
        await db.upsertOfflineFile(newerDownload);
        await db.upsertOfflineFile(encryptedVideo);

        expect(await db.totalOfflineBytes(), 8500);
        expect(await db.getOfflineFile(100, 1), olderDownload);
        expect(await db.getOfflineFile(-200, 3), encryptedVideo);
        expect(await db.getOfflineFile(999, 999), isNull);

        // Give olderDownload the most recent reading progress so it sorts first.
        final vol1Progress = ReadingProgress.compute(
          chatId: 100,
          messageId: 1,
          kind: ViewerKind.comic,
          positionInt: 4,
          secondaryInt: 1,
          totalInt: 20,
          updatedAt: DateTime.utc(2026, 2, 3, 9),
        );
        final clipProgress = ReadingProgress.compute(
          chatId: -200,
          messageId: 3,
          kind: ViewerKind.video,
          positionInt: 30000,
          totalInt: 120000,
          updatedAt: DateTime.utc(2026, 2, 2, 8),
        );
        await db.upsertReadingProgress(vol1Progress);
        await db.upsertReadingProgress(clipProgress);

        // Expected order by COALESCE(rp.updated_at, of.downloaded_at) DESC:
        // 1. (100, 1) updatedAt 2026-02-03T09:00:00Z
        // 2. (100, 2) downloadedAt 2026-02-02T10:00:00Z (no progress)
        // 3. (-200, 3) updatedAt 2026-02-02T08:00:00Z
        final list = await db.listOfflineFilesWithProgress();
        expect(list.map((e) => e.file.messageId).toList(), [1, 2, 3]);
        expect(list[0].progress, vol1Progress);
        expect(list[1].progress, isNull);
        expect(list[2].progress, clipProgress);

        // Removing offline file record keeps reading_progress intact.
        await db.removeOfflineFileRecord(100, 1);
        expect(await db.getOfflineFile(100, 1), isNull);
        expect(await db.totalOfflineBytes(), 7500);
        expect(await db.getReadingProgress(100, 1), vol1Progress);
        final afterRemove = await db.listOfflineFilesWithProgress();
        expect(afterRemove.map((e) => e.file.messageId).toList(), [2, 3]);
      } finally {
        await db.close();
      }
    },
  );

  test(
    'deleting or evicting rows in files leaves offline_files and reading_progress untouched',
    () async {
      final db = await IndexDb.open(databaseFactoryFfi, dbPath);
      try {
        await db.upsert(
          VaultEntry(
            messageId: 77,
            path: '/Docs/Manual.pdf',
            size: 4096,
            sha256: 'pdfsha',
            mtime: DateTime.utc(2026, 3, 1),
            localPath: '/tmp/cache/Manual.pdf',
          ),
        );
        final offline = OfflineFileRecord(
          chatId: 555,
          messageId: 77,
          vaultTitle: 'Vault',
          vaultPath: '/Docs/Manual.pdf',
          displayName: 'Manual.pdf',
          offlinePath: '/offline/555_77.pdf',
          size: 4096,
          sha256: 'pdfsha',
          kind: ViewerKind.pdf,
          downloadedAt: DateTime.utc(2026, 3, 1, 1),
        );
        final progress = ReadingProgress.compute(
          chatId: 555,
          messageId: 77,
          kind: ViewerKind.pdf,
          positionInt: 9,
          totalInt: 30,
          updatedAt: DateTime.utc(2026, 3, 1, 2),
        );
        await db.upsertOfflineFile(offline);
        await db.upsertReadingProgress(progress);

        // Simulate cache eviction & vault rescan reconciliation.
        await db.setLocalPath(77, null);
        await db.reconcileToMessageIds({});
        expect(await db.getAll(), isEmpty);

        // Offline record and reading progress remain intact.
        expect(await db.getOfflineFile(555, 77), offline);
        expect(await db.getReadingProgress(555, 77), progress);
      } finally {
        await db.close();
      }
    },
  );

  test('reader preferences default and persist in kv', () async {
    final db = await IndexDb.open(databaseFactoryFfi, dbPath);
    try {
      expect(
        await db.getReaderPreferences(),
        const ReaderPreferences(
          fontSize: 16.0,
          theme: ReaderSurfaceTheme.system,
        ),
      );

      await db.setReaderPreferences(
        const ReaderPreferences(
          fontSize: 20.5,
          theme: ReaderSurfaceTheme.sepia,
        ),
      );
      expect(
        await db.getReaderPreferences(),
        const ReaderPreferences(
          fontSize: 20.5,
          theme: ReaderSurfaceTheme.sepia,
        ),
      );

      await db.setReaderPreferences(
        const ReaderPreferences(
          fontSize: 99.0,
          theme: ReaderSurfaceTheme.night,
        ),
      );
      expect(
        await db.getReaderPreferences(),
        const ReaderPreferences(
          fontSize: ReaderPreferences.maxFontSize,
          theme: ReaderSurfaceTheme.night,
        ),
      );
    } finally {
      await db.close();
    }
  });
}
