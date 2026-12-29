import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/video_player_preferences.dart';
import '../../providers/app_settings_provider.dart';

/// Selectable audio or subtitle track exposed by the underlying player.
class ProVideoTrackOption {
  const ProVideoTrackOption({
    required this.id,
    required this.label,
  });

  final String id;
  final String label;
}

/// Snapshot of playback state rendered by [ProVideoControlsOverlay].
class ProVideoPlaybackState {
  const ProVideoPlaybackState({
    required this.playing,
    required this.buffering,
    required this.position,
    required this.duration,
    required this.buffered,
    required this.volume,
    required this.speed,
    this.audioTracks = const <ProVideoTrackOption>[],
    this.activeAudioId,
    this.subtitleTracks = const <ProVideoTrackOption>[],
    this.activeSubtitleId,
  });

  final bool playing;
  final bool buffering;
  final Duration position;
  final Duration duration;
  final Duration buffered;
  final double volume;
  final double speed;
  final List<ProVideoTrackOption> audioTracks;
  final String? activeAudioId;
  final List<ProVideoTrackOption> subtitleTracks;
  final String? activeSubtitleId;
}

/// Formats a [Duration] as `mm:ss` or `hh:mm:ss`.
String formatVideoDuration(Duration duration) {
  final totalSeconds = duration.inSeconds.clamp(0, 359999);
  final hours = totalSeconds ~/ 3600;
  final minutes = (totalSeconds % 3600) ~/ 60;
  final seconds = totalSeconds % 60;
  final mm = minutes.toString().padLeft(2, '0');
  final ss = seconds.toString().padLeft(2, '0');
  if (hours > 0) return '$hours:$mm:$ss';
  return '$mm:$ss';
}

/// Formats a playback speed like `1.0x`, `1.25x`, `1.5x`.
String formatPlaybackSpeed(double speed) {
  if (speed == speed.roundToDouble()) return '${speed.toStringAsFixed(1)}x';
  final raw = speed.toStringAsFixed(2);
  return '${raw.endsWith('0') ? raw.substring(0, raw.length - 1) : raw}x';
}

/// Full-bleed cinema video controls overlay (Infuse / VLC / MX Player style)
/// with configurable, independent gesture toggles (brightness & volume OFF by default).
class ProVideoControlsOverlay extends StatefulWidget {
  const ProVideoControlsOverlay({
    super.key,
    required this.title,
    required this.state,
    required this.preferences,
    required this.onBack,
    required this.onTogglePlay,
    required this.onSeek,
    required this.onVolumeChange,
    required this.onSpeedChange,
    required this.onPreferencesChanged,
    required this.onSelectAudioTrack,
    required this.onSelectSubtitleTrack,
    required this.onToggleOrientation,
    this.isEncrypted = false,
  });

  final String title;
  final bool isEncrypted;
  final ProVideoPlaybackState state;
  final VideoPlayerPreferences preferences;
  final VoidCallback onBack;
  final VoidCallback onTogglePlay;
  final ValueChanged<Duration> onSeek;
  final ValueChanged<double> onVolumeChange;
  final ValueChanged<double> onSpeedChange;
  final ValueChanged<VideoPlayerPreferences> onPreferencesChanged;
  final ValueChanged<String> onSelectAudioTrack;
  final ValueChanged<String?> onSelectSubtitleTrack;
  final VoidCallback onToggleOrientation;

  @override
  State<ProVideoControlsOverlay> createState() =>
      _ProVideoControlsOverlayState();
}

enum _DragMode { none, brightness, volume, seek }

class _ProVideoControlsOverlayState extends State<ProVideoControlsOverlay> {
  static const Duration _autoHideDelay = Duration(milliseconds: 3500);
  static const Duration _hudHideDelay = Duration(milliseconds: 900);

  bool _controlsVisible = true;
  bool _locked = false;
  double _brightness = 1.0;

