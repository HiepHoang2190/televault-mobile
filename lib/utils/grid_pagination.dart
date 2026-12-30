/// Default number of tiles rendered per Grid page.
/// Divisible by 2, 3, 4, 5, and 6 columns so rows stay evenly filled.
const int kDefaultGridPageSize = 60;

/// Immutable window metadata describing a single page slice of a Grid view.
final class GridPageSlice {
  final int totalItems;
  final int pageSize;
  final int totalPages;
  final int currentPage;
  final int startIndex;
  final int endIndex;

  const GridPageSlice._({
    required this.totalItems,
    required this.pageSize,
    required this.totalPages,
    required this.currentPage,
    required this.startIndex,
    required this.endIndex,
  });

  factory GridPageSlice.compute({
    required int totalItems,
    required int requestedPage,
    int pageSize = kDefaultGridPageSize,
  }) {
    final safeTotal = totalItems < 0 ? 0 : totalItems;
    final safeSize = pageSize <= 0 ? kDefaultGridPageSize : pageSize;
    final totalPages =
        safeTotal == 0 ? 1 : (safeTotal + safeSize - 1) ~/ safeSize;
    final currentPage = requestedPage.clamp(0, totalPages - 1);
    final startIndex = currentPage * safeSize;
    final rawEnd = startIndex + safeSize;
    final endIndex = rawEnd > safeTotal ? safeTotal : rawEnd;

    return GridPageSlice._(
      totalItems: safeTotal,
      pageSize: safeSize,
      totalPages: totalPages,
      currentPage: currentPage,
      startIndex: startIndex,
      endIndex: endIndex,
    );
  }

  bool get isPaginated => totalPages > 1;
  bool get hasPrevious => currentPage > 0;
  bool get hasNext => currentPage < totalPages - 1;
  int get itemCount => endIndex - startIndex;
  int get displayStart => itemCount == 0 ? 0 : startIndex + 1;
  int get displayEnd => endIndex;

  int globalIndex(int localIndex) => startIndex + localIndex;

  List<T> sliceList<T>(List<T> items) {
    if (items.isEmpty || startIndex >= items.length) return const [];
    final safeEnd = endIndex > items.length ? items.length : endIndex;
    return items.sublist(startIndex, safeEnd);
  }
}
