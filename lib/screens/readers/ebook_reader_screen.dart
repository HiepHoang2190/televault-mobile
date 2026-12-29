import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../../models/ebook_document.dart';
import '../../models/reading_progress.dart';
import '../../models/vault_entry.dart';
import '../../providers/app_settings_provider.dart';
import '../../services/index_db.dart';
import '../../services/readers/ebook_loader.dart';
import '../../utils/file_viewer_kind.dart';

/// In-app ebook reader for `.epub`, `.mobi`, and `.azw3` documents.
class EbookReaderScreen extends StatefulWidget {
  final int chatId;
  final VaultEntry entry;
  final String localPath;
  final IndexDb progressDb;
  final EbookDocument? preloadedDoc;

  const EbookReaderScreen({
    super.key,
    required this.chatId,
    required this.entry,
    required this.localPath,
    required this.progressDb,
    this.preloadedDoc,
  });

  @override
  State<EbookReaderScreen> createState() => _EbookReaderScreenState();
}

class _EbookReaderScreenState extends State<EbookReaderScreen> {
  static const double _wideBreakpoint = 640.0;
  static const Duration _saveDebounce = Duration(milliseconds: 400);
  static const Color _sepiaBg = Color(0xFFF5ECD9);
  static const Color _sepiaFg = Color(0xFF3C2F1E);
  static const Color _nightBg = Color(0xFF14171F);
  static const Color _nightFg = Color(0xFFD8DEE9);

  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final ScrollController _scrollController = ScrollController();

  EbookDocument? _doc;
  bool _loading = true;
  DrmProtectedBookException? _drmError;
  String? _error;

