import 'package:flutter_test/flutter_test.dart';
import 'package:televault/utils/search_history.dart';

void main() {
  test('addSearchHistory prepends, dedupes case-insensitively, and caps length', () {
    var list = <String>[];
    list = addSearchHistory(list, 'Naruto');
    list = addSearchHistory(list, 'One Piece');
    list = addSearchHistory(list, '  naruto  ');
    expect(list, ['naruto', 'One Piece']);

    for (var i = 0; i < 12; i++) {
      list = addSearchHistory(list, 'item $i');
    }
    expect(list.length, kMaxSearchHistory);
    expect(list.first, 'item 11');
  });

  test('removeSearchHistoryItem and filterSearchHistory work case-insensitively', () {
    final list = ['Wind Breaker', 'One Piece', 'Naruto'];
    expect(removeSearchHistoryItem(list, 'one piece'), ['Wind Breaker', 'Naruto']);
    expect(filterSearchHistory(list, 'break'), ['Wind Breaker']);
    expect(filterSearchHistory(list, ''), list);
  });
}
