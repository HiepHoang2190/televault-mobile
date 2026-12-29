import '../utils/file_viewer_kind.dart';
import 'reading_progress.dart';

/// Metadata for a vault file pinned to durable account-local offline storage.
class OfflineFileRecord {
  final int chatId;
  final int messageId;
  final String vaultTitle;
  final String vaultPath;
  final String displayName;
  final String offlinePath;
  final int size;
  final String sha256;
  final ViewerKind kind;
  final bool isEncrypted;
  final DateTime downloadedAt;

  const OfflineFileRecord({
    required this.chatId,
    required this.messageId,
    required this.vaultTitle,
    required this.vaultPath,
    required this.displayName,
    required this.offlinePath,
    required this.size,
    required this.sha256,
    required this.kind,
    this.isEncrypted = false,
    required this.downloadedAt,
  });

  OfflineFileRecord copyWith({
    int? chatId,
    int? messageId,
    String? vaultTitle,
    String? vaultPath,
    String? displayName,
    String? offlinePath,
    int? size,
    String? sha256,
    ViewerKind? kind,
    bool? isEncrypted,
    DateTime? downloadedAt,
  }) {
    return OfflineFileRecord(
      chatId: chatId ?? this.chatId,
      messageId: messageId ?? this.messageId,
      vaultTitle: vaultTitle ?? this.vaultTitle,
      vaultPath: vaultPath ?? this.vaultPath,
      displayName: displayName ?? this.displayName,
      offlinePath: offlinePath ?? this.offlinePath,
      size: size ?? this.size,
      sha256: sha256 ?? this.sha256,
      kind: kind ?? this.kind,
      isEncrypted: isEncrypted ?? this.isEncrypted,
      downloadedAt: downloadedAt ?? this.downloadedAt,
    );
  }

  Map<String, Object?> toMap() => {
    'chat_id': chatId,
    'message_id': messageId,
    'vault_title': vaultTitle,
    'vault_path': vaultPath,
    'display_name': displayName,
    'offline_path': offlinePath,
    'size': size,
    'sha256': sha256,
    'kind': kind.name,
    'is_encrypted': isEncrypted ? 1 : 0,
    'downloaded_at': downloadedAt.toUtc().toIso8601String(),
  };

  factory OfflineFileRecord.fromMap(Map<String, Object?> map) {
    final encryptedRaw = map['is_encrypted'];
    final isEncrypted = encryptedRaw is bool
        ? encryptedRaw
        : ((encryptedRaw as num?)?.toInt() ?? 0) != 0;

    return OfflineFileRecord(
      chatId: (map['chat_id'] as num).toInt(),
      messageId: (map['message_id'] as num).toInt(),
      vaultTitle: map['vault_title'] as String,
      vaultPath: map['vault_path'] as String,
      displayName: map['display_name'] as String,
      offlinePath: map['offline_path'] as String,
      size: (map['size'] as num).toInt(),
      sha256: map['sha256'] as String? ?? '',
      kind: parseViewerKind(map['kind'] as String?),
      isEncrypted: isEncrypted,
      downloadedAt: DateTime.parse(map['downloaded_at'] as String).toUtc(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OfflineFileRecord &&
          other.chatId == chatId &&
          other.messageId == messageId &&
          other.vaultTitle == vaultTitle &&
          other.vaultPath == vaultPath &&
          other.displayName == displayName &&
          other.offlinePath == offlinePath &&
          other.size == size &&
          other.sha256 == sha256 &&
          other.kind == kind &&
          other.isEncrypted == isEncrypted &&
          other.downloadedAt == downloadedAt;

  @override
  int get hashCode => Object.hash(
    chatId,
    messageId,
    vaultTitle,
    vaultPath,
    displayName,
    offlinePath,
    size,
    sha256,
    kind,
    isEncrypted,
    downloadedAt,
  );
}

/// Combined offline file record with optional local reading/playback progress.
class OfflineFileWithProgress {
  final OfflineFileRecord file;
  final ReadingProgress? progress;

  const OfflineFileWithProgress({
    required this.file,
    this.progress,
  });

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is OfflineFileWithProgress &&
          other.file == file &&
          other.progress == progress;

  @override
  int get hashCode => Object.hash(file, progress);
}
