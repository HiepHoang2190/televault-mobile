import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/ebook_document.dart';
import 'package:televault/models/reading_progress.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/screens/readers/cbz_reader_screen.dart';
import 'package:televault/screens/readers/ebook_reader_screen.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/readers/cbz_book.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/utils/file_viewer_kind.dart';

import '../helpers/test_db.dart';

/// Minimal valid 1×1 transparent PNG.
final Uint8List _kTinyPng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A,
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52,
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41,
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE,
  0x42, 0x60, 0x82,
]);

Future<File> _writeTestCbz(Directory dir, {int pages = 3}) async {
  final archive = Archive();
  for (var i = 1; i <= pages; i++) {
    archive.addFile(ArchiveFile('page_$i.png', _kTinyPng.length, _kTinyPng));
  }
  final bytes = ZipEncoder().encode(archive);
  final file = File('${dir.path}/sample.cbz');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Future<File> _writeDrmEpub(Directory dir) async {
  const encryptionXml = '''<?xml version="1.0" encoding="UTF-8"?>
<encryption xmlns="urn:oasis:names:tc:opendocument:xmlns:container"
            xmlns:enc="http://www.w3.org/2001/04/xmlenc#">
  <enc:EncryptedData>
    <enc:EncryptionMethod Algorithm="http://www.w3.org/2001/04/xmlenc#aes128-cbc"/>
    <enc:CipherData>
      <enc:CipherReference URI="OEBPS/ch1.xhtml"/>
    </enc:CipherData>
  </enc:EncryptedData>
</encryption>''';

  const containerXml = '''<?xml version="1.0" encoding="UTF-8"?>
<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
  <rootfiles>
    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
  </rootfiles>
</container>''';

  final archive = Archive()
    ..addFile(ArchiveFile(
      'META-INF/container.xml',
      utf8.encode(containerXml).length,
      utf8.encode(containerXml),
    ))
    ..addFile(ArchiveFile(
      'META-INF/encryption.xml',
      utf8.encode(encryptionXml).length,
      utf8.encode(encryptionXml),
    ));

  final bytes = ZipEncoder().encode(archive);
  final file = File('${dir.path}/drm_book.epub');
  await file.writeAsBytes(bytes, flush: true);
  return file;
}

Widget _wrapWithSettings(Widget child) {
  final settings = AppSettingsProvider()..locale = AppLocale.en;
  return ChangeNotifierProvider<AppSettingsProvider>.value(
    value: settings,
    child: MaterialApp(home: child),
  );
}

EbookDocument _sampleEbook() => const EbookDocument(
      title: 'Dune Test',
      author: 'Frank Herbert',
      images: {},
      chapters: [
        EbookChapter(
          title: 'Chapter One',
          blocks: [
            EbookHeadingBlock(1, 'Chapter One'),
            EbookParagraphBlock([
              EbookInlineSpan(text: 'Alpha opening paragraph.'),
            ]),
          ],
        ),
        EbookChapter(
          title: 'Chapter Two',
          blocks: [
            EbookHeadingBlock(1, 'Chapter Two'),
            EbookParagraphBlock([
              EbookInlineSpan(text: 'Beta middle paragraph. ', bold: true),
              EbookInlineSpan(text: 'With italic note.', italic: true),
            ]),
            EbookDividerBlock(),
          ],
        ),
        EbookChapter(
          title: 'Chapter Three',
          blocks: [
            EbookHeadingBlock(1, 'Chapter Three'),
            EbookParagraphBlock([
              EbookInlineSpan(text: 'Gamma closing paragraph.'),
            ]),
          ],
        ),
      ],
    );

VaultEntry _entry(int messageId, String path) => VaultEntry(
      messageId: messageId,
      path: path,
      size: 1024,
      sha256: 'sha-$messageId',
      mtime: DateTime.utc(2026, 12, 1),
    );

Future<void> _pumpUntilFound(
  WidgetTester tester,
  Finder finder, {
  int maxAttempts = 40,
}) async {
  for (var i = 0; i < maxAttempts; i++) {
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 25)));
    await tester.pump();
    if (finder.evaluate().isNotEmpty) return;
  }
}

