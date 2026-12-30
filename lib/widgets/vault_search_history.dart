import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/drive_ui_provider.dart';
import '../services/index_db.dart';
import '../utils/search_history.dart';

Future<void> rememberSearch(IndexDb db, String query) async {
  if (query.trim().isEmpty) return;
  try {
    await db.setSearchHistory(
      addSearchHistory(await db.getSearchHistory(), query),
    );
  } catch (_) {
    // Saving a recent term must never block opening a search result.
  }
}

class VaultSearchHistory extends StatefulWidget {
  const VaultSearchHistory({super.key, required this.db});

  final IndexDb db;

  @override
  State<VaultSearchHistory> createState() => _VaultSearchHistoryState();
}

class _VaultSearchHistoryState extends State<VaultSearchHistory> {
  List<String>? _terms;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final terms = await widget.db.getSearchHistory();
      if (mounted) setState(() => _terms = terms);
    } catch (_) {
      if (mounted) setState(() => _terms = []);
    }
  }

  Future<void> _replace(List<String> terms) async {
    setState(() => _terms = terms);
    try {
      await widget.db.setSearchHistory(terms);
    } catch (_) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            context.read<AppSettingsProvider>().t('search_history_failed'),
          ),
        ),
      );
      await _load();
    }
  }

  @override
  Widget build(BuildContext context) {
    final settings = context.watch<AppSettingsProvider>();
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final terms = _terms;
    if (terms == null) return const SizedBox.shrink();
    return ListView(
      padding: const EdgeInsets.symmetric(horizontal: 8),
      children: [
        Padding(
          padding: const EdgeInsets.only(left: 8),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  settings.t('search_recent_title'),
                  style: theme.textTheme.titleSmall?.copyWith(
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (terms.isNotEmpty)
                TextButton(
                  onPressed: () => _replace([]),
                  child: Text(settings.t('search_clear_history')),
                ),
            ],
          ),
        ),
        if (terms.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 48),
            child: Text(
              settings.t('search_history_empty'),
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium?.copyWith(
                color: cs.onSurfaceVariant,
              ),
            ),
          ),
        for (final term in terms)
          ListTile(
            key: ValueKey(term),
            contentPadding: const EdgeInsets.only(left: 8),
            minLeadingWidth: 20,
            leading: Icon(
              Icons.history_rounded,
              size: 20,
              color: cs.onSurfaceVariant,
            ),
            title: Text(
              term,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: theme.textTheme.bodyMedium,
            ),
            trailing: IconButton(
              tooltip: settings.t('search_remove_term', {'term': term}),
              onPressed: () => _replace(removeSearchHistoryItem(_terms!, term)),
              icon: const Icon(Icons.close_rounded, size: 17),
            ),
            onTap: () {
              FocusManager.instance.primaryFocus?.unfocus();
              context.read<DriveUiProvider>().setSearchQuery(term);
              rememberSearch(widget.db, term);
            },
          ),
      ],
    );
  }
}
