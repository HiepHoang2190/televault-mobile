import 'package:collection/collection.dart' show compareNatural;
import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../utils/search_text.dart';
import 'app_ui_components.dart';

/// Keep the database path as the tie breaker for duplicate names.
void sortSearchMatches<T>(
  List<T> items,
  SearchOrder order,
  String query,
  String Function(T) name,
  String Function(T) path,
) {
  if (items.length < 2) return;
  final key = normalizeSearchKey(query);
  final names = {
    for (final item in items) item: normalizeSearchKey(name(item)),
  };
  int rank(String value) {
    if (value == key) return 0;
    if (value.startsWith(key)) return 1;
    if (value.contains(key)) return 2;
    return 3;
  }

  items.sort((a, b) {
    final left = names[a]!;
    final right = names[b]!;
    if (order == SearchOrder.relevance) {
      final byRank = rank(left).compareTo(rank(right));
      if (byRank != 0) return byRank;
    }
    final byName = compareNatural(left, right);
    if (byName == 0) return path(a).compareTo(path(b));
    return order == SearchOrder.nameDescending ? -byName : byName;
  });
}

class SearchMatchTitle extends StatelessWidget {
  const SearchMatchTitle(this.name, this.query, {super.key});

  final String name;
  final String query;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final tokens = tokenizeForSearch(query);
    final normalized = normalizeForSearch(name);
    final highlight = List.filled(normalized.length, false);
    for (final token in tokens.isEmpty ? [normalizeForSearch(query)] : tokens) {
      if (token.isEmpty) continue;
      for (final match in token.allMatches(normalized)) {
        highlight.fillRange(match.start, match.end, true);
      }
    }

    // Map offsets back to whole graphemes, including decomposed accents.
    final spans = <InlineSpan>[];
    var offset = 0;
    var matched = false;
    final buffer = StringBuffer();
    void flush() {
      if (buffer.isEmpty) return;
      spans.add(
        TextSpan(
          text: buffer.toString(),
          style: matched ? TextStyle(color: theme.colorScheme.primary) : null,
        ),
      );
      buffer.clear();
    }

    for (final char in name.characters) {
      final length = normalizeForSearch(char).length;
      final next = offset < highlight.length && highlight[offset];
      if (next != matched) flush();
      matched = next;
      buffer.write(char);
      offset += length;
    }
    flush();
    return Text.rich(
      TextSpan(children: spans),
      maxLines: 2,
      overflow: TextOverflow.ellipsis,
      style: theme.textTheme.bodyMedium?.copyWith(fontWeight: FontWeight.w600),
    );
  }
}

class VaultSearchToolbar extends StatelessWidget {
  const VaultSearchToolbar(this.count, {super.key});

  final int count;

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final ui = context.watch<DriveUiProvider>();
    final theme = Theme.of(context);
    final labels = {
      SearchOrder.relevance: settings.t('search_relevance'),
      SearchOrder.nameAscending: settings.t('search_az'),
      SearchOrder.nameDescending: settings.t('search_za'),
    };
    return Padding(
      padding: const EdgeInsets.only(left: 16, right: 6),
      child: Row(
        children: [
          Expanded(
            child: Text(
              settings.t('search_results_count', {'count': '$count'}),
              style: theme.textTheme.labelLarge?.copyWith(
                color: theme.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
          TextButton.icon(
            icon: const Icon(Icons.sort_rounded, size: 18),
            label: Text(labels[ui.searchOrder]!),
            onPressed: () => showAppOptionsSheet<SearchOrder>(
              context,
              title: settings.t('sort_sheet_title'),
              options: [
                for (final entry in labels.entries)
                  AppSheetOption(
                    value: entry.key,
                    label: entry.value,
                    icon: entry.key == SearchOrder.relevance
                        ? Icons.search_rounded
                        : Icons.sort_by_alpha_rounded,
                    selected: ui.searchOrder == entry.key,
                  ),
              ],
              onSelected: ui.setSearchOrder,
            ),
          ),
        ],
      ),
    );
  }
}
