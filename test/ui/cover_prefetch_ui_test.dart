import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';

import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/services/cover_cache_service.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/theme/crawler_theme.dart';
import 'package:televault/widgets/cover_prefetch_progress_bar.dart';
import 'package:televault/widgets/drive_top_bar.dart';

void main() {
  testWidgets('CoverPrefetchProgressBar renders at 320x640 (1.2x) without overflow and calls onCancel',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var cancelled = false;
    final settings = AppSettingsProvider();
    settings.setLocale(AppLocale.vi);

    await tester.pumpWidget(
      ChangeNotifierProvider.value(
        value: settings,
        child: MaterialApp(
          theme: CrawlerTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.2),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: CoverPrefetchProgressBar(
              progress: const CoverPrefetchProgress(
                running: true,
                chatId: -100,
                total: 12,
                processed: 4,
                downloaded: 3,
                cached: 1,
                failed: 0,
                currentTitle: 'One Piece Very Long Series Title Name',
              ),
              onCancel: () => cancelled = true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey<String>('cover-prefetch-cancel-btn')), findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(find.byKey(const ValueKey<String>('cover-prefetch-cancel-btn')));
    expect(cancelled, isTrue);
  });

  testWidgets('Vault utilities share the overflow menu at 320x640 (1.2x)',
      (tester) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    var pressed = false;
    var rescanned = false;
    final settings = AppSettingsProvider();
    final ui = DriveUiProvider();

    await tester.pumpWidget(
      MultiProvider(
        providers: [
          ChangeNotifierProvider.value(value: settings),
          ChangeNotifierProvider.value(value: ui),
        ],
        child: MaterialApp(
          theme: CrawlerTheme.light(),
          builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context).copyWith(
              textScaler: const TextScaler.linear(1.2),
            ),
            child: child!,
          ),
          home: Scaffold(
            body: DriveTopBar(
              showCompactMenuButton: true,
              onCompactMenuPressed: () {},
              onRescanPressed: () => rescanned = true,
              onPrefetchCoversPressed: () => pressed = true,
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    final btn = find.byKey(const ValueKey<String>('header-prefetch-covers-btn'));
    final rescan = find.byKey(const ValueKey('header-rescan-btn'));
    final more = find.byKey(const ValueKey('header-vault-actions'));
    expect(btn, findsNothing);
    expect(rescan, findsNothing);
    await tester.tap(more);
    await tester.pumpAndSettle();
    expect(btn, findsOneWidget);
    expect(rescan, findsOneWidget);
    expect(tester.takeException(), isNull);

    await tester.tap(btn);
    await tester.pumpAndSettle();
    expect(pressed, isTrue);
    expect(rescanned, isFalse);
    await tester.tap(more);
    await tester.pumpAndSettle();
    await tester.tap(rescan);
    await tester.pumpAndSettle();
    expect(rescanned, isTrue);
  });
}