void main() {
  late String dbPath;
  late IndexDb db;
  late Directory tempDir;

  setUp(() async {
    sqfliteFfiInit();
    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    tempDir = await Directory.systemTemp.createTemp('televault_readers_test_');
  });

  tearDown(() async {
    await db.close();
    await deleteTestDb(dbPath);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  group('CbzReaderScreen', () {
    testWidgets(
      'opens at saved page, toggles Webtoon/Paged mode, updates slider label and persists progress',
      (tester) async {
        const chatId = 1001;
        final entry = _entry(10, '/Comics/sample.cbz');

        late File cbzFile;
        late CbzBook book;
        await tester.runAsync(() async {
          cbzFile = await _writeTestCbz(tempDir, pages: 3);
          book = await CbzBook.openFile(cbzFile.path);
          await db.upsertReadingProgress(
            ReadingProgress.compute(
              chatId: chatId,
              messageId: entry.messageId,
              kind: ViewerKind.comic,
              positionInt: 1, // Page 2 of 3
              secondaryInt: 0, // Webtoon
              totalInt: 3,
            ),
          );
        });
        addTearDown(() async {
          await book.close();
        });

        await tester.pumpWidget(
          _wrapWithSettings(
            CbzReaderScreen(
              chatId: chatId,
              entry: entry,
              localPath: cbzFile.path,
              progressDb: db,
              preloadedBook: book,
            ),
          ),
        );

        await _pumpUntilFound(tester, find.text('Page 2 / 3'));
        await tester.pump();

        // Starts at page 2 / 3 in Webtoon mode (ListView).
        expect(find.text('Page 2 / 3'), findsOneWidget);
        expect(find.byType(ListView), findsOneWidget);
        expect(find.byType(PageView), findsNothing);

        // Toggle to Paged mode.
        await tester.tap(find.text('Paged'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 50));

        expect(find.byType(PageView), findsOneWidget);

        // Move slider to page 3 (index 2).
        final slider = tester.widget<Slider>(find.byType(Slider));
        slider.onChanged?.call(2.0);
        slider.onChangeEnd?.call(2.0);
        await tester.pump();
        expect(find.text('Page 3 / 3'), findsOneWidget);

        // Advance FakeAsync past 400ms debounce, then let real DB write settle.
        await tester.pump(const Duration(milliseconds: 500));
        final saved = await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          return db.getReadingProgress(chatId, entry.messageId);
        });

        expect(saved, isNotNull);
        expect(saved!.positionInt, 2);
        expect(saved.secondaryInt, 1); // Paged mode
        expect(saved.totalInt, 3);
      },
    );
  });

  group('EbookReaderScreen', () {
    testWidgets(
      'opens saved chapter, toggles TOC, adjusts font size, switches themes, persists prefs & progress',
      (tester) async {
        tester.view.physicalSize = const Size(1000, 800);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const chatId = 2002;
        final entry = _entry(20, '/Books/dune.epub');
        final doc = _sampleEbook();

        await tester.runAsync(() async {
          await db.upsertReadingProgress(
            ReadingProgress.compute(
              chatId: chatId,
              messageId: entry.messageId,
              kind: ViewerKind.ebook,
              positionInt: 1, // Chapter Two
              secondaryInt: 0,
              totalInt: doc.chapters.length,
            ),
          );
        });

        await tester.pumpWidget(
          _wrapWithSettings(
            EbookReaderScreen(
              chatId: chatId,
              entry: entry,
              localPath: '${tempDir.path}/dune.epub',
              progressDb: db,
              preloadedDoc: doc,
            ),
          ),
        );

        await _pumpUntilFound(tester, find.text('Chapter 2 / 3'));

        // Opened saved chapter 2.
        expect(find.text('Chapter 2 / 3'), findsOneWidget);
        expect(find.textContaining('Beta middle paragraph'), findsOneWidget);

        // Open collapsible TOC panel on wide screen.
        await tester.tap(find.byTooltip('Contents'));
        await tester.pump();
        expect(find.text('Chapter One'), findsOneWidget);
        expect(find.text('Chapter Three'), findsOneWidget);

        // Adjust font size A+ twice (16 -> 18).
        await tester.tap(find.byTooltip('Increase font size'));
        await tester.pump();
        await tester.tap(find.byTooltip('Increase font size'));
        await tester.pump();

        // Switch theme to Sepia (#F5ECD9).
        await tester.tap(find.text('Sepia'));
        await tester.pump();
        final sepiaScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        expect(sepiaScaffold.backgroundColor, const Color(0xFFF5ECD9));

        // Switch theme to Night (#14171F).
        await tester.tap(find.text('Night'));
        await tester.pump();
        final nightScaffold = tester.widget<Scaffold>(find.byType(Scaffold));
        expect(nightScaffold.backgroundColor, const Color(0xFF14171F));

        // Navigate to next chapter.
        await tester.tap(find.byTooltip('Next chapter'));
        await tester.pump();
        expect(find.text('Chapter 3 / 3'), findsOneWidget);
        expect(find.textContaining('Gamma closing paragraph'), findsOneWidget);

        // Advance FakeAsync past 400ms debounce, then let real DB writes settle.
        await tester.pump(const Duration(milliseconds: 500));
        final results = await tester.runAsync(() async {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          final prefs = await db.getReaderPreferences();
          final progress = await db.getReadingProgress(chatId, entry.messageId);
          return (prefs: prefs, progress: progress);
        });

        expect(results!.prefs.fontSize, 18.0);
        expect(results.prefs.theme, ReaderSurfaceTheme.night);
        expect(results.progress, isNotNull);
        expect(results.progress!.positionInt, 2);
        expect(results.progress!.totalInt, 3);
      },
    );

    testWidgets(
      'restores mid-chapter scroll offset when secondaryInt > 0',
      (tester) async {
        tester.view.physicalSize = const Size(600, 400);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(() {
          tester.view.resetPhysicalSize();
          tester.view.resetDevicePixelRatio();
        });

        const chatId = 2004;
        final entry = _entry(22, '/Books/long_chapter.epub');
        final longBlocks = List<EbookBlock>.generate(
          40,
          (i) => EbookParagraphBlock([
            EbookInlineSpan(
              text:
                  'Paragraph $i: Lorem ipsum dolor sit amet, consectetur adipiscing elit, sed do eiusmod tempor incididunt ut labore et dolore magna aliqua.',
            ),
          ]),
        );
        final doc = EbookDocument(
          title: 'Long Book',
          images: const {},
          chapters: [
            EbookChapter(title: 'Long Chapter', blocks: longBlocks),
          ],
        );

        await tester.runAsync(() async {
          await db.upsertReadingProgress(
            ReadingProgress.compute(
              chatId: chatId,
              messageId: entry.messageId,
              kind: ViewerKind.ebook,
              positionInt: 0,
              secondaryInt: 20, // Mid-chapter block
              totalInt: 1,
            ),
          );
        });

        await tester.pumpWidget(
          _wrapWithSettings(
            EbookReaderScreen(
              chatId: chatId,
              entry: entry,
              localPath: '${tempDir.path}/long_chapter.epub',
              progressDb: db,
              preloadedDoc: doc,
            ),
          ),
        );

        await _pumpUntilFound(tester, find.text('Chapter 1 / 1'));
        await tester.pump();
        await tester.pump();

        final listView = tester.widget<ListView>(find.byType(ListView));
        expect(listView.controller, isNotNull);
        expect(listView.controller!.hasClients, isTrue);
        expect(listView.controller!.offset, greaterThan(0.0));
      },
    );

    testWidgets(
      'renders clean error card without crashing on DRM-protected ebook',
      (tester) async {
        const chatId = 2003;
        final entry = _entry(21, '/Books/drm_book.epub');
        late File drmFile;
        await tester.runAsync(() async {
          drmFile = await _writeDrmEpub(tempDir);
        });

        await tester.pumpWidget(
          _wrapWithSettings(
            EbookReaderScreen(
              chatId: chatId,
              entry: entry,
              localPath: drmFile.path,
              progressDb: db,
            ),
          ),
        );

        await _pumpUntilFound(tester, find.text('DRM-protected book'));

        expect(find.text('DRM-protected book'), findsOneWidget);
        expect(find.textContaining('EPUB'), findsWidgets);
        expect(tester.takeException(), isNull);
      },
    );
  });
}
