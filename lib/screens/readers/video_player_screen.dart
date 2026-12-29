import 'dart:async';

import 'package:flutter/material.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:provider/provider.dart';

import '../../models/reading_progress.dart';
import '../../models/vault_entry.dart';
import '../../providers/app_settings_provider.dart';
import '../../services/index_db.dart';
import '../../utils/file_viewer_kind.dart';

/// Resumable in-app video player wrapping `media_kit`.
///
/// Accepts either a local `'file://...'` URI or a loopback HTTP stream URI
/// (e.g. `'http://127.0.0.1:<port>/...'`).
class VideoPlayerScreen extends StatefulWidget {
  final int chatId;
  final VaultEntry entry;
  final String mediaUri;
  final IndexDb progressDb;
  final String? displayTitle;
  final Future<void> Function()? onDisposeAsync;

  const VideoPlayerScreen({
    super.key,
    required this.chatId,
    required this.entry,
    required this.mediaUri,
    required this.progressDb,
    this.displayTitle,
    this.onDisposeAsync,
  });

  @override
  State<VideoPlayerScreen> createState() => _VideoPlayerScreenState();
}

class _VideoPlayerScreenState extends State<VideoPlayerScreen> {
  static const int _resumeEndMarginMs = 3000;
  static const Duration _saveInterval = Duration(seconds: 5);

  Player? _player;
  VideoController? _controller;
  StreamSubscription<Duration>? _durationSub;
  StreamSubscription<String>? _errorSub;
  Timer? _saveTimer;

  int _savedPositionMs = 0;
  bool _didResumeSeek = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    _initPlayer();
  }

  Future<void> _initPlayer() async {
    try {
      final saved = await widget.progressDb.getReadingProgress(
        widget.chatId,
        widget.entry.messageId,
      );
      if (!mounted) return;
      _savedPositionMs = saved?.positionInt ?? 0;

      MediaKit.ensureInitialized();
      final player = Player();
      final controller = VideoController(player);

      _durationSub = player.stream.duration.listen((duration) {
        if (_didResumeSeek || duration <= Duration.zero) return;
        _didResumeSeek = true;
        if (_savedPositionMs > 0 &&
            _savedPositionMs < duration.inMilliseconds - _resumeEndMarginMs) {
          unawaited(player.seek(Duration(milliseconds: _savedPositionMs)));
        }
      });

      _errorSub = player.stream.error.listen((message) {
        if (!mounted || message.isEmpty) return;
        setState(() {
          _error = message;
        });
      });

      await player.open(Media(widget.mediaUri));

      _saveTimer = Timer.periodic(_saveInterval, (_) {
        unawaited(_persistProgress());
      });

      if (!mounted) {
        await player.dispose();
        return;
      }

      setState(() {
        _player = player;
        _controller = controller;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
      });
    }
  }

  Future<void> _persistProgress() async {
    final player = _player;
    if (player == null) return;
    final durationMs = player.state.duration.inMilliseconds;
    if (durationMs <= 0) return;
    final positionMs =
        player.state.position.inMilliseconds.clamp(0, durationMs);
    final progress = ReadingProgress.compute(
      chatId: widget.chatId,
      messageId: widget.entry.messageId,
      kind: ViewerKind.video,
      positionInt: positionMs,
      totalInt: durationMs,
    );
    await widget.progressDb.upsertReadingProgress(progress);
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    unawaited(_durationSub?.cancel());
    unawaited(_errorSub?.cancel());
    final player = _player;
    final onDisposeAsync = widget.onDisposeAsync;
    if (player != null) {
      final durationMs = player.state.duration.inMilliseconds;
      if (durationMs > 0) {
        final positionMs =
            player.state.position.inMilliseconds.clamp(0, durationMs);
        unawaited(
          widget.progressDb.upsertReadingProgress(
            ReadingProgress.compute(
              chatId: widget.chatId,
              messageId: widget.entry.messageId,
              kind: ViewerKind.video,
              positionInt: positionMs,
              totalInt: durationMs,
            ),
          ),
        );
      }
      final disposeFuture = player.dispose();
      if (onDisposeAsync != null) {
        unawaited(disposeFuture.whenComplete(onDisposeAsync));
      } else {
        unawaited(disposeFuture);
      }
    } else if (onDisposeAsync != null) {
      unawaited(onDisposeAsync());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final title = widget.displayTitle ?? widget.entry.name;

    if (_error != null) {
      return Scaffold(
        appBar: AppBar(title: Text(title)),
        body: Center(
          child: Card(
            margin: const EdgeInsets.all(24),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.error_outline,
                    size: 48,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    settings.t('reader_video_error_title'),
                    style: theme.textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _error!,
                    style: theme.textTheme.bodyMedium?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                    textAlign: TextAlign.center,
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    final controller = _controller;
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      backgroundColor: Colors.black,
      body: controller == null
          ? const Center(child: CircularProgressIndicator())
          : Center(child: Video(controller: controller)),
    );
  }
}
