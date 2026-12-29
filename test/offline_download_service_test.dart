import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/reading_progress.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/offline_download_service.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/transfer_service.dart';
import 'package:televault/services/vault_service.dart';
import 'package:televault/utils/file_viewer_kind.dart';

import 'helpers/scripted_td.dart';
import 'helpers/test_db.dart';

String _sha256OfBytes(List<int> bytes) => sha256.convert(bytes).toString();

class _DownloadScriptedTd extends ScriptedTd {
  final Map<int, ({int fileId, File remoteFile})> downloads = {};

  void registerDownload({
    required int messageId,
    required int fileId,
    required File remoteFile,
  }) {
    downloads[messageId] = (fileId: fileId, remoteFile: remoteFile);
  }

  @override
  Future<Map<String, dynamic>> send(Map<String, dynamic> request) async {
    sent.add(request);
    final type = request['@type'] as String;
    if (type == 'getMessage') {
      final messageId = request['message_id'] as int;
      final spec = downloads[messageId];
      if (spec != null) {
        final size = spec.remoteFile.lengthSync();
        return {
          '@type': 'message',
          'id': messageId,
          'content': {
            '@type': 'messageDocument',
            'document': {
              '@type': 'document',
              'document': {
                '@type': 'file',
                'id': spec.fileId,
                'size': size,
              },
            },
          },
        };
      }
    } else if (type == 'getFile') {
      final fileId = request['file_id'] as int;
      for (final spec in downloads.values) {
        if (spec.fileId == fileId) {
          final size = spec.remoteFile.lengthSync();
          return {
            '@type': 'file',
            'id': fileId,
            'size': size,
            'local': {
              '@type': 'localFile',
              'path': '',
              'is_downloading_completed': false,
              'downloaded_size': 0,
            },
          };
        }
      }
    } else if (type == 'downloadFile') {
      final fileId = request['file_id'] as int;
      for (final spec in downloads.values) {
        if (spec.fileId == fileId) {
          final size = spec.remoteFile.lengthSync();
          Future.microtask(() {
            updateCtrl.add({
              '@type': 'updateFile',
              'file': {
                '@type': 'file',
                'id': fileId,
                'size': size,
                'local': {
                  '@type': 'localFile',
                  'path': spec.remoteFile.path,
                  'is_downloading_completed': true,
                  'downloaded_size': size,
                },
              },
            });
          });
          return {'@type': 'file', 'id': fileId};
        }
      }
    }
    return {'@type': 'ok'};
  }
}

