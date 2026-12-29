import 'package:flutter/painting.dart';

/// Video frame fitting mode mapped to [BoxFit] on `media_kit_video`'s `Video`.
enum VideoFitMode {
  contain('contain', BoxFit.contain),
  cover('cover', BoxFit.cover),
  fill('fill', BoxFit.fill);

  const VideoFitMode(this.storageKey, this.boxFit);

  final String storageKey;
  final BoxFit boxFit;

  VideoFitMode get next => switch (this) {
        VideoFitMode.contain => VideoFitMode.cover,
        VideoFitMode.cover => VideoFitMode.fill,
        VideoFitMode.fill => VideoFitMode.contain,
      };

  static VideoFitMode fromStorageKey(String? raw) {
    for (final value in VideoFitMode.values) {
      if (value.storageKey == raw) return value;
    }
    return VideoFitMode.contain;
  }
}

/// Persisted preferences for the in-app pro video player.
///
/// Brightness and volume vertical swipe gestures default to `false` (OFF) so
/// users never accidentally change them while scrolling or adjusting the screen.
class VideoPlayerPreferences {
  const VideoPlayerPreferences({
    this.brightnessGesture = false,
    this.volumeGesture = false,
    this.seekGesture = true,
    this.doubleTapSeek = true,
    this.seekStepSeconds = 10,
    this.playbackSpeed = 1.0,
    this.fitMode = VideoFitMode.contain,
  });

  static const List<int> allowedSeekSteps = <int>[5, 10, 15, 30];
  static const List<double> allowedSpeeds = <double>[
    0.5,
    0.75,
    1.0,
    1.25,
    1.5,
    1.75,
    2.0,
  ];
  static const double minSpeed = 0.5;
  static const double maxSpeed = 2.0;

  final bool brightnessGesture;
  final bool volumeGesture;
  final bool seekGesture;
  final bool doubleTapSeek;
  final int seekStepSeconds;
  final double playbackSpeed;
  final VideoFitMode fitMode;

  VideoPlayerPreferences copyWith({
    bool? brightnessGesture,
    bool? volumeGesture,
    bool? seekGesture,
    bool? doubleTapSeek,
    int? seekStepSeconds,
    double? playbackSpeed,
    VideoFitMode? fitMode,
  }) {
    final nextStep = seekStepSeconds ?? this.seekStepSeconds;
    final rawSpeed = playbackSpeed ?? this.playbackSpeed;
    final nextSpeed = rawSpeed.isFinite
        ? rawSpeed.clamp(minSpeed, maxSpeed).toDouble()
        : this.playbackSpeed;
    return VideoPlayerPreferences(
      brightnessGesture: brightnessGesture ?? this.brightnessGesture,
      volumeGesture: volumeGesture ?? this.volumeGesture,
      seekGesture: seekGesture ?? this.seekGesture,
      doubleTapSeek: doubleTapSeek ?? this.doubleTapSeek,
      seekStepSeconds:
          allowedSeekSteps.contains(nextStep) ? nextStep : 10,
      playbackSpeed: nextSpeed,
      fitMode: fitMode ?? this.fitMode,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'brightnessGesture': brightnessGesture,
        'volumeGesture': volumeGesture,
        'seekGesture': seekGesture,
        'doubleTapSeek': doubleTapSeek,
        'seekStepSeconds': seekStepSeconds,
        'playbackSpeed': playbackSpeed,
        'fitMode': fitMode.storageKey,
      };

  factory VideoPlayerPreferences.fromJson(Map<String, dynamic> json) {
    final rawStep = (json['seekStepSeconds'] as num?)?.toInt();
    final step = (rawStep != null && allowedSeekSteps.contains(rawStep))
        ? rawStep
        : 10;
    final rawSpeed = (json['playbackSpeed'] as num?)?.toDouble() ?? 1.0;
    final speed = rawSpeed.isFinite
        ? rawSpeed.clamp(minSpeed, maxSpeed).toDouble()
        : 1.0;
    return VideoPlayerPreferences(
      brightnessGesture: json['brightnessGesture'] as bool? ?? false,
      volumeGesture: json['volumeGesture'] as bool? ?? false,
      seekGesture: json['seekGesture'] as bool? ?? true,
      doubleTapSeek: json['doubleTapSeek'] as bool? ?? true,
      seekStepSeconds: step,
      playbackSpeed: speed,
      fitMode: VideoFitMode.fromStorageKey(json['fitMode'] as String?),
    );
  }

  @override
  bool operator ==(Object other) {
    return identical(this, other) ||
        (other is VideoPlayerPreferences &&
            other.brightnessGesture == brightnessGesture &&
            other.volumeGesture == volumeGesture &&
            other.seekGesture == seekGesture &&
            other.doubleTapSeek == doubleTapSeek &&
            other.seekStepSeconds == seekStepSeconds &&
            other.playbackSpeed == playbackSpeed &&
            other.fitMode == fitMode);
  }

  @override
  int get hashCode => Object.hash(
        brightnessGesture,
        volumeGesture,
        seekGesture,
        doubleTapSeek,
        seekStepSeconds,
        playbackSpeed,
        fitMode,
      );
}
