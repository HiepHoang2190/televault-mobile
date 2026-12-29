class VaultEncryptionMeta {
  final int version;
  final String origExt;

  const VaultEncryptionMeta({
    this.version = 1,
    required this.origExt,
  });

  Map<String, dynamic> toJson() => {
        'v': version,
        'origExt': origExt,
      };

  static VaultEncryptionMeta? tryFromJson(Object? raw) {
    if (raw is! Map) return null;
    final vRaw = raw['v'];
    final int version;
    if (vRaw == null) {
      version = 1;
    } else if (vRaw is num && vRaw.toInt() > 0) {
      version = vRaw.toInt();
    } else {
      return null;
    }
    final origExtRaw = raw['origExt'];
    if (origExtRaw is! String) return null;
    return VaultEncryptionMeta(version: version, origExt: origExtRaw);
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is VaultEncryptionMeta &&
          runtimeType == other.runtimeType &&
          version == other.version &&
          origExt == other.origExt;

  @override
  int get hashCode => Object.hash(version, origExt);
}

class VaultFilePart {
  final int messageId;
  final int offset;
  final int size;

  const VaultFilePart({
    required this.messageId,
    required this.offset,
    required this.size,
  });

  Map<String, dynamic> toJson() => {
        'messageId': messageId,
        'offset': offset,
        'size': size,
      };

  factory VaultFilePart.fromJson(Map<String, dynamic> json) {
    return VaultFilePart(
      messageId: (json['messageId'] as num).toInt(),
      offset: (json['offset'] as num).toInt(),
      size: (json['size'] as num).toInt(),
    );
  }
}

class VaultEntry {
  final int messageId;

  /// File: '/a/b.pdf'. Thư mục marker: '/a/b/'.
  final String path;
  final int size;
  final String sha256;
  final DateTime mtime;
  final List<String> tags;

  /// Điền sau từ IndexDB — đường dẫn file đã cache local (null nếu chưa tải).
  final String? localPath;

  /// Danh sách phân mảnh nếu là tệp multi-part (Caption v2).
  final List<VaultFilePart>? parts;

  /// Metadata mã hoá TVENC1 (tùy chọn, dùng để giữ đuôi gốc và đánh dấu tệp mã hoá).
  final VaultEncryptionMeta? enc;

  const VaultEntry({
    required this.messageId,
    required this.path,
    required this.size,
    required this.sha256,
    required this.mtime,
    this.tags = const [],
    this.localPath,
    this.parts,
    this.enc,
  });

  factory VaultEntry.dirMarker({required int messageId, required String path, List<String> tags = const []}) {
    assert(path.endsWith('/'));
    return VaultEntry(
      messageId: messageId,
      path: path,
      size: 0,
      sha256: '',
      mtime: DateTime.now().toUtc(),
      tags: tags,
    );
  }

  bool get isDir => path.endsWith('/');

  bool get isEncrypted => enc != null || name.toLowerCase().endsWith('.tvenc');

  String get name {
    final p = isDir ? path.substring(0, path.length - 1) : path;
    return p.substring(p.lastIndexOf('/') + 1);
  }

  String get displayName {
    final raw = name;
    final lower = raw.toLowerCase();
    final stripped = lower.endsWith('.tvenc')
        ? raw.substring(0, raw.length - '.tvenc'.length)
        : raw;
    if (stripped.isEmpty) return raw;
    final dot = stripped.lastIndexOf('.');
    final hasExt = dot > 0 && dot < stripped.length - 1;
    final ext = enc?.origExt ?? '';
    if (!hasExt && ext.isNotEmpty) {
      final cleanExt = ext.startsWith('.') ? ext.substring(1) : ext;
      if (cleanExt.isNotEmpty) return '$stripped.$cleanExt';
    }
    return stripped;
  }

  /// Thư mục cha, luôn kết thúc '/'. Ví dụ '/a/b.pdf' -> '/a/', '/a/' -> '/'.
  String get parent {
    final p = isDir ? path.substring(0, path.length - 1) : path;
    final i = p.lastIndexOf('/');
    return i <= 0 ? '/' : p.substring(0, i + 1);
  }

  VaultEntry copyWith({
    String? path,
    List<String>? tags,
    String? localPath,
    int? messageId,
    List<VaultFilePart>? parts,
    VaultEncryptionMeta? enc,
  }) {
    return VaultEntry(
      messageId: messageId ?? this.messageId,
      path: path ?? this.path,
      size: size,
      sha256: sha256,
      mtime: mtime,
      tags: tags ?? this.tags,
      localPath: localPath ?? this.localPath,
      parts: parts ?? this.parts,
      enc: enc ?? this.enc,
    );
  }
}
