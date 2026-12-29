import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/reading_progress.dart';
import '../../models/vault_entry.dart';
import '../../providers/app_settings_provider.dart';
import '../../services/index_db.dart';
import '../../services/readers/cbz_book.dart';
import '../../utils/file_viewer_kind.dart';

/// In-app `.cbz` comic reader supporting Webtoon vertical scroll and Paged
/// horizontal modes, pinch/button zoom, page slider, and debounced progress saving.
class CbzReaderScreen extends StatefulWidget {
  final int chatId;
  final VaultEntry entry;
  final String localPath;
  final IndexDb progressDb;
  final CbzBook? preloadedBook;

  const CbzReaderScreen({
    super.key,
    required this.chatId,
    required this.entry,
    required this.localPath,
    required this.progressDb,
    this.preloadedBook,
  });

  @override
  State<CbzReaderScreen> createState() => _CbzReaderScreenState();
}

class _CbzReaderScreenState extends State<CbzReaderScreen> {
  static const double _minZoom = 1.0;
  static const double _maxZoom = 4.0;
  static const double _zoomStep = 0.25;
  static const Duration _saveDebounce = Duration(milliseconds: 400);

  CbzBook? _book;
  bool _ownsBook = false;
  bool _loading = true;
  String? _error;

  int _currentPage = 0;
  bool _isPaged = false;
  bool _showChrome = true;
  double _zoomScale = 1.0;
  bool _progressDirty = false;
  bool _didInitScroll = false;

  Timer? _saveTimer;
  final ScrollController _webtoonController = ScrollController();
  PageController _pageController = PageController();
  final Map<int, Future<Uint8List>> _pageFutures = <int, Future<Uint8List>>{};
  final TransformationController _pagedTransformController =
      TransformationController();
  final TransformationController _webtoonTransformController =
      TransformationController();

  @override
  void initState() {
    super.initState();
    _pagedTransformController.addListener(_onTransformChanged);
    _webtoonTransformController.addListener(_onTransformChanged);
    _webtoonController.addListener(_onWebtoonScroll);
    _initReader();
  }

