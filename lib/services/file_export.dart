import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;

import '../models/vault_entry.dart';
import '../utils/entry_name.dart';
import '../utils/version_archive.dart';
import 'crypto/tvenc_format.dart';
import 'index_db.dart';
import 'save_as_access.dart';
import 'transfer_service.dart';
import 'vault_service.dart';

enum EncryptedExportMode { decryptedOriginal, rawEncryptedBackup }

/// Scopes cancellation to the files enqueued by a single folder export.
class FolderExportController {
  FolderExportController(this._queue);

  final TransferQueue _queue;
  final _tasks = <TransferTask>{};
  bool _cancelled = false;

  void cancel() {
    if (_cancelled) return;
    _cancelled = true;
    _queue.cancelGroup(_tasks);
  }
}

class FolderExportResult {
  final int saved;
  final int failed;
  final int cancelled;
  final String destRoot;
  const FolderExportResult(
    this.saved,
    this.failed,
    this.destRoot, {
    this.cancelled = 0,
  });
}

/// Mọi file (không gồm marker thư mục) trong [folderPrefix] và cây con.
List<VaultEntry> filesInVaultFolder(List<VaultEntry> all, String folderPrefix) {
  assert(folderPrefix.endsWith('/'));
  return all
      .where((e) =>
          !e.isDir &&
          !isArchivedVersionPath(e.path) &&
          e.path.startsWith(folderPrefix))
      .toList()
    ..sort((a, b) => a.path.compareTo(b.path));
}

String folderExportName(String folderPrefix) {
  assert(folderPrefix.endsWith('/'));
  final trimmed = folderPrefix.substring(0, folderPrefix.length - 1);
  if (trimmed.isEmpty || trimmed == '/') return 'Kho';
  return trimmed.substring(trimmed.lastIndexOf('/') + 1);
}

/// Tránh ghi đè file đã có (chỉ kiểm tra basename trong thư mục đích).
String uniqueDestPath(String dir, String name) {
  var dest = p.join(dir, name);
  if (!File(dest).existsSync()) return dest;
  final dot = name.lastIndexOf('.');
  final stem = dot > 0 ? name.substring(0, dot) : name;
  final ext = dot > 0 ? name.substring(dot) : '';
  for (var i = 1; i < 1000; i++) {
    dest = p.join(dir, '$stem ($i)$ext');
    if (!File(dest).existsSync()) return dest;
  }
  return p.join(dir, '${stem}_${DateTime.now().millisecondsSinceEpoch}$ext');
}

Future<({String dir, String? bookmark})?> resolveSaveAsDirectory(IndexDb db) async {
  var dir = await db.getSaveAsDirectory();
  var bookmark = await db.getSaveAsBookmark();
  if (dir == null || dir.isEmpty) {
    dir = await FilePicker.getDirectoryPath(dialogTitle: 'Chọn thư mục Save as');
    if (dir == null) return null;
    bookmark = await SaveAsAccess.createBookmark(dir);
    await db.setSaveAsDirectory(dir, bookmark: bookmark);
  }
  return (dir: dir, bookmark: bookmark);
}

Future<String> _ensureLocalPath(
  VaultService vault,
  VaultEntry entry, {
  void Function(TransferTask task, Future<void> done)? onDownloading,
}) async {
  var localPath = await vault.readLocalPath(entry.messageId);
  if (localPath == null || !File(localPath).existsSync()) {
    final (task, done) = vault.enqueueDownload(entry);
    onDownloading?.call(task, done);
    await done;
    task.throwIfCancelled();
    localPath = await vault.readLocalPath(entry.messageId);
  }
  if (localPath == null || !File(localPath).existsSync()) {
    throw StateError('Không tải được ${entry.name}');
  }
  return localPath;
}

Future<String> copyToSaveAsRelative({
  required String localPath,
  required String saveAsDir,
  required String relativePath,
  String? bookmark,
}) async {
  final safeRelative = sanitizeRelativeExportPath(relativePath);
  if (Platform.isMacOS && bookmark != null && bookmark.isNotEmpty) {
    try {
      return await SaveAsAccess.exportWithBookmark(
        bookmarkBase64: bookmark,
        sourcePath: localPath,
        relativePath: safeRelative,
      );
    } on PlatformException catch (e) {
      final msg = e.message ?? e.code;
      if (msg.contains('hết hạn') || msg.contains('Bookmark')) {
        throw StateError('$msg — mở Cài đặt → Save as và chọn lại thư mục');
      }
      rethrow;
    }
  }

  final destDir = p.dirname(safeRelative) == '.'
      ? saveAsDir
      : p.join(saveAsDir, p.dirname(safeRelative));
  Directory(destDir).createSync(recursive: true);
  final dest = uniqueDestPath(destDir, p.basename(safeRelative));
  try {
    await File(localPath).copy(dest);
    return dest;
  } on FileSystemException {
    final viaDialog = await SaveAsAccess.saveViaDialog(localPath, p.basename(safeRelative));
    if (viaDialog != null) return viaDialog;
    throw StateError(
      'Không ghi được ra "$saveAsDir". '
      'Trên macOS hãy chọn lại thư mục Save as trong Cài đặt (ổ ngoài cần chọn qua hộp thoại).',
    );
  }
}