void main() {
  late _DownloadScriptedTd td;
  late IndexDb db;
  late String dbPath;
  late VaultService vault;
  late Directory tempDir;
  late Directory cacheDir;
  late Directory offlineDir;
  late OfflineDownloadService service;

  setUp(() async {
    sqfliteFfiInit();
    td = _DownloadScriptedTd();
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    vault = VaultService(
      td: td,
      db: db,
      channel: ChannelService(td, db),
      queue: TransferQueue(maxConcurrent: 2, baseBackoff: Duration.zero),
      chatId: -100,
    );
    tempDir = Directory.systemTemp.createTempSync('televault_offline_test_');
    cacheDir = Directory(p.join(tempDir.path, 'td_cache'))..createSync();
    offlineDir = Directory(p.join(tempDir.path, 'offline_root'))..createSync();
    service = OfflineDownloadService(
      accountDb: db,
      offlineRootDir: offlineDir.path,
    );
  });

  tearDown(() async {
    await db.close();
    await deleteTestDb(dbPath);
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  test('pinEntryOffline copies/links cached file without re-downloading and survives cache deletion', () async {
    const content = 'offline comic bytes';
    final bytes = content.codeUnits;
    final sha = _sha256OfBytes(bytes);
    final cachedFile = File(p.join(cacheDir.path, 'chapter1.cbz'))
      ..writeAsBytesSync(bytes);

    final entry = VaultEntry(
      messageId: 42,
      path: '/Comics/chapter:1?.cbz',
      size: bytes.length,
      sha256: sha,
      mtime: DateTime.utc(2026),
      localPath: cachedFile.path,
    );
    await db.upsert(entry);

    final record = await service.pinEntryOffline(
      vault: vault,
      chatId: -100,
      vaultTitle: 'My Vault',
      entry: entry,
    );

    expect(
      td.sent.where((r) => r['@type'] == 'downloadFile'),
      isEmpty,
      reason: 'Already cached file must not trigger TDLib download',
    );
    expect(p.dirname(record.offlinePath), p.join(offlineDir.path, '-100'));
    expect(p.basename(record.offlinePath), startsWith('42_'));
    expect(record.kind, ViewerKind.comic);
    expect(record.size, bytes.length);
    expect(record.sha256, sha);
    expect(service.isPinned(-100, 42), isTrue);
    expect(service.totalBytes, bytes.length);
    expect(service.items.single.file.messageId, 42);

    // Delete original TDLib cache file; offline copy must survive intact.
    cachedFile.deleteSync();
    expect(cachedFile.existsSync(), isFalse);
    expect(File(record.offlinePath).existsSync(), isTrue);
    expect(File(record.offlinePath).readAsStringSync(), content);
    expect(
      await service.resolveExistingOfflinePath(-100, 42),
      record.offlinePath,
    );
  });

  test('pinEntryOffline downloads uncached entry via vault.enqueueDownload and persists record', () async {
    const content = 'downloaded ebook data';
    final bytes = content.codeUnits;
    final sha = _sha256OfBytes(bytes);
    final remoteFile = File(p.join(cacheDir.path, 'book.epub'))
      ..writeAsBytesSync(bytes);

    final entry = VaultEntry(
      messageId: 77,
      path: '/Books/book.epub',
      size: bytes.length,
      sha256: sha,
      mtime: DateTime.utc(2026),
    );
    await db.upsert(entry);

    td.registerDownload(messageId: 77, fileId: 700, remoteFile: remoteFile);

    final record = await service.pinEntryOffline(
      vault: vault,
      chatId: -100,
      vaultTitle: 'Books Vault',
      entry: entry,
    );

    expect(td.sent.where((r) => r['@type'] == 'downloadFile').length, 1);
    expect(record.kind, ViewerKind.ebook);
    expect(File(record.offlinePath).existsSync(), isTrue);
    expect(File(record.offlinePath).readAsStringSync(), content);
    expect(await db.getOfflineFile(-100, 77), isNotNull);
    expect(service.isPinned(-100, 77), isTrue);
  });

  test('orphaned physical file is pruned by resolveExistingOfflinePath and refresh while keeping reading_progress', () async {
    final bytes = 'pdf payload'.codeUnits;
    final cachedFile = File(p.join(cacheDir.path, 'doc.pdf'))
      ..writeAsBytesSync(bytes);
    final entry = VaultEntry(
      messageId: 99,
      path: '/Docs/doc.pdf',
      size: bytes.length,
      sha256: _sha256OfBytes(bytes),
      mtime: DateTime.utc(2026),
      localPath: cachedFile.path,
    );
    await db.upsert(entry);

    final record = await service.pinEntryOffline(
      vault: vault,
      chatId: -100,
      vaultTitle: 'Docs Vault',
      entry: entry,
    );

    final progress = ReadingProgress(
      chatId: -100,
      messageId: 99,
      kind: ViewerKind.pdf,
      positionInt: 4,
      secondaryInt: 0,
      totalInt: 12,
      progressFraction: 5 / 12,
      updatedAt: DateTime.utc(2026, 12, 29),
    );
    await db.upsertReadingProgress(progress);

    // Manually delete physical offline copy.
    File(record.offlinePath).deleteSync();

    // resolveExistingOfflinePath prunes DB row & returns null.
    final resolved = await service.resolveExistingOfflinePath(-100, 99);
    expect(resolved, isNull);
    expect(await db.getOfflineFile(-100, 99), isNull);
    expect(service.isPinned(-100, 99), isFalse);
    expect(service.items, isEmpty);
    expect(service.totalBytes, 0);

    // Reading progress must remain intact.
    final keptProgress = await db.getReadingProgress(-100, 99);
    expect(keptProgress, isNotNull);
    expect(keptProgress!.positionInt, 4);
    expect(keptProgress.totalInt, 12);

    // Also verify refresh() directly prunes an orphaned record.
    await db.upsertOfflineFile(record);
    await service.refresh();
    expect(await db.getOfflineFile(-100, 99), isNull);
    expect(await db.getReadingProgress(-100, 99), isNotNull);
  });

  test('removeOfflineCopy deletes local file and DB row without deleting Telegram message', () async {
    final bytes = 'video bytes'.codeUnits;
    final cachedFile = File(p.join(cacheDir.path, 'clip.mp4'))
      ..writeAsBytesSync(bytes);
    final entry = VaultEntry(
      messageId: 123,
      path: '/Videos/clip.mp4',
      size: bytes.length,
      sha256: _sha256OfBytes(bytes),
      mtime: DateTime.utc(2026),
      localPath: cachedFile.path,
    );
    await db.upsert(entry);

    final record = await service.pinEntryOffline(
      vault: vault,
      chatId: -100,
      vaultTitle: 'Media Vault',
      entry: entry,
    );
    expect(File(record.offlinePath).existsSync(), isTrue);

    await service.removeOfflineCopy(-100, 123);

    expect(File(record.offlinePath).existsSync(), isFalse);
    expect(await db.getOfflineFile(-100, 123), isNull);
    expect(service.isPinned(-100, 123), isFalse);
    expect(
      td.sent.where((r) => r['@type'] == 'deleteMessages'),
      isEmpty,
      reason: 'Removing local offline copy must never delete Telegram messages',
    );
  });

  test('pinFolderOffline pins cached and uncached entries in folder and reports counts', () async {
    final bytesA = 'chapter a'.codeUnits;
    final bytesB = 'chapter b'.codeUnits;
    final cachedA = File(p.join(cacheDir.path, 'a.cbz'))
      ..writeAsBytesSync(bytesA);
    final remoteB = File(p.join(cacheDir.path, 'b.cbz'))
      ..writeAsBytesSync(bytesB);

    final entryA = VaultEntry(
      messageId: 201,
      path: '/Series/a.cbz',
      size: bytesA.length,
      sha256: _sha256OfBytes(bytesA),
      mtime: DateTime.utc(2026),
      localPath: cachedA.path,
    );
    final entryB = VaultEntry(
      messageId: 202,
      path: '/Series/b.cbz',
      size: bytesB.length,
      sha256: _sha256OfBytes(bytesB),
      mtime: DateTime.utc(2026),
    );
    final marker = VaultEntry.dirMarker(messageId: 200, path: '/Series/');

    await db.upsert(marker);
    await db.upsert(entryA);
    await db.upsert(entryB);

    td.registerDownload(messageId: 202, fileId: 902, remoteFile: remoteB);

    final res = await service.pinFolderOffline(
      vault: vault,
      chatId: -100,
      vaultTitle: 'Manga',
      folderPrefix: '/Series/',
    );

    expect(res.pinned, 2);
    expect(res.failed, 0);
    expect(res.cancelled, 0);
    expect(service.isPinned(-100, 201), isTrue);
    expect(service.isPinned(-100, 202), isTrue);
    expect(service.totalBytes, bytesA.length + bytesB.length);
  });

  test('clearAllOfflineCopies removes all offline files and rows while keeping reading_progress', () async {
    final bytes = 'notes'.codeUnits;
    final cachedFile = File(p.join(cacheDir.path, 'notes.txt'))
      ..writeAsBytesSync(bytes);
    final entry = VaultEntry(
      messageId: 301,
      path: '/Docs/notes.txt',
      size: bytes.length,
      sha256: _sha256OfBytes(bytes),
      mtime: DateTime.utc(2026),
      localPath: cachedFile.path,
    );
    await db.upsert(entry);

    final record = await service.pinEntryOffline(
      vault: vault,
      chatId: -100,
      vaultTitle: 'Docs',
      entry: entry,
    );
    await db.upsertReadingProgress(
      ReadingProgress(
        chatId: -100,
        messageId: 301,
        kind: ViewerKind.text,
        positionInt: 10,
        secondaryInt: 0,
        totalInt: 20,
        progressFraction: 0.5,
        updatedAt: DateTime.utc(2026, 12, 29),
      ),
    );

    await service.clearAllOfflineCopies();

    expect(File(record.offlinePath).existsSync(), isFalse);
    expect(service.items, isEmpty);
    expect(service.totalBytes, 0);
    expect(await db.getOfflineFile(-100, 301), isNull);
    expect(await db.getReadingProgress(-100, 301), isNotNull);
  });

  test('renameOfflineDisplayName updates only local displayName without touching Telegram or disk path', () async {
    final bytes = [10, 20, 30];
    final cached = File(p.join(cacheDir.path, 'orig_401.mp4'))
      ..writeAsBytesSync(bytes);
    final entry = VaultEntry(
      messageId: 401,
      path: '/Videos/IMG_20261229_9999.mp4',
      size: bytes.length,
      sha256: _sha256OfBytes(bytes),
      mtime: DateTime.utc(2026, 12, 29),
      localPath: cached.path,
    );
    await vault.db.upsert(entry);
    final record = await service.pinEntryOffline(
      vault: vault,
      chatId: -100,
      vaultTitle: 'My Vault',
      entry: entry,
    );
    final sentBefore = td.sent.length;

    await service.renameOfflineDisplayName(-100, 401, '  Du lịch Đà Lạt  ');
    expect(td.sent.length, sentBefore); // zero Telegram calls
    final updated = await db.getOfflineFile(-100, 401);
    expect(updated, isNotNull);
    expect(updated!.displayName, 'Du lịch Đà Lạt');
    expect(updated.offlinePath, record.offlinePath);
    expect(updated.vaultPath, '/Videos/IMG_20261229_9999.mp4');
    expect(File(updated.offlinePath).existsSync(), isTrue);

    await expectLater(
      service.renameOfflineDisplayName(-100, 401, '   '),
      throwsArgumentError,
    );
  });
}