  Future<void> _initReader() async {
    try {
      final savedProgress = await widget.progressDb.getReadingProgress(
        widget.chatId,
        widget.entry.messageId,
      );

      final CbzBook book;
      if (widget.preloadedBook != null) {
        book = widget.preloadedBook!;
        _ownsBook = false;
      } else {
        book = await CbzBook.openFile(widget.localPath);
        _ownsBook = true;
      }

      if (!mounted) {
        if (_ownsBook) await book.close();
        return;
      }

      final maxIdx = math.max(0, book.pageCount - 1);
      final initialPage = (savedProgress?.positionInt ?? 0).clamp(0, maxIdx);
      final initialPaged = (savedProgress?.secondaryInt ?? 0) == 1;

      _pageController.dispose();
      _pageController = PageController(initialPage: initialPage);

      setState(() {
        _book = book;
        _currentPage = initialPage;
        _isPaged = initialPaged;
        _loading = false;
      });

      unawaited(_prefetchAround(initialPage));
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _didInitScroll) return;
        _didInitScroll = true;
        if (!_isPaged && initialPage > 0) {
          _jumpWebtoonToPage(initialPage);
        }
      });
    } on CbzFormatException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _loading = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '$e';
        _loading = false;
      });
    }
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    if (_progressDirty) {
      unawaited(_persistProgressNow());
    }
    _pagedTransformController.removeListener(_onTransformChanged);
    _webtoonTransformController.removeListener(_onTransformChanged);
    _pagedTransformController.dispose();
    _webtoonTransformController.dispose();
    _webtoonController.removeListener(_onWebtoonScroll);
    _webtoonController.dispose();
    _pageController.dispose();
    if (_ownsBook) {
      unawaited(_book?.close());
    }
    super.dispose();
  }

  void _onTransformChanged() {
    final controller =
        _isPaged ? _pagedTransformController : _webtoonTransformController;
    final scale = controller.value.getMaxScaleOnAxis();
    if ((scale - _zoomScale).abs() > 0.01 && mounted) {
      setState(() {
        _zoomScale = scale.clamp(_minZoom, _maxZoom).toDouble();
      });
    }
  }

  void _onWebtoonScroll() {
    final book = _book;
    if (book == null || book.pageCount <= 1 || _isPaged) return;
    if (!_webtoonController.hasClients) return;
    final position = _webtoonController.position;
    if (position.maxScrollExtent <= 0) return;

    final ratio = (position.pixels / position.maxScrollExtent).clamp(0.0, 1.0);
    final nextPage =
        (ratio * (book.pageCount - 1)).round().clamp(0, book.pageCount - 1);
    if (nextPage != _currentPage) {
      setState(() {
        _currentPage = nextPage;
      });
      unawaited(_prefetchAround(nextPage));
      _scheduleSave();
    }
  }

  Future<Uint8List> _pageBytesFuture(int pageIndex) {
    final book = _book!;
    return _pageFutures.putIfAbsent(pageIndex, () => book.getPageBytes(pageIndex));
  }

  Future<void> _prefetchAround(int pageIndex) async {
    final book = _book;
    if (book == null) return;
    try {
      await book.prefetchAround(pageIndex, radius: 2);
    } catch (_) {
      // Individual page tiles surface their own error states.
    }
  }

  void _scheduleSave() {
    _progressDirty = true;
    _saveTimer?.cancel();
    _saveTimer = Timer(_saveDebounce, () {
      unawaited(_persistProgressNow());
    });
  }

  Future<void> _persistProgressNow() async {
    final book = _book;
    if (book == null || book.pageCount <= 0) return;
    _progressDirty = false;
    final progress = ReadingProgress.compute(
      chatId: widget.chatId,
      messageId: widget.entry.messageId,
      kind: ViewerKind.comic,
      positionInt: _currentPage,
      secondaryInt: _isPaged ? 1 : 0,
      totalInt: book.pageCount,
    );
    await widget.progressDb.upsertReadingProgress(progress);
  }

  void _setMode(bool paged) {
    if (_isPaged == paged) return;
    final targetPage = _currentPage;
    _resetZoom();
    setState(() {
      _isPaged = paged;
    });
    if (paged) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || !_pageController.hasClients) return;
        _pageController.jumpToPage(targetPage);
      });
    } else {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        _jumpWebtoonToPage(targetPage);
      });
    }
    _scheduleSave();
  }

  void _jumpToPage(int pageIndex) {
    final book = _book;
    if (book == null || book.pageCount == 0) return;
    final clamped = pageIndex.clamp(0, book.pageCount - 1);
    setState(() {
      _currentPage = clamped;
    });
    _resetZoom();
    if (_isPaged) {
      if (_pageController.hasClients) {
        _pageController.jumpToPage(clamped);
      }
    } else {
      _jumpWebtoonToPage(clamped);
    }
    unawaited(_prefetchAround(clamped));
    _scheduleSave();
  }

  void _jumpWebtoonToPage(int pageIndex) {
    final book = _book;
    if (book == null || book.pageCount <= 1 || !_webtoonController.hasClients) {
      return;
    }
    final maxExtent = _webtoonController.position.maxScrollExtent;
    if (maxExtent <= 0) return;
    final offset = maxExtent * (pageIndex / (book.pageCount - 1));
    _webtoonController.jumpTo(offset.clamp(0.0, maxExtent));
  }

  void _applyZoom(double targetScale) {
    final clamped = targetScale.clamp(_minZoom, _maxZoom).toDouble();
    final matrix = Matrix4.identity()
      ..scaleByDouble(clamped, clamped, clamped, 1.0);
    if (_isPaged) {
      _pagedTransformController.value = matrix;
    } else {
      _webtoonTransformController.value = matrix;
    }
    setState(() {
      _zoomScale = clamped;
    });
  }

  void _resetZoom() {
    _pagedTransformController.value = Matrix4.identity();
    _webtoonTransformController.value = Matrix4.identity();
    if (_zoomScale != 1.0) {
      setState(() {
        _zoomScale = 1.0;
      });
    }
  }

  void _toggleChrome() {
    setState(() {
      _showChrome = !_showChrome;
    });
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final book = _book;

    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.entry.name)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (_error != null || book == null || book.pageCount == 0) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.entry.name)),
        body: Center(
          child: Card(
            margin: const EdgeInsets.all(24),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    Icons.broken_image_outlined,
                    size: 48,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    settings.t('reader_cbz_error_title'),
                    style: theme.textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _error ?? settings.t('reader_cbz_empty'),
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

    final pageCount = book.pageCount;
    final zoomPercent = (_zoomScale * 100).round();

    return Scaffold(
      appBar: _showChrome
          ? AppBar(
              title: Text(
                widget.entry.name,
                overflow: TextOverflow.ellipsis,
              ),
              actions: [
                TextButton(
                  onPressed: () => _setMode(false),
                  style: TextButton.styleFrom(
                    foregroundColor: !_isPaged
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  child: Text(settings.t('reader_cbz_mode_webtoon')),
                ),
                TextButton(
                  onPressed: () => _setMode(true),
                  style: TextButton.styleFrom(
                    foregroundColor: _isPaged
                        ? theme.colorScheme.primary
                        : theme.colorScheme.onSurfaceVariant,
                  ),
                  child: Text(settings.t('reader_cbz_mode_paged')),
                ),
                const SizedBox(width: 4),
              ],
            )
          : null,
      body: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _toggleChrome,
        child: _isPaged
            ? PageView.builder(
                controller: _pageController,
                physics: _zoomScale > 1.05
                    ? const NeverScrollableScrollPhysics()
                    : const PageScrollPhysics(),
                itemCount: pageCount,
                onPageChanged: (index) {
                  _resetZoom();
                  setState(() {
                    _currentPage = index;
                  });
                  unawaited(_prefetchAround(index));
                  _scheduleSave();
                },
                itemBuilder: (context, index) {
                  return InteractiveViewer(
                    transformationController: _pagedTransformController,
                    minScale: _minZoom,
                    maxScale: _maxZoom,
                    child: Center(
                      child: _CbzPageImage(
                        future: _pageBytesFuture(index),
                        fit: BoxFit.contain,
                      ),
                    ),
                  );
                },
              )
            : InteractiveViewer(
                transformationController: _webtoonTransformController,
                minScale: _minZoom,
                maxScale: _maxZoom,
                child: ListView.builder(
                  controller: _webtoonController,
                  itemCount: pageCount,
                  itemBuilder: (context, index) {
                    return _CbzPageImage(
                      future: _pageBytesFuture(index),
                      fit: BoxFit.fitWidth,
                    );
                  },
                ),
              ),
      ),
      bottomNavigationBar: _showChrome
          ? SafeArea(
              top: false,
              child: Material(
                elevation: 2,
                color: theme.colorScheme.surface,
                child: Padding(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text(
                            settings.t('reader_cbz_page_label', {
                              'current': '${_currentPage + 1}',
                              'total': '$pageCount',
                            }),
                            style: theme.textTheme.labelMedium,
                          ),
                          const Spacer(),
                          IconButton(
                            icon: const Icon(Icons.remove),
                            tooltip: settings.t('reader_cbz_zoom_out'),
                            visualDensity: VisualDensity.compact,
                            onPressed: _zoomScale <= _minZoom
                                ? null
                                : () => _applyZoom(_zoomScale - _zoomStep),
                          ),
                          TextButton(
                            onPressed: _resetZoom,
                            style: TextButton.styleFrom(
                              minimumSize: const Size(48, 32),
                              padding: const EdgeInsets.symmetric(horizontal: 6),
                            ),
                            child: Text('$zoomPercent%'),
                          ),
                          IconButton(
                            icon: const Icon(Icons.add),
                            tooltip: settings.t('reader_cbz_zoom_in'),
                            visualDensity: VisualDensity.compact,
                            onPressed: _zoomScale >= _maxZoom
                                ? null
                                : () => _applyZoom(_zoomScale + _zoomStep),
                          ),
                        ],
                      ),
                      if (pageCount > 1)
                        Slider(
                          min: 0,
                          max: (pageCount - 1).toDouble(),
                          divisions: pageCount - 1,
                          value: _currentPage
                              .clamp(0, pageCount - 1)
                              .toDouble(),
                          onChanged: (value) {
                            final target = value.round();
                            setState(() {
                              _currentPage = target;
                            });
                          },
                          onChangeEnd: (value) {
                            _jumpToPage(value.round());
                          },
                        ),
                    ],
                  ),
                ),
              ),
            )
          : null,
    );
  }
}

class _CbzPageImage extends StatelessWidget {
  final Future<Uint8List> future;
  final BoxFit fit;

  const _CbzPageImage({
    required this.future,
    required this.fit,
  });

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<Uint8List>(
      future: future,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const SizedBox(
            height: 280,
            child: Center(child: CircularProgressIndicator()),
          );
        }
        if (snapshot.hasError || !snapshot.hasData) {
          return const SizedBox(
            height: 200,
            child: Center(child: Icon(Icons.broken_image_outlined, size: 40)),
          );
        }
        return Image.memory(
          snapshot.data!,
          fit: fit,
          gaplessPlayback: true,
        );
      },
    );
  }
}