/// Tải (nếu cần) rồi xuất video mã hoá `.tvenc` ra thư mục Save as.
///
/// - [EncryptedExportMode.decryptedOriginal]: giải mã ra file tạm `.part` rồi
///   sao chép sang thư mục đích với tên gốc (`entry.displayName`), xoá file tạm
///   trong `finally`.
/// - [EncryptedExportMode.rawEncryptedBackup]: sao chép nguyên bản `.tvenc`.
Future<String?> exportEncryptedVaultEntry({
  required IndexDb db,
  required VaultService vault,
  required VaultEntry entry,
  required EncryptedExportMode mode,
  Uint8List? fileAesKey,
  void Function(TransferTask task, Future<void> done)? onDownloading,
}) async {
  final target = await resolveSaveAsDirectory(db);
  if (target == null) return null;

  final localPath =
      await _ensureLocalPath(vault, entry, onDownloading: onDownloading);
  if (mode == EncryptedExportMode.rawEncryptedBackup) {
    return copyToSaveAsRelative(
      localPath: localPath,
      saveAsDir: target.dir,
      relativePath: entry.name,
      bookmark: target.bookmark,
    );
  }

  if (fileAesKey == null) {
    throw ArgumentError.notNull('fileAesKey');
  }

  final tempDir = await Directory.systemTemp.createTemp('televault_export_');
  final tempPart = File(p.join(tempDir.path, 'decrypted.part'));
  try {
    await TvencCipher.decryptToFile(
      encryptedSource: File(localPath),
      plainDest: tempPart,
      fileAesKey: fileAesKey,
    );
    return await copyToSaveAsRelative(
      localPath: tempPart.path,
      saveAsDir: target.dir,
      relativePath: entry.displayName,
      bookmark: target.bookmark,
    );
  } finally {
    try {
      if (await tempPart.exists()) {
        await tempPart.delete();
      }
      if (await tempDir.exists()) {
        await tempDir.delete(recursive: true);
      }
    } catch (_) {}
  }
}

/// Tải (nếu cần) rồi copy file ra thư mục Save as trong Cài đặt.
Future<String?> exportVaultEntry({
  required IndexDb db,
  required VaultService vault,
  required VaultEntry entry,
  void Function(TransferTask task, Future<void> done)? onDownloading,
}) async {
  final target = await resolveSaveAsDirectory(db);
  if (target == null) return null;

  final localPath = await _ensureLocalPath(vault, entry, onDownloading: onDownloading);
  return copyToSaveAsRelative(
    localPath: localPath,
    saveAsDir: target.dir,
    relativePath: entry.name,
    bookmark: target.bookmark,
  );
}

/// Tải và lưu mọi file trong folder ảo (giữ cấu trúc con).
Future<FolderExportResult?> exportVaultFolder({
  required IndexDb db,
  required VaultService vault,
  required String folderPrefix,
  FolderExportController? controller,
  void Function(int current, int total, String fileName)? onProgress,
  void Function(TransferTask task, Future<void> done)? onDownloading,
}) async {
  assert(folderPrefix.endsWith('/'));
  final files = filesInVaultFolder(await vault.db.getAll(), folderPrefix);
  if (files.isEmpty) {
    throw StateError('Thư mục không có file để lưu');
  }

  final target = await resolveSaveAsDirectory(db);
  if (target == null) return null;

  final rootName = folderExportName(folderPrefix);
  final destRoot = p.join(target.dir, rootName);
  var saved = 0;
  var failed = 0;

  // Enqueue all uncached files upfront so the user immediately sees the full
  // folder download queue and benefits from concurrent downloads.
  final jobs = <({
    VaultEntry entry,
    String? cachedPath,
    TransferTask? task,
    Future<void>? done,
  })>[];
  for (final entry in files) {
    if (controller?._cancelled == true) break;
    final existing = await vault.readLocalPath(entry.messageId);
    if (controller?._cancelled == true) break;
    if (existing != null && File(existing).existsSync()) {
      jobs.add((entry: entry, cachedPath: existing, task: null, done: null));
    } else {
      final (task, done) = vault.enqueueDownload(entry);
      controller?._tasks.add(task);
      // Prevent unhandled async error reports before the loop awaits `done`.
      done.catchError((_) {});
      jobs.add((entry: entry, cachedPath: null, task: task, done: done));
    }
  }

  var cancelled = files.length - jobs.length;
  for (var i = 0; i < jobs.length; i++) {
    if (controller?._cancelled == true) {
      cancelled += jobs.length - i;
      break;
    }
    final job = jobs[i];
    final entry = job.entry;
    onProgress?.call(i + 1, jobs.length, entry.name);
    try {
      String? localPath = job.cachedPath;
      if (localPath == null) {
        final task = job.task!;
        final done = job.done!;
        if (task.status != TransferStatus.done &&
            task.status != TransferStatus.cancelled) {
          onDownloading?.call(task, done);
        }
        await done;
        if (task.status == TransferStatus.cancelled) {
          cancelled++;
          continue;
        }
        localPath = await vault.readLocalPath(entry.messageId);
      }
      if (localPath == null || !File(localPath).existsSync()) {
        throw StateError('Không tải được ${entry.name}');
      }
      if (controller?._cancelled == true) {
        cancelled++;
        continue;
      }
      final relUnderFolder = entry.path.substring(folderPrefix.length);
      final relativePath = p.join(rootName, relUnderFolder);
      await copyToSaveAsRelative(
        localPath: localPath,
        saveAsDir: target.dir,
        relativePath: relativePath,
        bookmark: target.bookmark,
      );
      saved++;
    } catch (_) {
      failed++;
    }
  }

  return FolderExportResult(saved, failed, destRoot, cancelled: cancelled);
}