  _DragMode _dragMode = _DragMode.none;
  double _dragStartValue = 0.0;
  Duration _dragStartPosition = Duration.zero;
  Duration? _scrubPreviewPosition;
  double _dragAccumulatedDx = 0.0;
  double _dragAccumulatedDy = 0.0;

  String? _hudText;
  IconData? _hudIcon;
  double? _hudProgress;

  Timer? _hideControlsTimer;
  Timer? _hideHudTimer;
  bool _sliderDragging = false;
  Offset? _doubleTapDownPos;

  @override
  void initState() {
    super.initState();
    _scheduleAutoHide();
  }

  @override
  void didUpdateWidget(covariant ProVideoControlsOverlay oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.state.playing != widget.state.playing) {
      if (widget.state.playing) {
        _scheduleAutoHide();
      } else {
        _hideControlsTimer?.cancel();
      }
    }
  }

  @override
  void dispose() {
    _hideControlsTimer?.cancel();
    _hideHudTimer?.cancel();
    super.dispose();
  }

  void _scheduleAutoHide() {
    _hideControlsTimer?.cancel();
    if (!_controlsVisible || _sliderDragging || _dragMode != _DragMode.none) {
      return;
    }
    if (!widget.state.playing && !_locked) return;
    _hideControlsTimer = Timer(_autoHideDelay, () {
      if (mounted) {
        setState(() => _controlsVisible = false);
      }
    });
  }

  void _showHud({
    required IconData icon,
    required String text,
    double? progress,
  }) {
    _hideHudTimer?.cancel();
    setState(() {
      _hudIcon = icon;
      _hudText = text;
      _hudProgress = progress;
    });
    _hideHudTimer = Timer(_hudHideDelay, () {
      if (mounted) {
        setState(() {
          _hudText = null;
          _hudIcon = null;
          _hudProgress = null;
        });
      }
    });
  }

  void _toggleControls() {
    setState(() => _controlsVisible = !_controlsVisible);
    if (_controlsVisible) _scheduleAutoHide();
  }

  void _seekRelative(int deltaSeconds) {
    final durationMs = widget.state.duration.inMilliseconds;
    if (durationMs <= 0) return;
    final targetMs = (widget.state.position.inMilliseconds +
            deltaSeconds * 1000)
        .clamp(0, durationMs);
    widget.onSeek(Duration(milliseconds: targetMs));
    final settings = context.read<AppSettingsProvider>();
    _showHud(
      icon: deltaSeconds < 0
          ? Icons.fast_rewind_rounded
          : Icons.fast_forward_rounded,
      text: deltaSeconds < 0
          ? settings.t('video_pro_seek_back', {'seconds': '${-deltaSeconds}'})
          : settings.t('video_pro_seek_forward', {'seconds': '$deltaSeconds'}),
    );
    _scheduleAutoHide();
  }

  Size _overlaySize() {
    final box = context.findRenderObject() as RenderBox?;
    return (box != null && box.hasSize) ? box.size : Size.zero;
  }

  void _handleDoubleTap() {
    if (_locked || !widget.preferences.doubleTapSeek) return;
    final width = _overlaySize().width;
    final tapX = _doubleTapDownPos?.dx ?? (width / 2);
    final isLeft = width > 0 && tapX < width * 0.5;
    final step = widget.preferences.seekStepSeconds;
    _seekRelative(isLeft ? -step : step);
  }

  void _handleVerticalDragStart(DragStartDetails details) {
    if (_locked) return;
    final width = _overlaySize().width;
    final isLeftHalf = width > 0 && details.localPosition.dx < width / 2;

    if (isLeftHalf && widget.preferences.brightnessGesture) {
      _dragMode = _DragMode.brightness;
      _dragStartValue = _brightness;
      _dragAccumulatedDy = 0.0;
    } else if (!isLeftHalf && widget.preferences.volumeGesture) {
      _dragMode = _DragMode.volume;
      _dragStartValue = widget.state.volume.clamp(0.0, 100.0);
      _dragAccumulatedDy = 0.0;
    } else {
      _dragMode = _DragMode.none;
    }
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    if (_locked || _dragMode == _DragMode.none) return;
    final height = _overlaySize().height.clamp(180.0, 1000.0);
    _dragAccumulatedDy -= details.delta.dy;
    final deltaFraction = _dragAccumulatedDy / (height * 0.6);
    final settings = context.read<AppSettingsProvider>();

    if (_dragMode == _DragMode.brightness) {
      final next = (_dragStartValue + deltaFraction).clamp(0.15, 1.0);
      final percent = (next * 100).round();
      setState(() => _brightness = next);
      _showHud(
        icon: Icons.brightness_6_rounded,
        text: settings.t('video_pro_hud_brightness', {'percent': '$percent'}),
        progress: next,
      );
    } else if (_dragMode == _DragMode.volume) {
      final next = (_dragStartValue + deltaFraction * 100).clamp(0.0, 100.0);
      widget.onVolumeChange(next);
      final percent = next.round();
      _showHud(
        icon: next <= 0.5
            ? Icons.volume_off_rounded
            : Icons.volume_up_rounded,
        text: settings.t('video_pro_hud_volume', {'percent': '$percent'}),
        progress: next / 100.0,
      );
    }
  }

  void _handleHorizontalDragStart(DragStartDetails details) {
    if (_locked || !widget.preferences.seekGesture) return;
    if (widget.state.duration <= Duration.zero) return;
    _dragMode = _DragMode.seek;
    _dragStartPosition = widget.state.position;
    _dragAccumulatedDx = 0.0;
    _hideControlsTimer?.cancel();
  }

  void _handleHorizontalDragUpdate(DragUpdateDetails details) {
    if (_locked || _dragMode != _DragMode.seek) return;
    final width = _overlaySize().width.clamp(200.0, 1600.0);
    _dragAccumulatedDx += details.delta.dx;
    final durationMs = widget.state.duration.inMilliseconds;
    // Full width drag scrubs up to 120s (or full duration if shorter).
    final maxDeltaMs = durationMs.clamp(10000, 120000);
    final deltaMs = (_dragAccumulatedDx / width * maxDeltaMs).round();
    final targetMs =
        (_dragStartPosition.inMilliseconds + deltaMs).clamp(0, durationMs);
    final preview = Duration(milliseconds: targetMs);
    setState(() => _scrubPreviewPosition = preview);
    _showHud(
      icon: deltaMs < 0
          ? Icons.fast_rewind_rounded
          : Icons.fast_forward_rounded,
      text:
          '${formatVideoDuration(preview)} / ${formatVideoDuration(widget.state.duration)}',
      progress: durationMs > 0 ? targetMs / durationMs : 0.0,
    );
  }

  void _handleDragEnd(DragEndDetails details) {
    if (_dragMode == _DragMode.seek && _scrubPreviewPosition != null) {
      widget.onSeek(_scrubPreviewPosition!);
    }
    setState(() {
      _dragMode = _DragMode.none;
      _scrubPreviewPosition = null;
    });
    _scheduleAutoHide();
  }

  void _handleDragCancel() {
    if (_dragMode == _DragMode.none && _scrubPreviewPosition == null) return;
    setState(() {
      _dragMode = _DragMode.none;
      _scrubPreviewPosition = null;
    });
    _scheduleAutoHide();
  }

  void _openSettingsSheet() {
    _hideControlsTimer?.cancel();
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFF14161C),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return _ProSettingsSheet(
          preferences: widget.preferences,
          state: widget.state,
          onPreferencesChanged: (next) {
            widget.onPreferencesChanged(next);
          },
          onSpeedChange: widget.onSpeedChange,
          onSelectAudioTrack: widget.onSelectAudioTrack,
          onSelectSubtitleTrack: widget.onSelectSubtitleTrack,
        );
      },
    ).whenComplete(() {
      if (mounted) _scheduleAutoHide();
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final state = widget.state;
    final displayPos = _scrubPreviewPosition ?? state.position;
    final durationMs = state.duration.inMilliseconds;
    final sliderMax = durationMs > 0 ? durationMs.toDouble() : 1.0;
    final sliderVal = displayPos.inMilliseconds
        .clamp(0, durationMs > 0 ? durationMs : 1)
        .toDouble();

    return Stack(
      fit: StackFit.expand,
      children: [
        // Gesture capture surface
        GestureDetector(
          key: const ValueKey('video-pro-gesture-surface'),
          behavior: HitTestBehavior.opaque,
          onTap: _toggleControls,
          onDoubleTapDown: (d) => _doubleTapDownPos = d.localPosition,
          onDoubleTap: _handleDoubleTap,
          onVerticalDragStart: _handleVerticalDragStart,
          onVerticalDragUpdate: _handleVerticalDragUpdate,
          onVerticalDragEnd: _handleDragEnd,
          onVerticalDragCancel: _handleDragCancel,
          onHorizontalDragStart: _handleHorizontalDragStart,
          onHorizontalDragUpdate: _handleHorizontalDragUpdate,
          onHorizontalDragEnd: _handleDragEnd,
          onHorizontalDragCancel: _handleDragCancel,
          child: const SizedBox.expand(),
        ),

        // In-player brightness dimming overlay
        if (_brightness < 0.999)
          IgnorePointer(
            child: ColoredBox(
              color: Colors.black.withValues(
                alpha: ((1.0 - _brightness) * 0.78).clamp(0.0, 0.78),
              ),
            ),
          ),

        // Locked mode: show only floating Unlock pill when controls are visible
        if (_locked && _controlsVisible)
          Positioned(
            left: 16,
            bottom: 24,
            child: SafeArea(
              child: FilledButton.tonalIcon(
                key: const ValueKey('video-pro-unlock-btn'),
                style: FilledButton.styleFrom(
                  backgroundColor: Colors.black.withValues(alpha: 0.72),
                  foregroundColor: Colors.white,
                  shape: const StadiumBorder(),
                  side: BorderSide(
                    color: Colors.white.withValues(alpha: 0.25),
                  ),
                ),
                onPressed: () {
                  setState(() {
                    _locked = false;
                    _controlsVisible = true;
                  });
                  _scheduleAutoHide();
                },
                icon: const Icon(Icons.lock_open_rounded, size: 18),
                label: Text(s['video_pro_unlock_button']!),
              ),
            ),
          ),

        // Unlocked Cinema Controls Overlay
        if (!_locked && _controlsVisible) ...[
          // Top gradient bar
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.78),
                    Colors.transparent,
                  ],
                ),
              ),
              child: SafeArea(
                bottom: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(4, 4, 8, 16),
                  child: Row(
                    children: [
                      IconButton(
                        icon: const Icon(
                          Icons.arrow_back_rounded,
                          color: Colors.white,
                        ),
                        onPressed: widget.onBack,
                      ),
                      Expanded(
                        child: Text(
                          widget.title,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      if (widget.isEncrypted) ...[
                        const SizedBox(width: 6),
                        Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.16),
                            borderRadius: BorderRadius.circular(6),
                            border: Border.all(
                              color: Colors.white.withValues(alpha: 0.3),
                            ),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(
                                Icons.lock_rounded,
                                size: 11,
                                color: Colors.white,
                              ),
                              SizedBox(width: 3),
                              Text(
                                'TVENC1',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontSize: 10,
                                  fontWeight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                      const SizedBox(width: 4),
                      InkWell(
                        borderRadius: BorderRadius.circular(8),
                        onTap: _openSettingsSheet,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 8,
                            vertical: 4,
                          ),
                          decoration: BoxDecoration(
                            color: Colors.white.withValues(alpha: 0.14),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: Text(
                            formatPlaybackSpeed(state.speed),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                      IconButton(
                        tooltip: s['video_pro_fit_tooltip'],
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.aspect_ratio_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: () {
                          widget.onPreferencesChanged(
                            widget.preferences.copyWith(
                              fitMode: widget.preferences.fitMode.next,
                            ),
                          );
                          _scheduleAutoHide();
                        },
                      ),
                      IconButton(
                        key: const ValueKey('video-pro-settings-btn'),
                        tooltip: s['video_pro_settings_tooltip'],
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.settings_outlined,
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: _openSettingsSheet,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),

          // Center playback buttons
          Center(
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                IconButton(
                  iconSize: 30,
                  color: Colors.white,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black.withValues(alpha: 0.35),
                  ),
                  icon: Icon(switch (widget.preferences.seekStepSeconds) {
                    5 => Icons.replay_5_rounded,
                    10 => Icons.replay_10_rounded,
                    30 => Icons.replay_30_rounded,
                    _ => Icons.fast_rewind_rounded,
                  }),
                  onPressed: () =>
                      _seekRelative(-widget.preferences.seekStepSeconds),
                ),
                const SizedBox(width: 24),
                Material(
                  color: Colors.black.withValues(alpha: 0.55),
                  shape: const CircleBorder(),
                  child: InkWell(
                    customBorder: const CircleBorder(),
                    onTap: () {
                      widget.onTogglePlay();
                      _scheduleAutoHide();
                    },
                    child: SizedBox(
                      width: 60,
                      height: 60,
                      child: Center(
                        child: state.buffering
                            ? const SizedBox(
                                width: 26,
                                height: 26,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.5,
                                  color: Colors.white,
                                ),
                              )
                            : Icon(
                                state.playing
                                    ? Icons.pause_rounded
                                    : Icons.play_arrow_rounded,
                                size: 36,
                                color: Colors.white,
                              ),
                      ),
                    ),
                  ),
                ),
                const SizedBox(width: 24),
                IconButton(
                  iconSize: 30,
                  color: Colors.white,
                  style: IconButton.styleFrom(
                    backgroundColor: Colors.black.withValues(alpha: 0.35),
                  ),
                  icon: Icon(switch (widget.preferences.seekStepSeconds) {
                    5 => Icons.forward_5_rounded,
                    10 => Icons.forward_10_rounded,
                    30 => Icons.forward_30_rounded,
                    _ => Icons.fast_forward_rounded,
                  }),
                  onPressed: () =>
                      _seekRelative(widget.preferences.seekStepSeconds),
                ),
              ],
            ),
          ),

          // Bottom gradient bar
          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.bottomCenter,
                  end: Alignment.topCenter,
                  colors: [
                    Colors.black.withValues(alpha: 0.82),
                    Colors.transparent,
                  ],
                ),
              ),
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 18, 8, 8),
                  child: Row(
                    children: [
                      Text(
                        formatVideoDuration(displayPos),
                        style: const TextStyle(
                          color: Colors.white,
                          fontSize: 12,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      Expanded(
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 14,
                            ),
                            activeTrackColor:
                                Theme.of(context).colorScheme.primary,
                            inactiveTrackColor:
                                Colors.white.withValues(alpha: 0.25),
                            thumbColor: Colors.white,
                          ),
                          child: Slider(
                            value: sliderVal,
                            min: 0,
                            max: sliderMax,
                            onChangeStart: (_) {
                              _sliderDragging = true;
                              _hideControlsTimer?.cancel();
                            },
                            onChanged: (v) {
                              setState(() {
                                _scrubPreviewPosition = Duration(
                                  milliseconds: v.round(),
                                );
                              });
                            },
                            onChangeEnd: (v) {
                              _sliderDragging = false;
                              setState(() => _scrubPreviewPosition = null);
                              widget.onSeek(Duration(milliseconds: v.round()));
                              _scheduleAutoHide();
                            },
                          ),
                        ),
                      ),
                      Text(
                        formatVideoDuration(state.duration),
                        style: const TextStyle(
                          color: Colors.white70,
                          fontSize: 12,
                          fontFeatures: [FontFeature.tabularFigures()],
                        ),
                      ),
                      IconButton(
                        key: const ValueKey('video-pro-lock-btn'),
                        tooltip: s['video_pro_lock_tooltip'],
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.lock_outline_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: () {
                          setState(() {
                            _locked = true;
                            _controlsVisible = true;
                          });
                          _scheduleAutoHide();
                        },
                      ),
                      IconButton(
                        tooltip: s['video_pro_rotate_tooltip'],
                        visualDensity: VisualDensity.compact,
                        icon: const Icon(
                          Icons.screen_rotation_rounded,
                          color: Colors.white,
                          size: 20,
                        ),
                        onPressed: () {
                          widget.onToggleOrientation();
                          _scheduleAutoHide();
                        },
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],

        // Floating HUD pill (seek / brightness / volume feedback)
        if (_hudText != null)
          IgnorePointer(
            child: Align(
              alignment: const Alignment(0, -0.45),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 9,
                ),
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.78),
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(
                    color: Colors.white.withValues(alpha: 0.16),
                  ),
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (_hudIcon != null) ...[
                          Icon(_hudIcon, color: Colors.white, size: 18),
                          const SizedBox(width: 8),
                        ],
                        Text(
                          _hudText!,
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ),
                    if (_hudProgress != null) ...[
                      const SizedBox(height: 6),
                      SizedBox(
                        width: 120,
                        child: ClipRRect(
                          borderRadius: BorderRadius.circular(999),
                          child: LinearProgressIndicator(
                            value: _hudProgress!.clamp(0.0, 1.0),
                            minHeight: 3,
                            backgroundColor:
                                Colors.white.withValues(alpha: 0.25),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ProSettingsSheet extends StatefulWidget {
  const _ProSettingsSheet({
    required this.preferences,
    required this.state,
    required this.onPreferencesChanged,
    required this.onSpeedChange,
    required this.onSelectAudioTrack,
    required this.onSelectSubtitleTrack,
  });

  final VideoPlayerPreferences preferences;
  final ProVideoPlaybackState state;
  final ValueChanged<VideoPlayerPreferences> onPreferencesChanged;
  final ValueChanged<double> onSpeedChange;
  final ValueChanged<String> onSelectAudioTrack;
  final ValueChanged<String?> onSelectSubtitleTrack;

  @override
  State<_ProSettingsSheet> createState() => _ProSettingsSheetState();
}

class _ProSettingsSheetState extends State<_ProSettingsSheet> {
  late VideoPlayerPreferences _prefs = widget.preferences;

  void _update(VideoPlayerPreferences next) {
    setState(() => _prefs = next);
    widget.onPreferencesChanged(next);
  }

  @override
  Widget build(BuildContext context) {
    final s = context.watch<AppSettingsProvider>().labels;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
    final cs = Theme.of(context).colorScheme;

    return Theme(
      data: ThemeData.dark(useMaterial3: true).copyWith(
        colorScheme: cs.copyWith(brightness: Brightness.dark),
      ),
      child: ConstrainedBox(
        constraints: BoxConstraints(maxHeight: maxHeight),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 12, 18, 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Center(
                  child: Container(
                    width: 36,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: Colors.white24,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                Text(
                  s['video_pro_settings_title']!,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 14),
                _SectionLabel(s['video_pro_section_gestures']!),
                SwitchListTile(
                  key: const ValueKey('video-pro-switch-brightness'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(s['video_pro_gesture_brightness']!),
                  value: _prefs.brightnessGesture,
                  onChanged: (v) =>
                      _update(_prefs.copyWith(brightnessGesture: v)),
                ),
                SwitchListTile(
                  key: const ValueKey('video-pro-switch-volume'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(s['video_pro_gesture_volume']!),
                  value: _prefs.volumeGesture,
                  onChanged: (v) => _update(_prefs.copyWith(volumeGesture: v)),
                ),
                SwitchListTile(
                  key: const ValueKey('video-pro-switch-double-tap'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(s['video_pro_gesture_double_tap']!),
                  value: _prefs.doubleTapSeek,
                  onChanged: (v) => _update(_prefs.copyWith(doubleTapSeek: v)),
                ),
                SwitchListTile(
                  key: const ValueKey('video-pro-switch-seek'),
                  dense: true,
                  contentPadding: EdgeInsets.zero,
                  title: Text(s['video_pro_gesture_seek']!),
                  value: _prefs.seekGesture,
                  onChanged: (v) => _update(_prefs.copyWith(seekGesture: v)),
                ),
                const SizedBox(height: 10),
                _SectionLabel(s['video_pro_section_speed']!),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final speed in VideoPlayerPreferences.allowedSpeeds)
                      ChoiceChip(
                        key: ValueKey('video-pro-speed-$speed'),
                        label: Text(formatPlaybackSpeed(speed)),
                        selected: (_prefs.playbackSpeed - speed).abs() < 0.01,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          widget.onSpeedChange(speed);
                          _update(_prefs.copyWith(playbackSpeed: speed));
                        },
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                _SectionLabel(s['video_pro_section_fit']!),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final mode in VideoFitMode.values)
                      ChoiceChip(
                        key: ValueKey('video-pro-fit-${mode.storageKey}'),
                        label: Text(switch (mode) {
                          VideoFitMode.contain => s['video_pro_fit_contain']!,
                          VideoFitMode.cover => s['video_pro_fit_cover']!,
                          VideoFitMode.fill => s['video_pro_fit_fill']!,
                        }),
                        selected: _prefs.fitMode == mode,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) =>
                            _update(_prefs.copyWith(fitMode: mode)),
                      ),
                  ],
                ),
                const SizedBox(height: 14),
                _SectionLabel(s['video_pro_section_seek_step']!),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 6,
                  runSpacing: 6,
                  children: [
                    for (final step in VideoPlayerPreferences.allowedSeekSteps)
                      ChoiceChip(
                        label: Text('${step}s'),
                        selected: _prefs.seekStepSeconds == step,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) =>
                            _update(_prefs.copyWith(seekStepSeconds: step)),
                      ),
                  ],
                ),
                if (widget.state.audioTracks.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _SectionLabel(s['video_pro_section_audio']!),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      for (final track in widget.state.audioTracks)
                        ChoiceChip(
                          label: Text(track.label),
                          selected: widget.state.activeAudioId == track.id,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) {
                            widget.onSelectAudioTrack(track.id);
                            Navigator.of(context).pop();
                          },
                        ),
                    ],
                  ),
                ],
                if (widget.state.subtitleTracks.isNotEmpty) ...[
                  const SizedBox(height: 14),
                  _SectionLabel(s['video_pro_section_subtitle']!),
                  const SizedBox(height: 6),
                  Wrap(
                    spacing: 6,
                    runSpacing: 6,
                    children: [
                      ChoiceChip(
                        label: Text(s['video_pro_subtitle_off']!),
                        selected: widget.state.activeSubtitleId == null,
                        visualDensity: VisualDensity.compact,
                        onSelected: (_) {
                          widget.onSelectSubtitleTrack(null);
                          Navigator.of(context).pop();
                        },
                      ),
                      for (final track in widget.state.subtitleTracks)
                        ChoiceChip(
                          label: Text(track.label),
                          selected: widget.state.activeSubtitleId == track.id,
                          visualDensity: VisualDensity.compact,
                          onSelected: (_) {
                            widget.onSelectSubtitleTrack(track.id);
                            Navigator.of(context).pop();
                          },
                        ),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  const _SectionLabel(this.text);

  final String text;

  @override
  Widget build(BuildContext context) {
    return Text(
      text,
      style: const TextStyle(
        color: Colors.white70,
        fontSize: 12,
        fontWeight: FontWeight.w700,
        letterSpacing: 0.4,
      ),
    );
  }
}
