import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';

import '../services/cover_cache_service.dart';

/// Displays a cached or lazily-fetched Telegram cover thumbnail without
/// polluting the user-visible `TransferQueue`.
class VaultCoverThumbnail extends StatefulWidget {
  final int chatId;
  final int messageId;
  final String? initialLocalPath;
  final CoverCacheService? coverService;
  final Widget placeholder;
  final BoxFit fit;

  const VaultCoverThumbnail({
    super.key,
    required this.chatId,
    required this.messageId,
    this.initialLocalPath,
    this.coverService,
    required this.placeholder,
    this.fit = BoxFit.cover,
  });

  @override
  State<VaultCoverThumbnail> createState() => _VaultCoverThumbnailState();
}

class _VaultCoverThumbnailState extends State<VaultCoverThumbnail> {
  String? _path;
  int _gen = 0;
  StreamSubscription<({int chatId, int messageId, String path})>? _cacheSub;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(VaultCoverThumbnail oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.chatId != widget.chatId ||
        oldWidget.messageId != widget.messageId ||
        oldWidget.initialLocalPath != widget.initialLocalPath ||
        oldWidget.coverService != widget.coverService) {
      _resolve();
    }
  }

  void _cancelCacheSub() {
    _cacheSub?.cancel();
    _cacheSub = null;
  }

  void _listenForCache(CoverCacheService svc, int gen) {
    _cancelCacheSub();
    _cacheSub = svc.onCoverCached.stream.listen((event) {
      if (!mounted || gen != _gen) return;
      if (event.chatId == widget.chatId && event.messageId == widget.messageId) {
        _cancelCacheSub();
        setState(() => _path = event.path);
      }
    });
  }

  void _resolve() {
    final gen = ++_gen;
    _cancelCacheSub();
    final existing = widget.initialLocalPath;
    if (existing != null && existing.isNotEmpty && File(existing).existsSync()) {
      _path = existing;
      return;
    }
    final svc = widget.coverService;
    if (svc == null || widget.chatId == 0 || widget.messageId <= 0) {
      _path = null;
      return;
    }
    final syncPath = svc.getCachedPathSync(
      widget.chatId,
      widget.messageId,
      existingLocalPath: existing,
    );
    _path = syncPath;
    if (syncPath != null) return;

    _listenForCache(svc, gen);
    svc
        .getCoverPath(
      chatId: widget.chatId,
      messageId: widget.messageId,
      existingLocalPath: existing,
    )
        .then((resolved) {
      if (!mounted || gen != _gen || resolved == null) return;
      _cancelCacheSub();
      setState(() => _path = resolved);
    });
  }

  @override
  void dispose() {
    _gen++;
    _cancelCacheSub();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final path = _path;
    if (path == null || path.isEmpty) return widget.placeholder;
    return Image.file(
      File(path),
      fit: widget.fit,
      cacheWidth: 360,
      gaplessPlayback: true,
      errorBuilder: (_, __, ___) => widget.placeholder,
    );
  }
}
