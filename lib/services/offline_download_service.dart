import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../models/offline_file_record.dart';
import '../models/vault_entry.dart';
import '../utils/file_viewer_kind.dart';
import 'file_export.dart';
import 'index_db.dart';
import 'transfer_service.dart';
import 'vault_service.dart';

/// Manages durable account-local offline copies of pinned vault files.
///
/// Offline files live under `<offlineRootDir>/<chatId>/<messageId>_<safeName>`
/// and are isolated from TDLib's auto-evicting cache. Removing an offline copy
/// never deletes the corresponding Telegram message or any `reading_progress`.
class OfflineDownloadService extends ChangeNotifier {
  final IndexDb _accountDb;
  final String _offlineRootDir;

  List<OfflineFileWithProgress> _items = const [];
  int _totalBytes = 0;
  Set<(int, int)> _pinnedKeys = const {};

  OfflineDownloadService({
    required IndexDb accountDb,
    required String offlineRootDir,
  }) : _accountDb = accountDb,
       _offlineRootDir = offlineRootDir;

  /// All currently available offline files joined with optional progress.
  List<OfflineFileWithProgress> get items => _items;

  /// Total byte size across all currently pinned offline files.
  int get totalBytes => _totalBytes;

  /// Whether `(chatId, messageId)` is currently known to be pinned offline.
  bool isPinned(int chatId, int messageId) =>
      _pinnedKeys.contains((chatId, messageId));

  /// Reloads offline records from DB, pruning orphaned rows whose physical file
  /// no longer exists while preserving `reading_progress`.
  Future<void> refresh() async {
    final records = await _accountDb.listOfflineFilesWithProgress();
    final valid = <OfflineFileWithProgress>[];
    var prunedAny = false;

    for (final item in records) {
      if (File(item.file.offlinePath).existsSync()) {
        valid.add(item);
      } else {
        await _accountDb.removeOfflineFileRecord(
          item.file.chatId,
          item.file.messageId,
        );
        prunedAny = true;
      }
    }

    _items = List.unmodifiable(valid);
    _pinnedKeys = {
      for (final item in valid) (item.file.chatId, item.file.messageId),
    };
    _totalBytes = prunedAny
        ? await _accountDb.totalOfflineBytes()
        : valid.fold<int>(0, (sum, item) => sum + item.file.size);
    notifyListeners();
  }

  /// Returns the local offline file path if it exists on disk.
  ///
  /// If the DB record exists but the physical file is missing, prunes the stale
  /// `offline_files` row (keeping `reading_progress`) and returns `null`.
  Future<String?> resolveExistingOfflinePath(int chatId, int messageId) async {
    final record = await _accountDb.getOfflineFile(chatId, messageId);
    if (record == null) return null;
    if (File(record.offlinePath).existsSync()) {
      return record.offlinePath;
    }
    await _accountDb.removeOfflineFileRecord(chatId, messageId);
    await refresh();
    return null;
  }

  /// Pins a single vault entry to durable offline storage.
  ///
  /// Reuses any existing local cache file without re-downloading; otherwise
  /// enqueues a download via [VaultService.enqueueDownload].
  Future<OfflineFileRecord> pinEntryOffline({
    required VaultService vault,
    required int chatId,
    required String vaultTitle,
    required VaultEntry entry,
    bool isEncrypted = false,
    String? displayNameOverride,
  }) async {
    var localPath = await vault.readLocalPath(entry.messageId);
    if (localPath == null || !File(localPath).existsSync()) {
      final (task, done) = vault.enqueueDownload(entry);
      await done;
      if (task.status == TransferStatus.cancelled) {
        throw StateError('Download cancelled for ${entry.name}');
      }
      localPath = await vault.readLocalPath(entry.messageId);
    }
    if (localPath == null || !File(localPath).existsSync()) {
      throw StateError('Unable to download ${entry.name}');
    }

    final record = await _materializeAndPersist(
      chatId: chatId,
      vaultTitle: vaultTitle,
      entry: entry,
      sourcePath: localPath,
      isEncrypted: isEncrypted,
      displayNameOverride: displayNameOverride,
    );
    await refresh();
    return record;
  }

  /// Pins every file inside [folderPrefix] (and its subfolders) offline.
  ///
  /// Uncached entries are enqueued upfront to match [exportVaultFolder]'s
  /// concurrent download queue behavior.
  Future<({int pinned, int failed, int cancelled})> pinFolderOffline({
    required VaultService vault,
    required int chatId,
    required String vaultTitle,
    required String folderPrefix,
  }) async {
    assert(folderPrefix.endsWith('/'));
    final files = filesInVaultFolder(await vault.db.getAll(), folderPrefix);
    if (files.isEmpty) {
      return (pinned: 0, failed: 0, cancelled: 0);
    }

    final jobs = <({
      VaultEntry entry,
      String? cachedPath,
      TransferTask? task,
      Future<void>? done,
    })>[];

    for (final entry in files) {
      final existing = await vault.readLocalPath(entry.messageId);
      if (existing != null && File(existing).existsSync()) {
        jobs.add((entry: entry, cachedPath: existing, task: null, done: null));
      } else {
        final (task, done) = vault.enqueueDownload(entry);
        // Prevent unhandled async error reports before awaiting in the loop.
        done.catchError((_) {});
        jobs.add((entry: entry, cachedPath: null, task: task, done: done));
      }
    }

    var pinned = 0;
    var failed = 0;
    var cancelled = 0;

    for (final job in jobs) {
      try {
        String? localPath = job.cachedPath;
        if (localPath == null) {
          final task = job.task!;
          await job.done!;
          if (task.status == TransferStatus.cancelled) {
            cancelled++;
            continue;
          }
          localPath = await vault.readLocalPath(job.entry.messageId);
        }
        if (localPath == null || !File(localPath).existsSync()) {
          throw StateError('Unable to download ${job.entry.name}');
        }
        await _materializeAndPersist(
          chatId: chatId,
          vaultTitle: vaultTitle,
          entry: job.entry,
          sourcePath: localPath,
        );
        pinned++;
      } catch (_) {
        failed++;
      }
    }

    await refresh();
    return (pinned: pinned, failed: failed, cancelled: cancelled);
  }

