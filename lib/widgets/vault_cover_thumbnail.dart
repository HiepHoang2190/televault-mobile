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
  Timer? _deferTimer;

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

  void _cancelPending() {
    _cacheSub?.cancel();
    _cacheSub = null;
    _deferTimer?.cancel();
    _deferTimer = null;
  }

  void _listenForCache(CoverCacheService svc, int gen) {
    _cacheSub?.cancel();
    _cacheSub = svc.onCoverCached.stream.listen((event) {
      if (!mounted || gen != _gen) return;
      if (event.chatId == widget.chatId && event.messageId == widget.messageId) {
        _cacheSub?.cancel();
        _cacheSub = null;
        setState(() => _path = event.path);
      }
    });
  }

  void _startFetch(CoverCacheService svc, int gen, String? existing) {
    if (!mounted || gen != _gen) return;
    _listenForCache(svc, gen);
    svc
        .getCoverPath(
      chatId: widget.chatId,
      messageId: widget.messageId,
      existingLocalPath: existing,
      isCancelled: () => !mounted || gen != _gen,
    )
        .then((resolved) {
      if (!mounted || gen != _gen || resolved == null) return;
      _cacheSub?.cancel();
      _cacheSub = null;
      setState(() => _path = resolved);
    });
  }

  void _resolve() {
    final gen = ++_gen;
    _cancelPending();

    final svc = widget.coverService;
    final existing = widget.initialLocalPath;

    // Zero-I/O fast path for covers already cached in memory.
    final memHit = svc?.getMemoryCachedPath(widget.chatId, widget.messageId);
    if (memHit != null) {
      _path = memHit;
      return;
    }

    _path = null;

    if (svc == null || widget.chatId == 0 || widget.messageId <= 0) {
      if (existing != null && existing.isNotEmpty) {
        File(existing).exists().then((exists) {
          if (!mounted || gen != _gen || !exists) return;
          setState(() => _path = existing);
        });
      }
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || gen != _gen) return;
      if (Scrollable.recommendDeferredLoadingForContext(context)) {
        _deferTimer = Timer(const Duration(milliseconds: 90), () {
          _deferTimer = null;
          _startFetch(svc, gen, existing);
        });
      } else {
        _startFetch(svc, gen, existing);
      }
    });
  }

  @override
  void dispose() {
    _gen++;
    _cancelPending();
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
