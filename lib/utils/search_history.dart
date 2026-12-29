const int kMaxSearchHistory = 8;

/// Prepends [query] to [list], deduplicating case-insensitively and capping at [maxItems].
List<String> addSearchHistory(
  List<String> list,
  String query, {
  int maxItems = kMaxSearchHistory,
}) {
  final trimmed = query.trim();
  if (trimmed.isEmpty) return List<String>.from(list);
  final lower = trimmed.toLowerCase();
  final out = <String>[trimmed];
  for (final item in list) {
    final clean = item.trim();
    if (clean.isEmpty || clean.toLowerCase() == lower) continue;
    out.add(clean);
    if (out.length >= maxItems) break;
  }
  return out;
}

/// Removes [query] from [list] case-insensitively.
List<String> removeSearchHistoryItem(List<String> list, String query) {
  final lower = query.trim().toLowerCase();
  if (lower.isEmpty) return List<String>.from(list);
  return list.where((item) => item.trim().toLowerCase() != lower).toList();
}

/// Filters [list] to items containing [input] case-insensitively.
List<String> filterSearchHistory(List<String> list, String input) {
  final q = input.trim().toLowerCase();
  if (q.isEmpty) return List<String>.from(list);
  return list.where((item) => item.toLowerCase().contains(q)).toList();
}
