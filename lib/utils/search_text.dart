final _combiningDiacritics = RegExp(r'[\u0300-\u036f]');
final _invisibleChars = RegExp(r'[\u00AD\u200B-\u200D\uFEFF\u2060]');
final _searchSeparators = RegExp(r'[-_./\\()\[\]{},:;+]+');
final _multiSpace = RegExp(r'\s+');

/// Chuẩn hoá chuỗi để tìm kiếm không phân biệt hoa/thường và dấu tiếng Việt.
String normalizeForSearch(String input) {
  const from = 'àáảãạăằắẳẵặâầấẩẫậèéẻẽẹêềếểễệìíỉĩịòóỏõọôồốổỗộơờớởỡợùúủũụưừứửữựỳýỷỹỵđ';
  const to = 'aaaaaaaaaaaaaaaaaeeeeeeeeeeeiiiiiooooooooooooooooouuuuuuuuuuuyyyyyd';

  final buf = StringBuffer();
  for (final rune in input.replaceAll('Đ', 'd').replaceAll('đ', 'd').toLowerCase().runes) {
    final ch = String.fromCharCode(rune);
    if (_combiningDiacritics.hasMatch(ch) || _invisibleChars.hasMatch(ch)) continue;
    final idx = from.indexOf(ch);
    buf.write(idx >= 0 ? to[idx] : ch);
  }
  return buf.toString();
}

/// Chuẩn hoá chuỗi và thay thế dấu phân cách (`-`, `_`, `.`, `/`, ...) bằng khoảng trắng.
String normalizeSearchKey(String input) {
  return normalizeForSearch(input)
      .replaceAll(_searchSeparators, ' ')
      .replaceAll(_multiSpace, ' ')
      .trim();
}

/// Tách truy vấn tìm kiếm đã chuẩn hoá thành danh sách token không rỗng.
List<String> tokenizeForSearch(String input) {
  final key = normalizeSearchKey(input);
  if (key.isEmpty) return const [];
  return key.split(' ').where((t) => t.isNotEmpty).toList();
}

bool searchTextMatches(String haystack, String needle) {
  final trimmed = needle.trim();
  if (trimmed.isEmpty) return true;
  final tokens = tokenizeForSearch(trimmed);
  if (tokens.isEmpty) {
    return normalizeForSearch(haystack).contains(normalizeForSearch(trimmed));
  }
  final key = normalizeSearchKey(haystack);
  return tokens.every((tok) => key.contains(tok));
}

bool entryMatchesSearch(String path, List<String> tags, String query) {
  if (searchTextMatches(path, query)) return true;
  return tags.any((t) => searchTextMatches(t, query));
}
