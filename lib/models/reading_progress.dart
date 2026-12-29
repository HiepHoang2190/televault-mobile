import '../utils/file_viewer_kind.dart';

/// Background surface themes supported by the in-app ebook reader.
enum ReaderSurfaceTheme { system, sepia, night }

/// Parses a persisted [ReaderSurfaceTheme] name, defaulting to [ReaderSurfaceTheme.system].
ReaderSurfaceTheme parseReaderSurfaceTheme(String? raw) {
  if (raw == null || raw.isEmpty) return ReaderSurfaceTheme.system;
  for (final value in ReaderSurfaceTheme.values) {
    if (value.name == raw) return value;
  }
  return ReaderSurfaceTheme.system;
}

/// Shared user reading preferences persisted in account settings.
class ReaderPreferences {
  static const double minFontSize = 13.0;
  static const double maxFontSize = 24.0;
  static const double defaultFontSize = 16.0;

  final double fontSize;
  final ReaderSurfaceTheme theme;

  const ReaderPreferences({
    this.fontSize = defaultFontSize,
    this.theme = ReaderSurfaceTheme.system,
  });

  ReaderPreferences copyWith({
    double? fontSize,
    ReaderSurfaceTheme? theme,
  }) {
    final nextSize = (fontSize ?? this.fontSize)
        .clamp(minFontSize, maxFontSize)
        .toDouble();
    return ReaderPreferences(
      fontSize: nextSize,
      theme: theme ?? this.theme,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReaderPreferences &&
          other.fontSize == fontSize &&
          other.theme == theme;

  @override
  int get hashCode => Object.hash(fontSize, theme);
}

/// Local reading or playback progress for a `(chatId, messageId)` vault file.
class ReadingProgress {
  final int chatId;
  final int messageId;
  final ViewerKind kind;

  /// 0-based page index (comic/pdf), chapter index (ebook), or position in ms (video).
  final int positionInt;

  /// Paragraph/block index (ebook) or reader mode index (comic: 0=webtoon, 1=paged).
  final int secondaryInt;

  /// Total pages (comic/pdf), total chapters (ebook), or duration in ms (video).
  final int totalInt;

  /// Normalized completion ratio in `[0.0, 1.0]`.
  final double progressFraction;
  final DateTime updatedAt;

  const ReadingProgress({
    required this.chatId,
    required this.messageId,
    required this.kind,
    this.positionInt = 0,
    this.secondaryInt = 0,
    this.totalInt = 0,
    this.progressFraction = 0.0,
    required this.updatedAt,
  });

  /// Computes a clamped [ReadingProgress] for page/chapter-based or media files.
  factory ReadingProgress.compute({
    required int chatId,
    required int messageId,
    required ViewerKind kind,
    required int positionInt,
    int secondaryInt = 0,
    required int totalInt,
    DateTime? updatedAt,
  }) {
    final double rawFraction;
    if (totalInt <= 0) {
      rawFraction = 0.0;
    } else {
      rawFraction = switch (kind) {
        ViewerKind.comic || ViewerKind.pdf || ViewerKind.ebook =>
          (positionInt + 1) / totalInt,
        ViewerKind.video ||
        ViewerKind.image ||
        ViewerKind.text ||
        ViewerKind.other =>
          positionInt / totalInt,
      };
    }

    return ReadingProgress(
      chatId: chatId,
      messageId: messageId,
      kind: kind,
      positionInt: positionInt,
      secondaryInt: secondaryInt,
      totalInt: totalInt,
      progressFraction: rawFraction.clamp(0.0, 1.0).toDouble(),
      updatedAt: (updatedAt ?? DateTime.now()).toUtc(),
    );
  }

  ReadingProgress copyWith({
    int? chatId,
    int? messageId,
    ViewerKind? kind,
    int? positionInt,
    int? secondaryInt,
    int? totalInt,
    double? progressFraction,
    DateTime? updatedAt,
  }) {
    return ReadingProgress(
      chatId: chatId ?? this.chatId,
      messageId: messageId ?? this.messageId,
      kind: kind ?? this.kind,
      positionInt: positionInt ?? this.positionInt,
      secondaryInt: secondaryInt ?? this.secondaryInt,
      totalInt: totalInt ?? this.totalInt,
      progressFraction: progressFraction ?? this.progressFraction,
      updatedAt: updatedAt ?? this.updatedAt,
    );
  }

  Map<String, Object?> toMap() => {
    'chat_id': chatId,
    'message_id': messageId,
    'kind': kind.name,
    'position_int': positionInt,
    'secondary_int': secondaryInt,
    'total_int': totalInt,
    'progress_fraction': progressFraction,
    'updated_at': updatedAt.toUtc().toIso8601String(),
  };

  factory ReadingProgress.fromMap(Map<String, Object?> map) {
    return ReadingProgress(
      chatId: (map['chat_id'] as num).toInt(),
      messageId: (map['message_id'] as num).toInt(),
      kind: parseViewerKind(map['kind'] as String?),
      positionInt: (map['position_int'] as num?)?.toInt() ?? 0,
      secondaryInt: (map['secondary_int'] as num?)?.toInt() ?? 0,
      totalInt: (map['total_int'] as num?)?.toInt() ?? 0,
      progressFraction:
          ((map['progress_fraction'] as num?)?.toDouble() ?? 0.0)
              .clamp(0.0, 1.0)
              .toDouble(),
      updatedAt: DateTime.parse(map['updated_at'] as String).toUtc(),
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is ReadingProgress &&
          other.chatId == chatId &&
          other.messageId == messageId &&
          other.kind == kind &&
          other.positionInt == positionInt &&
          other.secondaryInt == secondaryInt &&
          other.totalInt == totalInt &&
          other.progressFraction == progressFraction &&
          other.updatedAt == updatedAt;

  @override
  int get hashCode => Object.hash(
    chatId,
    messageId,
    kind,
    positionInt,
    secondaryInt,
    totalInt,
    progressFraction,
    updatedAt,
  );
}
