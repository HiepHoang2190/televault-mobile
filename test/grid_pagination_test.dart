import 'package:flutter_test/flutter_test.dart';
import 'package:televault/utils/grid_pagination.dart';

void main() {
  group('GridPageSlice.compute', () {
    test('handles empty list cleanly', () {
      final slice = GridPageSlice.compute(totalItems: 0, requestedPage: 0);
      expect(slice.totalItems, 0);
      expect(slice.pageSize, kDefaultGridPageSize);
      expect(slice.totalPages, 1);
      expect(slice.currentPage, 0);
      expect(slice.startIndex, 0);
      expect(slice.endIndex, 0);
      expect(slice.itemCount, 0);
      expect(slice.isPaginated, isFalse);
      expect(slice.hasPrevious, isFalse);
      expect(slice.hasNext, isFalse);
      expect(slice.displayStart, 0);
      expect(slice.displayEnd, 0);
      expect(slice.sliceList(const <int>[]), isEmpty);
    });

    test('is not paginated when totalItems <= pageSize', () {
      final slice = GridPageSlice.compute(
        totalItems: 60,
        requestedPage: 0,
        pageSize: 60,
      );
      expect(slice.isPaginated, isFalse);
      expect(slice.totalPages, 1);
      expect(slice.currentPage, 0);
      expect(slice.startIndex, 0);
      expect(slice.endIndex, 60);
      expect(slice.itemCount, 60);
      expect(slice.displayStart, 1);
      expect(slice.displayEnd, 60);
      expect(slice.hasPrevious, isFalse);
      expect(slice.hasNext, isFalse);
    });

    test('slices multi-page list accurately', () {
      final items = List<int>.generate(145, (i) => i);

      final p0 = GridPageSlice.compute(
        totalItems: 145,
        requestedPage: 0,
        pageSize: 60,
      );
      expect(p0.isPaginated, isTrue);
      expect(p0.totalPages, 3);
      expect(p0.currentPage, 0);
      expect(p0.startIndex, 0);
      expect(p0.endIndex, 60);
      expect(p0.itemCount, 60);
      expect(p0.displayStart, 1);
      expect(p0.displayEnd, 60);
      expect(p0.hasPrevious, isFalse);
      expect(p0.hasNext, isTrue);
      expect(p0.globalIndex(0), 0);
      expect(p0.globalIndex(59), 59);
      expect(p0.sliceList(items), items.sublist(0, 60));

      final p1 = GridPageSlice.compute(
        totalItems: 145,
        requestedPage: 1,
        pageSize: 60,
      );
      expect(p1.currentPage, 1);
      expect(p1.startIndex, 60);
      expect(p1.endIndex, 120);
      expect(p1.itemCount, 60);
      expect(p1.displayStart, 61);
      expect(p1.displayEnd, 120);
      expect(p1.hasPrevious, isTrue);
      expect(p1.hasNext, isTrue);
      expect(p1.globalIndex(0), 60);
      expect(p1.sliceList(items), items.sublist(60, 120));

      final p2 = GridPageSlice.compute(
        totalItems: 145,
        requestedPage: 2,
        pageSize: 60,
      );
      expect(p2.currentPage, 2);
      expect(p2.startIndex, 120);
      expect(p2.endIndex, 145);
      expect(p2.itemCount, 25);
      expect(p2.displayStart, 121);
      expect(p2.displayEnd, 145);
      expect(p2.hasPrevious, isTrue);
      expect(p2.hasNext, isFalse);
      expect(p2.globalIndex(24), 144);
      expect(p2.sliceList(items), items.sublist(120, 145));
    });

    test('clamps negative and out-of-bounds requestedPage', () {
      final low = GridPageSlice.compute(
        totalItems: 145,
        requestedPage: -5,
        pageSize: 60,
      );
      expect(low.currentPage, 0);
      expect(low.startIndex, 0);

      final high = GridPageSlice.compute(
        totalItems: 145,
        requestedPage: 99,
        pageSize: 60,
      );
      expect(high.currentPage, 2);
      expect(high.startIndex, 120);
      expect(high.endIndex, 145);

      final shrunk = GridPageSlice.compute(
        totalItems: 40,
        requestedPage: 2,
        pageSize: 60,
      );
      expect(shrunk.currentPage, 0);
      expect(shrunk.isPaginated, isFalse);
      expect(shrunk.endIndex, 40);
    });

    test('falls back to default page size when pageSize <= 0', () {
      final slice = GridPageSlice.compute(
        totalItems: 100,
        requestedPage: 0,
        pageSize: 0,
      );
      expect(slice.pageSize, kDefaultGridPageSize);
      expect(slice.endIndex, 60);
      expect(slice.totalPages, 2);
    });
  });
}
