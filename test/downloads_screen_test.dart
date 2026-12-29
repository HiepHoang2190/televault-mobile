import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/offline_file_record.dart';
import 'package:televault/models/reading_progress.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/screens/downloads_screen.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/services/offline_download_service.dart';
import 'package:televault/services/offline_thumbnail_service.dart';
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
    'menu actions Đọc tiếp / Phát tiếp invoke onOpenItem and Xoá khỏi máy removes copy',
    (tester) async {
      await tester.runAsync(seedSampleLibrary);
      OfflineFileWithProgress? opened;
      await tester.pumpWidget(
        buildHarness(onOpenItem: (item) => opened = item),
      );
      await tester.pumpAndSettle();

      // Open overflow menu -> "Đọc tiếp" on first comic item
      await tester.tap(find.byKey(const ValueKey('downloads-menu-100-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('downloads-open-100-1')));
      await tester.pumpAndSettle();
      expect(opened?.file.displayName, 'Chapter01.cbz');

      // Open overflow menu -> "Phát tiếp" on encrypted video item
      await tester.tap(find.byKey(const ValueKey('downloads-menu-200-3')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('downloads-open-200-3')));
      await tester.pumpAndSettle();
      expect(opened?.file.displayName, 'Clip.mp4');

      // Open overflow menu -> "Xoá khỏi máy" on comic item
      final comicPath = offlineService.items
          .firstWhere((e) => e.file.messageId == 1)
          .file
          .offlinePath;
      expect(File(comicPath).existsSync(), isTrue);

      await tester.tap(find.byKey(const ValueKey('downloads-menu-100-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('downloads-remove-100-1')));
      await tester.pumpAndSettle();

      // Confirmation dialog should clarify that only local offline copy is deleted.
      expect(find.text('Xoá khỏi máy?'), findsOneWidget);
      expect(find.textContaining('Chapter01.cbz'), findsWidgets);
      expect(
        find.textContaining('file gốc trên Telegram vẫn được giữ nguyên'),
        findsOneWidget,
      );

      // Cancel must keep the file intact.
      await tester.tap(find.byKey(const ValueKey('downloads-remove-cancel-btn')));
      await tester.pumpAndSettle();
      expect(find.text('Chapter01.cbz'), findsOneWidget);
      expect(File(comicPath).existsSync(), isTrue);

      // Open menu again and confirm removal.
      await tester.tap(find.byKey(const ValueKey('downloads-menu-100-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('downloads-remove-100-1')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('downloads-remove-confirm-btn')));
      await tester.pumpAndSettle();
      for (var i = 0; i < 40 && offlineService.items.length == 3; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(find.text('Chapter01.cbz'), findsNothing);
      expect(File(comicPath).existsSync(), isFalse);
      expect(find.textContaining('2 tệp'), findsOneWidget);
      expect(
        find.text('Đã xoá bản tải trên máy của "Chapter01.cbz"'),
        findsOneWidget,
      );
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

  testWidgets('tapping anywhere on the file card invokes onOpenItem', (
    tester,
  ) async {
    await tester.runAsync(seedSampleLibrary);
    OfflineFileWithProgress? opened;
    await tester.pumpWidget(
      buildHarness(onOpenItem: (item) => opened = item),
    );
    await tester.pumpAndSettle();

    final cardFinder = find.byKey(const ValueKey('downloads-card-100-1'));
    expect(cardFinder, findsOneWidget);
    await tester.tap(cardFinder);
    await tester.pumpAndSettle();
    expect(opened?.file.displayName, 'Chapter01.cbz');
  });

  testWidgets('renaming an offline file updates local displayName only', (
    tester,
  ) async {
    await tester.runAsync(seedSampleLibrary);
    await tester.pumpWidget(buildHarness(onOpenItem: (_) {}));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('downloads-menu-100-1')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('downloads-rename-100-1')));
    await tester.pumpAndSettle();

    expect(
      find.textContaining('file trên Telegram vẫn giữ nguyên'),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('downloads-rename-input')),
      'One Piece Tập 1',
    );
    await tester.tap(find.byKey(const ValueKey('downloads-rename-save-btn')));
    await tester.pump();
    await tester.runAsync(() async {
      for (var i = 0; i < 40; i++) {
        final item = offlineService.items
            .where((e) => e.file.messageId == 1)
            .firstOrNull;
        if (item?.file.displayName == 'One Piece Tập 1') break;
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }
    });
    await tester.pumpAndSettle();

    expect(find.text('One Piece Tập 1'), findsOneWidget);
    expect(find.text('Chapter01.cbz'), findsNothing);
  });

  testWidgets('strips trailing .tvenc suffix on encrypted display names', (
    tester,
  ) async {
    await tester.runAsync(() async {
      await seedOfflineFile(
        chatId: 300,
        messageId: 9,
        vaultTitle: 'Vault',
        vaultPath: '/Vid/VID_123.mp4.tvenc',
        displayName: 'VID_123.mp4.tvenc',
        size: 1024 * 512,
        kind: ViewerKind.video,
        isEncrypted: true,
      );
      await offlineService.refresh();
    });
    await tester.pumpWidget(buildHarness(onOpenItem: (_) {}));
    await tester.pumpAndSettle();

    expect(find.text('VID_123.mp4'), findsOneWidget);
    expect(find.text('VID_123.mp4.tvenc'), findsNothing);
  });

  testWidgets(
    'encrypted video thumbnail hides behind lock icon while locked, renders Image when unlocked, and hides again on lock',
    (tester) async {
      final kSamplePng = Uint8List.fromList(<int>[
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
      const encChatId = -100777888;
      const passphrase = 'dl-screen-thumb-pass';

      final storage = AppSecureStorage(
        supportDirectory: () async => tempDir,
        useFileStore: true,
      );
      final keyService = TvencKeyService(
        storage: storage,
        accountKeyScope: 'dl_thumb_widget',
        pbkdf2Iterations: 2000,
        defaultPolicy: TvencAutoLockPolicy.after5Min,
      );
      final thumbService = OfflineThumbnailService(
        thumbRootDir: p.join(tempDir.path, 'offline_thumbs'),
        keyService: keyService,
        frameCapturer: (_) async => kSamplePng,
      );
      addTearDown(() {
        thumbService.dispose();
        keyService.dispose();
      });

      await tester.runAsync(() async {
        final chatDir = Directory(p.join(offlineRoot.path, '$encChatId'));
        await chatDir.create(recursive: true);
        final src = File(p.join(tempDir.path, 'raw.mp4'));
        final dst = File(p.join(chatDir.path, '42_secret.mp4.tvenc'));
        await src.writeAsBytes(List<int>.generate(128, (i) => i));
        final master = await keyService.deriveMasterSecret(
          passphrase,
          originChatId: encChatId,
        );
        await TvencCipher.encryptFile(
          source: src,
          dest: dst,
          originChatId: encChatId,
          masterSecret: master,
          meta: const TvencEmbeddedMeta(
            originalName: 'secret.mp4',
            mimeType: 'video/mp4',
          ),
          chunkPlaintextSize: 1024,
        );
        await db.upsertOfflineFile(
          OfflineFileRecord(
            chatId: encChatId,
            messageId: 42,
            vaultTitle: 'Vault',
            vaultPath: '/Vid/secret.mp4.tvenc',
            displayName: 'secret.mp4',
            offlinePath: dst.path,
            size: await dst.length(),
            sha256: 'enc42',
            kind: ViewerKind.video,
            isEncrypted: true,
            downloadedAt: DateTime.utc(2026, 12, 29),
          ),
        );
        await offlineService.refresh();
      });

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider<AppSettingsProvider>.value(value: settings),
            ChangeNotifierProvider<OfflineDownloadService>.value(
              value: offlineService,
            ),
            ChangeNotifierProvider<OfflineThumbnailService>.value(
              value: thumbService,
            ),
          ],
          child: MaterialApp(
            home: Scaffold(
              body: DownloadsScreen(onOpenItem: (_) {}),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      // Locked: lock icon visible, no thumbnail Image.
      expect(find.byIcon(Icons.lock_rounded), findsOneWidget);
      expect(find.byType(Image), findsNothing);

      // Unlock vault -> _OfflineThumbTile detects unlock transition and loads thumbnail.
      await tester.runAsync(() async {
        await keyService.savePassphrase(passphrase, primaryChatId: encChatId);
      });
      for (var i = 0; i < 40; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 25)),
        );
        await tester.pump();
        if (find.byType(Image).evaluate().isNotEmpty) break;
      }
      await tester.pumpAndSettle();

      expect(find.byType(Image), findsOneWidget);
      expect(find.byIcon(Icons.lock_rounded), findsNothing);

      // Re-lock -> RAM thumbnail wiped and lock icon returns immediately.
      keyService.lockSession();
      for (var i = 0; i < 20; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
        if (find.byIcon(Icons.lock_rounded).evaluate().isNotEmpty) break;
      }
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.lock_rounded), findsOneWidget);
      expect(find.byType(Image), findsNothing);
    },
  );
}
