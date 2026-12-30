import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/models/vault_tree.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/providers/vault_provider.dart';
import 'package:televault/screens/browser_screen.dart';
import 'package:televault/services/telegram/channel_service.dart';
import 'package:televault/services/index_db.dart';
import 'package:televault/widgets/browse_scope_dropdown.dart';
import 'package:televault/widgets/drive_top_bar.dart';
import 'package:televault/widgets/vault_browser_views.dart';

import 'helpers/test_db.dart';

class FakeIndexDb extends Fake implements IndexDb {
  FakeIndexDb([this.files = const []]);
  final List<VaultEntry> files;

  @override
  Future<List<VaultEntry>> getAll() async => files;
}

void main() {
  test('rebuilds reuse sort and covers until navigation or refresh', () async {
    final files = [
      VaultEntry(messageId: 1, path: '/Books/A/cover.jpg', size: 10,
          sha256: '', mtime: DateTime.utc(2026)),
    ];
    final vp = VaultProvider(FakeIndexDb(files));
    await vp.refresh();
    await vp.goTo('/Books/');
    final covers = vp.gridCovers;
    expect((await covers)['A']!.coverMessageId, 1);
    vp.setSyncing(true);
    expect(vp.gridCovers, same(covers));
    vp.setScope(BrowseScope.stories);
    final stories = vp.sortedStories(VaultSortField.size, SortDirection.descending);
    expect(vp.sortedStories(VaultSortField.size, SortDirection.descending), same(stories));
    final storyCovers = vp.gridCovers;
    expect((await storyCovers)['/Books/A/']!.coverMessageId, 1);
    files.clear();
    await vp.refresh();
    expect(await vp.gridCovers, isEmpty);
    expect(vp.listing.folders, isEmpty);
  });

  test('large vault work cannot overwrite newer navigation', () async {
    final files = List.generate(6000, (i) => VaultEntry(
      messageId: i + 1, path: '/Books/A/CBZ/$i.cbz', size: 1,
      sha256: '', mtime: DateTime.utc(2026),
    ));
    final vp = VaultProvider(FakeIndexDb(files));
    await vp.refresh();
    expect(vp.folderStats['Books']!.totalFiles, 6000);
    final pending = vp.setScope(BrowseScope.stories);
    await vp.goTo('/Books/');
    await pending;
    expect(vp.listing.folders, ['A']);
    expect(vp.loadingListing, isFalse);
    await vp.setScope(BrowseScope.stories);
    expect((await vp.gridCovers)['/Books/A/']!.formats, ['cbz']);
    expect((vp.listing as StoryListing).totalFiles, 6000);
  });

  group('BrowseScope DB Logic Tests', () {
    late IndexDb db;
    late String dbPath;

    setUp(() async {
      sqfliteFfiInit();
      dbPath = nextTestDbPath();
      db = await IndexDb.open(databaseFactoryFfi, dbPath);
      await db.upsert(VaultEntry(
        messageId: 1,
        path: '/Manga/Naruto/Vol 01.cbz',
        size: 100,
        sha256: 'h1',
        mtime: DateTime.utc(2026, 1, 1),
      ));
      await db.upsert(VaultEntry(
        messageId: 2,
        path: '/Manga/One Piece/Ch 01.zip',
        size: 200,
        sha256: 'h2',
        mtime: DateTime.utc(2026, 1, 2),
      ));
      await db.upsert(VaultEntry(
        messageId: 3,
        path: '/random.pdf',
        size: 300,
        sha256: 'h3',
        mtime: DateTime.utc(2026, 1, 3),
      ));
    });

    tearDown(() async {
      await db.close();
      await deleteTestDb(dbPath);
    });

    test('VaultProvider defaults to folders scope', () async {
      final vp = VaultProvider(db);
      await vp.refresh();
      expect(vp.scope, BrowseScope.folders);
      expect(vp.listing.folders, ['Manga']);
      expect(vp.listing.files.map((f) => f.name), ['random.pdf']);
    });

    test('VaultProvider files scope returns all visible files flat', () async {
      final vp = VaultProvider(db);
      await vp.refresh();
      vp.setScope(BrowseScope.files);
      final sorted = vp.sortedListing(VaultSortField.name, SortDirection.ascending);
      expect(sorted.folders, isEmpty);
      expect(sorted.files.length, 3);
      expect(sorted.files.map((f) => f.name), ['Ch 01.zip', 'Vol 01.cbz', 'random.pdf']);
    });

    test('All files reuses the current sort until the data or order changes', () async {
      final vp = VaultProvider(db);
      await vp.refresh();
      vp.setScope(BrowseScope.files);
      FolderListing byName() =>
          vp.sortedListing(VaultSortField.name, SortDirection.ascending);
      final first = byName();
      expect(byName(), same(first));
      final largest = vp.sortedListing(VaultSortField.size, SortDirection.descending);
      expect(largest.files.first.size, 300);
      expect(byName().files.first.size, 200);
      final beforeRefresh = byName();
      await db.delete(2);
      await vp.refresh();
      expect(byName(), isNot(same(beforeRefresh)));
      expect(byName().files.length, 2);
      vp.setScope(BrowseScope.folders);
      expect(byName().folders, ['Manga']);
    });

    test('SQLite story sort uses recursive size and isolates Trash', () async {
      for (final (id, path, size) in [
        (4, '/Manga/Naruto/cover.jpg', 10),
        (5, '/Manga/Naruto/Custom/Deep/a.cbz', 500),
        (6, '/Rác/Manga/Naruto/old.cbz', 900),
      ]) {
        await db.upsert(VaultEntry(messageId: id, path: path, size: size,
            sha256: '', mtime: DateTime.utc(2026, 1, id)));
      }
      final vp = VaultProvider(db)..setScope(BrowseScope.stories);
      await vp.refresh();
      expect(vp.sortedListing(VaultSortField.size, SortDirection.descending).folders.first, 'Naruto');
      final story = vp.sortedStories(VaultSortField.size, SortDirection.descending).first;
      expect(story.size, 610);
      expect(story.totalFiles, 3);
      expect(story.folderCount, 1);
      expect(story.totalFolders, 2);
      await vp.goTo('/Rác/');
      expect(vp.scope, BrowseScope.folders);
      expect(vp.listing.folders, ['Manga']);
    });

    test('VaultProvider stories scope groups manga story folders', () async {
      final vp = VaultProvider(db);
      await vp.refresh();
      vp.setScope(BrowseScope.stories);
      final sorted = vp.sortedListing(VaultSortField.name, SortDirection.ascending);
      expect(sorted.folders, contains('Naruto'));
      expect(sorted.folders, contains('One Piece'));
      expect(sorted.files, isEmpty);

      final stories = vp.sortedStories(VaultSortField.size, SortDirection.descending);
      expect(stories.map((s) => s.name).toList(), ['One Piece', 'Naruto']);
      expect(stories.first.size, 200);
      expect(stories.first.path, '/Manga/One Piece/');
      expect(stories.first.subtext, 'Manga');
    });
  });

  testWidgets('My Vault bottom sheet switches only when a different vault is picked', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final vp = VaultProvider(FakeIndexDb(), activeChatId: 10);
    final settings = AppSettingsProvider();
    final selected = <int>[];
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider(create: (_) => DriveUiProvider()),
          ChangeNotifierProvider.value(value: vp),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: DriveTopBar(
              ownedVaults: [
                const SharedVaultInfo(10, 'Main'),
                for (var i = 11; i <= 20; i++) SharedVaultInfo(i, 'Books $i'),
                const SharedVaultInfo(21, 'Books with a very long vault name'),
              ],
              onSelectOwnedVault: selected.add,
            ),
          ),
        ),
      ),
    );
    final trigger = find.byKey(const ValueKey('header-vault-picker'));
    final sheet = find.byType(BottomSheet);
    final current = find.byKey(const ValueKey('header-vault-10'));
    expect(find.text('Main'), findsOneWidget);
    await tester.tap(trigger);
    await tester.pumpAndSettle();
    expect(sheet, findsOneWidget);
    expect(tester.getBottomLeft(sheet).dy, 640);
    expect(find.text(settings.t('vault_my_vaults_section')), findsOneWidget);
    expect(
      find.descendant(of: current, matching: find.byIcon(Icons.check_circle)),
      findsOneWidget,
    );
    await tester.tap(current);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(selected, isEmpty);

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    await tester.tapAt(const Offset(10, 10));
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(selected, isEmpty);

    await tester.tap(trigger);
    await tester.pumpAndSettle();
    final last = find.byKey(const ValueKey('header-vault-21'));
    await tester.ensureVisible(last);
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: last,
        matching: find.text('Books with a very long vault name'),
      ),
      findsOneWidget,
    );
    await tester.tap(last);
    await tester.pumpAndSettle();
    expect(sheet, findsNothing);
    expect(selected, [21]);
    expect(tester.takeException(), isNull);
  });

  testWidgets('story row shows all files and direct subfolders on a narrow screen', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = FakeIndexDb([
      for (final (id, path) in [
        (1, '/Books/Hero/cover.jpg'),
        (2, '/Books/Hero/CBZ/Vol 01/a.cbz'),
        (3, '/Books/Hero/CBZ/Vol 02/b.cbz'),
      ])
        VaultEntry(messageId: id, path: path, size: 100, sha256: '', mtime: DateTime.utc(2026)),
    ]);
    final vp = VaultProvider(db)..setScope(BrowseScope.stories);
    await vp.refresh();
    final ui = DriveUiProvider();
    final settings = AppSettingsProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: ui),
          ChangeNotifierProvider.value(value: vp),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: BrowserScreen(
              onOpenFile: (_) {},
              onPreviewFile: (_) {},
              onSaveFile: (_) async {},
              onSaveFolder: (_) {},
              onCreateFolderInCurrent: () {},
              onUploadFiles: () {},
              onUploadFolder: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('1 thư mục con'), findsOneWidget);
    expect(find.textContaining('3 tệp'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });

  testWidgets('All files lazily builds a 50,000 item list while scrolling', (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final date = DateTime.utc(2026);
    final db = FakeIndexDb(List.generate(50000, (i) => VaultEntry(
      messageId: i + 1,
      path: '/Books/${i.toString().padLeft(5, '0')}.pdf',
      size: 50000 - i,
      sha256: '',
      mtime: date,
    )));
    final vp = VaultProvider(db)..setScope(BrowseScope.files);
    await vp.refresh();
    final ui = DriveUiProvider();
    final settings = AppSettingsProvider();
    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: ui),
          ChangeNotifierProvider.value(value: vp),
        ],
        child: MaterialApp(
          home: Scaffold(
            body: BrowserScreen(
              onOpenFile: (_) {},
              onPreviewFile: (_) {},
              onSaveFile: (_) async {},
              onSaveFolder: (_) {},
              onCreateFolderInCurrent: () {},
              onUploadFiles: () {},
              onUploadFolder: () {},
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final rows = find.byType(VaultFileListRow, skipOffstage: false);
    expect(tester.widget<VaultCompactSortBar>(find.byType(VaultCompactSortBar)).totalCount, 50000);
    expect(rows.evaluate().length, inInclusiveRange(1, 40));
    expect(find.text('00000.pdf'), findsOneWidget);
    await tester.drag(find.byType(ListView), const Offset(0, -1500));
    await tester.pumpAndSettle();
    expect(find.text('00000.pdf'), findsNothing);
    expect(rows.evaluate().length, inInclusiveRange(1, 40));
    // Scroll back slightly to restore the auto-hidden sort toolbar.
    await tester.drag(find.byType(ListView), const Offset(0, 200));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('vault-sort-button')));
    await tester.pumpAndSettle();
    await tester.tap(find.text(settings.t('col_size')));
    await tester.pumpAndSettle();
    expect(ui.sortField, VaultSortField.size);
    expect(tester.takeException(), isNull);
  });

  group('BrowseScopeDropdown Widget Tests', () {
    testWidgets('view mode opens a bottom sheet and marks the current scope', (tester) async {
      tester.view.physicalSize = const Size(320, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final settings = AppSettingsProvider();
      final vp = VaultProvider(FakeIndexDb());

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: vp),
          ],
          child: const MaterialApp(
            home: Scaffold(
              body: BrowseScopeDropdown(compactOverride: false),
            ),
          ),
        ),
      );

      final trigger = find.byKey(const ValueKey<String>('browse-scope-dropdown'));
      expect(trigger, findsOneWidget);
      expect(find.text(settings.labels['scope_folders']!), findsOneWidget);

      final sheet = find.byType(BottomSheet);
      Finder checkedOption(String key) => find.descendant(
        of: find.widgetWithText(ListTile, settings.t(key)),
        matching: find.byIcon(Icons.check_circle),
      );
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(sheet, findsOneWidget);
      expect(tester.getBottomLeft(sheet).dy, 640);
      expect(find.text(settings.t('scope_dropdown_title')), findsOneWidget);
      expect(checkedOption('scope_folders'), findsOneWidget);
      expect(find.text(settings.labels['scope_folders_hint']!), findsOneWidget);
      expect(find.text(settings.labels['scope_stories']!), findsOneWidget);
      expect(find.text(settings.labels['scope_stories_hint']!), findsOneWidget);
      expect(find.text(settings.labels['scope_files']!), findsOneWidget);
      expect(find.text(settings.labels['scope_files_hint']!), findsOneWidget);

      await tester.ensureVisible(find.text(settings.t('scope_files')));
      await tester.pumpAndSettle();
      await tester.tap(find.text(settings.labels['scope_files']!));
      await tester.pumpAndSettle();
      expect(vp.scope, BrowseScope.files);
      expect(sheet, findsNothing);

      // Closing the sheet without choosing a different mode keeps the scope.
      await tester.tap(trigger);
      await tester.pumpAndSettle();
      expect(checkedOption('scope_files'), findsOneWidget);
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(vp.scope, BrowseScope.files);

      await tester.tap(trigger);
      await tester.pumpAndSettle();
      await tester.tap(find.text(settings.labels['scope_stories']!));
      await tester.pumpAndSettle();
      expect(vp.scope, BrowseScope.stories);
    });
  });
}
