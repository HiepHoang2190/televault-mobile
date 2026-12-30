import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/locale/app_strings.dart';
import 'package:televault/widgets/paginated_vault_grid.dart';

void main() {
  final labels = viStrings();

  Widget buildHarness({
    required Object resetKey,
    required int totalCount,
    int pageSize = 60,
    ScrollController? controller,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: SizedBox(
          width: 400,
          height: 600,
          child: PaginatedVaultGrid(
            resetKey: resetKey,
            totalCount: totalCount,
            pageSize: pageSize,
            controller: controller,
            labels: labels,
            gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
              maxCrossAxisExtent: 180,
              mainAxisSpacing: 8,
              crossAxisSpacing: 8,
              mainAxisExtent: 100,
            ),
            itemBuilder: (_, index) => Card(
              child: Center(child: Text('item-$index')),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('hides pagination bar when totalCount <= pageSize', (tester) async {
    await tester.pumpWidget(buildHarness(resetKey: 'a', totalCount: 20));
    expect(find.byKey(const ValueKey('grid-page-prev')), findsNothing);
    expect(find.byKey(const ValueKey('grid-page-next')), findsNothing);
    expect(find.byKey(const ValueKey('grid-page-indicator')), findsNothing);
    expect(find.text('item-0'), findsOneWidget);
  });

  testWidgets('paginates across pages, jumps via sheet, and resets scroll', (tester) async {
    final controller = ScrollController();
    addTearDown(controller.dispose);

    await tester.pumpWidget(
      buildHarness(
        resetKey: 'folder-a',
        totalCount: 135,
        pageSize: 60,
        controller: controller,
      ),
    );

    expect(find.text('1–60 / 135'), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.text('item-0'), findsOneWidget);
    expect(find.text('item-60'), findsNothing);

    final prevBtn = tester.widget<IconButton>(find.byKey(const ValueKey('grid-page-prev')));
    final nextBtn = tester.widget<IconButton>(find.byKey(const ValueKey('grid-page-next')));
    expect(prevBtn.onPressed, isNull);
    expect(nextBtn.onPressed, isNotNull);

    // Scroll down then navigate to page 2 -> should reset scroll to 0.
    controller.jumpTo(300);
    await tester.pump();
    expect(controller.offset, greaterThan(0));

    await tester.tap(find.byKey(const ValueKey('grid-page-next')));
    await tester.pumpAndSettle();

    expect(controller.offset, 0.0);
    expect(find.text('61–120 / 135'), findsOneWidget);
    expect(find.text('2 / 3'), findsOneWidget);
    expect(find.text('item-60'), findsOneWidget);
    expect(find.text('item-0'), findsNothing);

    // Go to page 3.
    await tester.tap(find.byKey(const ValueKey('grid-page-next')));
    await tester.pumpAndSettle();

    expect(find.text('121–135 / 135'), findsOneWidget);
    expect(find.text('3 / 3'), findsOneWidget);
    final nextOnLast = tester.widget<IconButton>(find.byKey(const ValueKey('grid-page-next')));
    expect(nextOnLast.onPressed, isNull);

    // Open lazy page-jump sheet and jump back to page 1.
    await tester.tap(find.byKey(const ValueKey('grid-page-indicator')));
    await tester.pumpAndSettle();
    expect(find.text('Đi tới trang'), findsOneWidget);
    await tester.tap(find.text('Trang 1'));
    await tester.pumpAndSettle();

    expect(find.text('1–60 / 135'), findsOneWidget);
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.text('item-0'), findsOneWidget);
  });

  testWidgets('resets to page 1 when resetKey changes', (tester) async {
    await tester.pumpWidget(buildHarness(resetKey: 'folder-a', totalCount: 135));
    await tester.tap(find.byKey(const ValueKey('grid-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('2 / 3'), findsOneWidget);

    await tester.pumpWidget(buildHarness(resetKey: 'folder-b', totalCount: 135));
    await tester.pumpAndSettle();
    expect(find.text('1 / 3'), findsOneWidget);
    expect(find.text('item-0'), findsOneWidget);
  });

  testWidgets('clamps safely when totalCount shrinks below current page', (tester) async {
    await tester.pumpWidget(buildHarness(resetKey: 'folder-a', totalCount: 135));
    await tester.tap(find.byKey(const ValueKey('grid-page-next')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('grid-page-next')));
    await tester.pumpAndSettle();
    expect(find.text('3 / 3'), findsOneWidget);

    await tester.pumpWidget(buildHarness(resetKey: 'folder-a', totalCount: 40));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('grid-page-indicator')), findsNothing);
    expect(find.text('item-0'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