  /// Updates the local friendly display name for `(chatId, messageId)` without
  /// modifying the Telegram message, caption, or underlying file on disk.
  Future<void> renameOfflineDisplayName(
    int chatId,
    int messageId,
    String newDisplayName,
  ) async {
    final trimmed = newDisplayName.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError.value(
        newDisplayName,
        'newDisplayName',
        'Must not be empty',
      );
    }
    await _accountDb.renameOfflineDisplayName(chatId, messageId, trimmed);
    await refresh();
  }

  /// Removes the local offline copy and DB row for `(chatId, messageId)`.
  ///
  /// Preserves any saved `reading_progress` and never deletes Telegram messages.
  Future<void> removeOfflineCopy(int chatId, int messageId) async {
    final record = await _accountDb.getOfflineFile(chatId, messageId);
    if (record != null) {
      await _deleteFileIfExists(record.offlinePath);
    }
    await _accountDb.removeOfflineFileRecord(chatId, messageId);
    await refresh();
  }

  /// Removes all local offline copies and their DB rows for this account.
  ///
  /// Preserves any saved `reading_progress` and never deletes Telegram messages.
  Future<void> clearAllOfflineCopies() async {
    final records = await _accountDb.listOfflineFilesWithProgress();
    for (final item in records) {
      await _deleteFileIfExists(item.file.offlinePath);
      await _accountDb.removeOfflineFileRecord(
        item.file.chatId,
        item.file.messageId,
      );
    }
    await refresh();
  }

  Future<OfflineFileRecord> _materializeAndPersist({
    required int chatId,
    required String vaultTitle,
    required VaultEntry entry,
    required String sourcePath,
    bool isEncrypted = false,
    String? displayNameOverride,
  }) async {
    final rawDisplayName = displayNameOverride?.trim();
    final displayName = (rawDisplayName != null && rawDisplayName.isNotEmpty)
        ? rawDisplayName
        : entry.name;
    final effectiveEncrypted =
        isEncrypted ||
        displayName.toLowerCase().endsWith('.tvenc') ||
        entry.name.toLowerCase().endsWith('.tvenc');
    final safeName = _sanitizeFileName(displayName);
    final destPath = p.join(
      _offlineRootDir,
      '$chatId',
      '${entry.messageId}_$safeName',
    );

    await _materializeOfflineFile(sourcePath, destPath);
    final size = await File(destPath).length();

    final record = OfflineFileRecord(
      chatId: chatId,
      messageId: entry.messageId,
      vaultTitle: vaultTitle,
      vaultPath: entry.path,
      displayName: displayName,
      offlinePath: destPath,
      size: size,
      sha256: entry.sha256,
      kind: viewerKindOf(displayName, isEncryptedVideo: effectiveEncrypted),
      isEncrypted: effectiveEncrypted,
      downloadedAt: DateTime.now().toUtc(),
    );
    await _accountDb.upsertOfflineFile(record);
    return record;
  }

  Future<void> _materializeOfflineFile(String sourcePath, String destPath) async {
    final normalizedSource = p.normalize(p.absolute(sourcePath));
    final normalizedDest = p.normalize(p.absolute(destPath));
    if (normalizedSource == normalizedDest) return;

    await Directory(p.dirname(destPath)).create(recursive: true);
    final tempPath = '$destPath.part';
    await _deleteFileIfExists(tempPath);

    // Atomic temp-file copy + rename so partial writes never appear as
    // completed offline files and the copy survives TDLib cache eviction.
    // (Note: dart:io Link creates a symlink, which breaks if the cache file
    // is deleted, so copying is required for true durability.)
    try {
      await File(sourcePath).copy(tempPath);
      await File(tempPath).rename(destPath);
    } catch (_) {
      await _deleteFileIfExists(tempPath);
      rethrow;
    }
  }

  Future<void> _deleteFileIfExists(String path) async {
    try {
      final entity = File(path);
      if (entity.existsSync()) {
        await entity.delete();
      }
    } on PathNotFoundException {
      // Already removed.
    }
  }

  String _sanitizeFileName(String name) {
    final sanitized = name.replaceAll(RegExp(r'[^\w.\- ]'), '_').trim();
    if (sanitized.isEmpty || sanitized == '.' || sanitized == '..') {
      return 'file';
    }
    return sanitized;
  }
}
