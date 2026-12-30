import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:televault/providers/drive_ui_provider.dart';
import 'package:televault/widgets/vault_search_results.dart';

void main() {
  test(
    'orders exact and prefix matches first and sorts episode numbers naturally',
    () {
      final rows = ['Bộ Naruto', 'Naruto 10', 'Naruto 2', 'Naruto'];
      void sort(SearchOrder order) =>
          sortSearchMatches(rows, order, 'naruto', (s) => s, (s) => s);

      sort(SearchOrder.relevance);
      expect(rows, ['Naruto', 'Naruto 2', 'Naruto 10', 'Bộ Naruto']);
      sort(SearchOrder.nameAscending);
      expect(rows, ['Bộ Naruto', 'Naruto', 'Naruto 2', 'Naruto 10']);
      sort(SearchOrder.nameDescending);
      expect(rows, ['Naruto 10', 'Naruto 2', 'Naruto', 'Bộ Naruto']);
    },
  );

  testWidgets(
    'accent folding keeps the original text and highlights whole graphemes',
    (tester) async {
      const name = '📖 Đa\u0301ng đọc (CBZ)';
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: SearchMatchTitle(name, 'dang doc')),
        ),
      );
      final title = tester.widget<Text>(find.byType(Text));
      expect(title.textSpan!.toPlainText(), name);
      final spans = (title.textSpan! as TextSpan).children!.cast<TextSpan>();
      expect(spans.where((s) => s.style?.color != null).map((s) => s.text), [
        'Đa\u0301ng',
        'đọc',
      ]);
    },
  );

  test('switching from file to folder results clears the file selection', () {
    final ui = DriveUiProvider()
      ..setSearchFoldersOnly(false)
      ..setSearchQuery('naruto')
      ..selectOnly(17)
      ..setSearchFoldersOnly(true);
    expect(ui.selectedMessageIds, isEmpty);
    expect(ui.lastSelectedMessageId, isNull);
    expect(ui.searchQuery, 'naruto');
  });
}
