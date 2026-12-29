import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/offline_file_record.dart';
import 'package:televault/models/reading_progress.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/screens/downloads_screen.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/offline_download_service.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/utils/file_viewer_kind.dart';

import 'helpers/test_db.dart';

void main() {
  late Directory tempDir;
  late Directory offlineRoot;
  late String dbPath;
  late IndexDb db;
  late OfflineDownloadService offlineService;
  late AppSettingsProvider settings;

  setUpAll(() {
    sqfliteFfiInit();
  });

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('televault_downloads_test_');
    offlineRoot = Directory(p.join(tempDir.path, 'offline_downloads'));
    await offlineRoot.create(recursive: true);

    dbPath = nextTestDbPath();
    db = await IndexDb.open(databaseFactoryFfi, dbPath);
    offlineService = OfflineDownloadService(
      accountDb: db,
      offlineRootDir: offlineRoot.path,
    );
    settings = AppSettingsProvider()..locale = AppLocale.vi;
  });

  tearDown(() async {
    offlineService.dispose();
    await db.close();
    await deleteTestDb(dbPath);
    if (tempDir.existsSync()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<OfflineFileRecord> seedOfflineFile({
    required int chatId,
    required int messageId,
    required String vaultTitle,
    required String vaultPath,
    required String displayName,
    required int size,
    required ViewerKind kind,
    bool isEncrypted = false,
  }) async {
    final chatDir = Directory(p.join(offlineRoot.path, '$chatId'));
    await chatDir.create(recursive: true);
    final file = File(p.join(chatDir.path, '${messageId}_$displayName'));
    await file.writeAsBytes(List<int>.filled(16, 1));

    final record = OfflineFileRecord(
      chatId: chatId,
      messageId: messageId,
      vaultTitle: vaultTitle,
      vaultPath: vaultPath,
      displayName: displayName,
      offlinePath: file.path,
      size: size,
      sha256: 'sha-$messageId',
      kind: kind,
      isEncrypted: isEncrypted,
      downloadedAt: DateTime.utc(2026, 12, 29, 8, 0),
    );
    await db.upsertOfflineFile(record);
    return record;
  }

  Future<void> seedSampleLibrary() async {
    await seedOfflineFile(
      chatId: 100,
      messageId: 1,
      vaultTitle: 'Truyện tranh',
      vaultPath: '/Manga/OnePiece/Chapter01.cbz',
      displayName: 'Chapter01.cbz',
      size: 1024 * 1024 * 12, // 12 MB
      kind: ViewerKind.comic,
    );
    await db.upsertReadingProgress(
      ReadingProgress.compute(
        chatId: 100,
        messageId: 1,
        kind: ViewerKind.comic,
        positionInt: 41, // Page 42 / 186 (0-based)
        totalInt: 186,
      ),
    );

    await seedOfflineFile(
      chatId: 100,
      messageId: 2,
      vaultTitle: 'Sách',
      vaultPath: '/Books/Dune.mobi',
      displayName: 'Dune.mobi',
      size: 1024 * 1024 * 3, // 3 MB
      kind: ViewerKind.ebook,
    );
    await db.upsertReadingProgress(
      ReadingProgress.compute(
        chatId: 100,
        messageId: 2,
        kind: ViewerKind.ebook,
        positionInt: 6, // Chapter 7 / 12 (0-based)
        totalInt: 12,
      ),
    );

    await seedOfflineFile(
      chatId: 200,
      messageId: 3,
      vaultTitle: 'Media Vault',
      vaultPath: '/Clips/Clip.mp4.tvenc',
      displayName: 'Clip.mp4',
      size: 1024 * 1024 * 5, // 5 MB
      kind: ViewerKind.video,
      isEncrypted: true,
    );
    await db.upsertReadingProgress(
      ReadingProgress.compute(
        chatId: 200,
        messageId: 3,
        kind: ViewerKind.video,
        positionInt: 90000,
        totalInt: 300000,
      ),
    );

    await offlineService.refresh();
  }

  Widget buildHarness({
    required void Function(OfflineFileWithProgress item) onOpenItem,
    bool showAppBar = false,
  }) {
    return MultiProvider(
      providers: [
        ChangeNotifierProvider<AppSettingsProvider>.value(value: settings),
        ChangeNotifierProvider<OfflineDownloadService>.value(
          value: offlineService,
        ),
      ],
      child: MaterialApp(
        home: Scaffold(
          body: DownloadsScreen(
            onOpenItem: onOpenItem,
            showAppBar: showAppBar,
          ),
        ),
      ),
    );
  }

  testWidgets(
    'shows storage summary, exemption badge, progress labels, and TVENC1 badge',
    (tester) async {
      await tester.runAsync(seedSampleLibrary);
      await tester.pumpWidget(buildHarness(onOpenItem: (_) {}));
      await tester.pumpAndSettle();

      // Summary card: 3 files, 20.0 MB total, exemption badge
      expect(find.textContaining('3 tệp'), findsOneWidget);
      expect(find.textContaining('20.0 MB'), findsOneWidget);
      expect(find.text('Miễn trừ tự dọn cache'), findsOneWidget);

      // All three items visible with progress labels
      expect(find.text('Chapter01.cbz'), findsOneWidget);
      expect(find.textContaining('Trang 42 / 186'), findsOneWidget);

      expect(find.text('Dune.mobi'), findsOneWidget);
      expect(find.textContaining('Chương 7 / 12'), findsOneWidget);

      expect(find.text('Clip.mp4'), findsOneWidget);
      expect(find.textContaining('TVENC1'), findsOneWidget);
      expect(find.textContaining('01:30 / 05:00'), findsOneWidget);

      // No horizontal scrolling chip bar
      final horizontalScrollables = tester
          .widgetList<SingleChildScrollView>(
            find.byType(SingleChildScrollView),
          )
          .where((w) => w.scrollDirection == Axis.horizontal);
      expect(horizontalScrollables, isEmpty);
    },
  );

  testWidgets(
    'filters by search query (name/folder) and format dropdown',
    (tester) async {
      await tester.runAsync(seedSampleLibrary);
      await tester.pumpWidget(buildHarness(onOpenItem: (_) {}));
      await tester.pumpAndSettle();

      // Search by folder name
      final searchField = find.byKey(const ValueKey('downloads-search-field'));
      expect(searchField, findsOneWidget);
      await tester.enterText(searchField, 'OnePiece');
      await tester.pumpAndSettle();

      expect(find.text('Chapter01.cbz'), findsOneWidget);
      expect(find.text('Dune.mobi'), findsNothing);
      expect(find.text('Clip.mp4'), findsNothing);

      // Clear search
      await tester.enterText(searchField, '');
      await tester.pumpAndSettle();

      // Filter by format dropdown
      final dropdown = find.byKey(const ValueKey('downloads-format-dropdown'));
      expect(dropdown, findsOneWidget);
      await tester.tap(dropdown);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Video').last);
      await tester.pumpAndSettle();

      expect(find.text('Clip.mp4'), findsOneWidget);
      expect(find.text('Chapter01.cbz'), findsNothing);
      expect(find.text('Dune.mobi'), findsNothing);
    },
  );

  testWidgets(
    'tapping Đọc tiếp / Phát tiếp invokes onOpenItem and Xoá khỏi máy removes copy',
    (tester) async {
      await tester.runAsync(seedSampleLibrary);
      OfflineFileWithProgress? opened;
      await tester.pumpWidget(
        buildHarness(onOpenItem: (item) => opened = item),
      );
      await tester.pumpAndSettle();

      // Tap "Đọc tiếp" on first comic item
      final openComic = find.byKey(const ValueKey('downloads-open-100-1'));
      await tester.ensureVisible(openComic);
      await tester.pumpAndSettle();
      await tester.tap(openComic);
      await tester.pumpAndSettle();
      expect(opened?.file.displayName, 'Chapter01.cbz');

      // Tap "Phát tiếp" on encrypted video item
      final openVideo = find.byKey(const ValueKey('downloads-open-200-3'));
      await tester.ensureVisible(openVideo);
      await tester.pumpAndSettle();
      await tester.tap(openVideo);
      await tester.pumpAndSettle();
      expect(opened?.file.displayName, 'Clip.mp4');

      // Tap "Xoá khỏi máy" on comic item
      final comicPath = offlineService.items
          .firstWhere((e) => e.file.messageId == 1)
          .file
          .offlinePath;
      expect(File(comicPath).existsSync(), isTrue);

      final removeComic = find.byKey(const ValueKey('downloads-remove-100-1'));
      await tester.ensureVisible(removeComic);
      await tester.pumpAndSettle();
      await tester.runAsync(() async {
        await tester.tap(removeComic);
        for (var i = 0; i < 40 && offlineService.items.length == 3; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 25));
        }
      });
      await tester.pumpAndSettle();

      expect(find.text('Chapter01.cbz'), findsNothing);
      expect(File(comicPath).existsSync(), isFalse);
      expect(find.textContaining('2 tệp'), findsOneWidget);
    },
  );

  testWidgets(
    'renders without RenderFlex overflow at 360x800 (1.0x) and 320x640 (1.2x)',
    (tester) async {
      await tester.runAsync(seedSampleLibrary);
      addTearDown(() {
        tester.view.resetPhysicalSize();
        tester.view.resetDevicePixelRatio();
      });

      for (final scenario in const [
        (width: 360.0, height: 800.0, scale: 1.0),
        (width: 320.0, height: 640.0, scale: 1.2),
      ]) {
        tester.view.physicalSize = Size(scenario.width, scenario.height);
        tester.view.devicePixelRatio = 1.0;

        await tester.pumpWidget(
          MediaQuery(
            data: MediaQueryData(
              size: Size(scenario.width, scenario.height),
              textScaler: TextScaler.linear(scenario.scale),
            ),
            child: buildHarness(onOpenItem: (_) {}),
          ),
        );
        await tester.pumpAndSettle();

        expect(
          tester.takeException(),
          isNull,
          reason:
              'Unexpected layout exception at ${scenario.width}x${scenario.height} (${scenario.scale}x)',
        );
      }
    },
  );
}