  ReaderPreferences _prefs = const ReaderPreferences();
  int _chapterIndex = 0;
  int _blockIndex = 0;
  bool _showWideToc = false;
  bool _progressDirty = false;
  bool _didInitScroll = false;
  Timer? _saveTimer;

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
    _initReader();
  }

  Future<void> _initReader() async {
    try {
      final prefs = await widget.progressDb.getReaderPreferences();
      final savedProgress = await widget.progressDb.getReadingProgress(
        widget.chatId,
        widget.entry.messageId,
      );
      final doc =
          widget.preloadedDoc ?? await loadEbookFromFile(widget.localPath);

      if (!mounted) return;

      final maxChapter = math.max(0, doc.chapters.length - 1);
      final initialChapter = (savedProgress?.positionInt ?? 0).clamp(0, maxChapter);
      final chapter =
          doc.chapters.isNotEmpty ? doc.chapters[initialChapter] : null;
      final maxBlock =
          chapter == null ? 0 : math.max(0, chapter.blocks.length - 1);
      final initialBlock = (savedProgress?.secondaryInt ?? 0).clamp(0, maxBlock);

      setState(() {
        _prefs = prefs;
        _doc = doc;
        _chapterIndex = initialChapter;
        _blockIndex = initialBlock;
        _loading = false;
      });

      final blocks = chapter?.blocks ?? const <EbookBlock>[];
      if (initialBlock > 0 && blocks.length > 1) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (!mounted || _didInitScroll || !_scrollController.hasClients) return;
          _didInitScroll = true;
          final maxExtent = _scrollController.position.maxScrollExtent;
          if (maxExtent > 0) {
            final offset = maxExtent * (initialBlock / (blocks.length - 1));
            _scrollController.jumpTo(offset.clamp(0.0, maxExtent));
          }
        });
      }
    } on DrmProtectedBookException catch (e) {
      if (!mounted) return;
      setState(() {
        _drmError = e;
        _loading = false;
      });
    } on EbookFormatException catch (e) {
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
    _scrollController.removeListener(_onScroll);
    _scrollController.dispose();
    super.dispose();
  }

  void _onScroll() {
    final doc = _doc;
    if (doc == null || doc.chapters.isEmpty || !_scrollController.hasClients) {
      return;
    }
    final blocks = doc.chapters[_chapterIndex].blocks;
    if (blocks.length <= 1) return;
    final position = _scrollController.position;
    if (position.maxScrollExtent <= 0) return;

    final ratio = (position.pixels / position.maxScrollExtent).clamp(0.0, 1.0);
    final nextBlock =
        (ratio * (blocks.length - 1)).round().clamp(0, blocks.length - 1);
    if (nextBlock != _blockIndex) {
      _blockIndex = nextBlock;
      _scheduleSave();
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
    final doc = _doc;
    if (doc == null || doc.chapters.isEmpty) return;
    _progressDirty = false;
    final progress = ReadingProgress.compute(
      chatId: widget.chatId,
      messageId: widget.entry.messageId,
      kind: ViewerKind.ebook,
      positionInt: _chapterIndex,
      secondaryInt: _blockIndex,
      totalInt: doc.chapters.length,
    );
    await widget.progressDb.upsertReadingProgress(progress);
  }

  Future<void> _updatePrefs(ReaderPreferences next) async {
    setState(() {
      _prefs = next;
    });
    await widget.progressDb.setReaderPreferences(next);
  }

  void _goToChapter(int index) {
    final doc = _doc;
    if (doc == null || doc.chapters.isEmpty) return;
    final clamped = index.clamp(0, doc.chapters.length - 1);
    setState(() {
      _chapterIndex = clamped;
      _blockIndex = 0;
    });
    if (_scrollController.hasClients) {
      _scrollController.jumpTo(0);
    }
    _scheduleSave();
  }

  void _toggleToc(bool isWide) {
    if (isWide) {
      setState(() {
        _showWideToc = !_showWideToc;
      });
    } else {
      _scaffoldKey.currentState?.openDrawer();
    }
  }

  ({Color background, Color foreground, Color subtle}) _resolveColors(
    BuildContext context,
  ) {
    final scheme = Theme.of(context).colorScheme;
    return switch (_prefs.theme) {
      ReaderSurfaceTheme.sepia => (
          background: _sepiaBg,
          foreground: _sepiaFg,
          subtle: _sepiaFg.withValues(alpha: 0.72),
        ),
      ReaderSurfaceTheme.night => (
          background: _nightBg,
          foreground: _nightFg,
          subtle: _nightFg.withValues(alpha: 0.72),
        ),
      ReaderSurfaceTheme.system => (
          background: scheme.surface,
          foreground: scheme.onSurface,
          subtle: scheme.onSurfaceVariant,
        ),
    };
  }

  Widget _buildTocList(
    EbookDocument doc,
    AppSettingsProvider settings, {
    required bool closeDrawerOnTap,
  }) {
    final colors = _resolveColors(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
          child: Text(
            settings.t('reader_ebook_toc'),
            style: Theme.of(context).textTheme.titleMedium?.copyWith(
                  color: colors.foreground,
                  fontWeight: FontWeight.w600,
                ),
          ),
        ),
        const Divider(height: 1),
        Expanded(
          child: ListView.builder(
            itemCount: doc.chapters.length,
            itemBuilder: (context, index) {
              final chapter = doc.chapters[index];
              final selected = index == _chapterIndex;
              return ListTile(
                dense: true,
                selected: selected,
                title: Text(
                  chapter.title,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: selected
                        ? Theme.of(context).colorScheme.primary
                        : colors.foreground,
                    fontWeight: selected ? FontWeight.w600 : FontWeight.normal,
                  ),
                ),
                onTap: () {
                  _goToChapter(index);
                  if (closeDrawerOnTap) {
                    Navigator.of(context).maybePop();
                  }
                },
              );
            },
          ),
        ),
      ],
    );
  }

  Widget _buildBlock(
    EbookBlock block,
    EbookDocument doc,
    Color foreground,
  ) {
    final fontSize = _prefs.fontSize;
    return switch (block) {
      EbookHeadingBlock() => Padding(
          padding: const EdgeInsets.only(top: 18, bottom: 10),
          child: Text(
            block.text,
            style: TextStyle(
              color: foreground,
              fontSize: fontSize + math.max(2, (7 - block.level) * 2),
              fontWeight: FontWeight.bold,
              height: 1.3,
            ),
          ),
        ),
      EbookParagraphBlock() => Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Text.rich(
            TextSpan(
              children: [
                for (final span in block.spans)
                  TextSpan(
                    text: span.text,
                    style: TextStyle(
                      color: foreground,
                      fontSize: fontSize,
                      height: 1.65,
                      fontWeight:
                          span.bold ? FontWeight.bold : FontWeight.normal,
                      fontStyle:
                          span.italic ? FontStyle.italic : FontStyle.normal,
                    ),
                  ),
              ],
            ),
          ),
        ),
      EbookImageBlock() => () {
          final bytes = doc.images[block.imageKey];
          if (bytes == null) return const SizedBox.shrink();
          return Padding(
            padding: const EdgeInsets.symmetric(vertical: 12),
            child: Center(
              child: Image.memory(
                bytes,
                fit: BoxFit.contain,
                semanticLabel: block.alt,
              ),
            ),
          );
        }(),
      EbookDividerBlock() => Padding(
          padding: const EdgeInsets.symmetric(vertical: 16),
          child: Divider(color: foreground.withValues(alpha: 0.25)),
        ),
    };
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final colors = _resolveColors(context);

    if (_loading) {
      return Scaffold(
        appBar: AppBar(title: Text(widget.entry.name)),
        body: const Center(child: CircularProgressIndicator()),
      );
    }

    if (_drmError != null) {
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
                    Icons.lock_outline,
                    size: 48,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    settings.t('reader_ebook_drm_title'),
                    style: theme.textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    settings.t('reader_ebook_drm_body', {
                      'format': _drmError!.format,
                    }),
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

    final doc = _doc;
    if (_error != null || doc == null || doc.chapters.isEmpty) {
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
                    Icons.menu_book_outlined,
                    size: 48,
                    color: theme.colorScheme.error,
                  ),
                  const SizedBox(height: 12),
                  Text(
                    settings.t('reader_ebook_error_title'),
                    style: theme.textTheme.titleMedium,
                    textAlign: TextAlign.center,
                  ),
                  const SizedBox(height: 8),
                  Text(
                    _error ?? settings.t('reader_ebook_empty'),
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

    final isWide = MediaQuery.sizeOf(context).width >= _wideBreakpoint;
    final chapter = doc.chapters[_chapterIndex];
    final chapterCount = doc.chapters.length;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: colors.background,
      drawer: isWide
          ? null
          : Drawer(
              backgroundColor: colors.background,
              child: SafeArea(
                child: _buildTocList(doc, settings, closeDrawerOnTap: true),
              ),
            ),
      appBar: AppBar(
        backgroundColor: colors.background,
        foregroundColor: colors.foreground,
        surfaceTintColor: Colors.transparent,
        title: Text(
          doc.title.isNotEmpty ? doc.title : widget.entry.name,
          overflow: TextOverflow.ellipsis,
        ),
        actions: [
          IconButton(
            icon: const Icon(Icons.list),
            tooltip: settings.t('reader_ebook_toc'),
            onPressed: () => _toggleToc(isWide),
          ),
        ],
      ),
      body: Row(
        children: [
          if (isWide && _showWideToc)
            SizedBox(
              width: 260,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: colors.background,
                  border: Border(
                    right: BorderSide(
                      color: colors.foreground.withValues(alpha: 0.12),
                    ),
                  ),
                ),
                child: _buildTocList(doc, settings, closeDrawerOnTap: false),
              ),
            ),
          Expanded(
            child: ListView.builder(
              controller: _scrollController,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
              itemCount: chapter.blocks.length,
              itemBuilder: (context, index) => _buildBlock(
                chapter.blocks[index],
                doc,
                colors.foreground,
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: colors.background,
            border: Border(
              top: BorderSide(
                color: colors.foreground.withValues(alpha: 0.12),
              ),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton(
                        tooltip: settings.t('reader_ebook_font_smaller'),
                        icon: Text(
                          'A-',
                          style: TextStyle(
                            color: colors.foreground,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: _prefs.fontSize <= ReaderPreferences.minFontSize
                            ? null
                            : () => unawaited(
                                  _updatePrefs(
                                    _prefs.copyWith(fontSize: _prefs.fontSize - 1),
                                  ),
                                ),
                      ),
                      Text(
                        '${_prefs.fontSize.round()}px',
                        style: TextStyle(
                          color: colors.subtle,
                          fontSize: 12,
                        ),
                      ),
                      IconButton(
                        tooltip: settings.t('reader_ebook_font_larger'),
                        icon: Text(
                          'A+',
                          style: TextStyle(
                            color: colors.foreground,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                        onPressed: _prefs.fontSize >= ReaderPreferences.maxFontSize
                            ? null
                            : () => unawaited(
                                  _updatePrefs(
                                    _prefs.copyWith(fontSize: _prefs.fontSize + 1),
                                  ),
                                ),
                      ),
                      const SizedBox(width: 8),
                      for (final option in ReaderSurfaceTheme.values)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 2),
                          child: ChoiceChip(
                            label: Text(
                              switch (option) {
                                ReaderSurfaceTheme.system =>
                                  settings.t('reader_ebook_theme_system'),
                                ReaderSurfaceTheme.sepia =>
                                  settings.t('reader_ebook_theme_sepia'),
                                ReaderSurfaceTheme.night =>
                                  settings.t('reader_ebook_theme_night'),
                              },
                            ),
                            selected: _prefs.theme == option,
                            visualDensity: VisualDensity.compact,
                            onSelected: (_) => unawaited(
                              _updatePrefs(_prefs.copyWith(theme: option)),
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Row(
                  children: [
                    IconButton(
                      icon: Icon(
                        Icons.chevron_left,
                        color: _chapterIndex > 0
                            ? colors.foreground
                            : colors.subtle.withValues(alpha: 0.4),
                      ),
                      tooltip: settings.t('reader_ebook_prev_chapter'),
                      onPressed: _chapterIndex > 0
                          ? () => _goToChapter(_chapterIndex - 1)
                          : null,
                    ),
                    Expanded(
                      child: Text(
                        settings.t('reader_ebook_chapter_of', {
                          'current': '${_chapterIndex + 1}',
                          'total': '$chapterCount',
                        }),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: colors.subtle,
                          fontSize: 12,
                        ),
                      ),
                    ),
                    IconButton(
                      icon: Icon(
                        Icons.chevron_right,
                        color: _chapterIndex < chapterCount - 1
                            ? colors.foreground
                            : colors.subtle.withValues(alpha: 0.4),
                      ),
                      tooltip: settings.t('reader_ebook_next_chapter'),
                      onPressed: _chapterIndex < chapterCount - 1
                          ? () => _goToChapter(_chapterIndex + 1)
                          : null,
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
