import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../models/vault_tree.dart';
import '../providers/app_settings_provider.dart';
import '../providers/vault_provider.dart';
import 'app_ui_components.dart';

/// Opens the same bottom sheet used by the adjacent sort control.
class BrowseScopeDropdown extends StatelessWidget {
  const BrowseScopeDropdown({super.key, this.compactOverride});

  /// Show only the icon and chevron when space is limited.
  final bool? compactOverride;

  @override
  Widget build(BuildContext context) {
    final vp = context.watch<VaultProvider>();
    final s = context.watch<AppSettingsProvider>().labels;
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;

    final options = [
      for (final scope in BrowseScope.values)
        AppSheetOption<BrowseScope>(
          value: scope,
          label: s['scope_${scope.name}']!,
          subtitle: s['scope_${scope.name}_hint'],
          icon: switch (scope) {
            BrowseScope.folders =>
              vp.scope == scope ? Icons.folder_rounded : Icons.folder_outlined,
            BrowseScope.stories =>
              vp.scope == scope
                  ? Icons.auto_stories_rounded
                  : Icons.auto_stories_outlined,
            BrowseScope.files =>
              vp.scope == scope
                  ? Icons.insert_drive_file_rounded
                  : Icons.insert_drive_file_outlined,
          },
          selected: vp.scope == scope,
        ),
    ];
    final current = options.firstWhere((option) => option.selected);
    final isCustomScope = vp.scope != BrowseScope.folders;
    final screenWidth = MediaQuery.sizeOf(context).width;
    final compactTrigger = compactOverride ?? false;
    final isNarrow = screenWidth < 360;
    final double maxLabelWidth = screenWidth >= 600
        ? 220.0
        : (isNarrow ? 120.0 : 156.0);

    final Color bg = isCustomScope
        ? AppUiTokens.softPrimaryFill(cs, brightness)
        : cs.surfaceContainerLow;
    final Color fg = isCustomScope ? cs.primary : cs.onSurface;

    return Tooltip(
      message: s['scope_dropdown_tooltip'] ?? current.label,
      child: Material(
        color: bg,
        shape: StadiumBorder(
          side: isCustomScope
              ? BorderSide(color: AppUiTokens.softPrimaryBorder(cs, brightness))
              : BorderSide.none,
        ),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          key: const ValueKey<String>('browse-scope-dropdown'),
          onTap: () => showAppOptionsSheet<BrowseScope>(
            context,
            title: s['scope_dropdown_title']!,
            options: options,
            onSelected: vp.setScope,
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(minHeight: 36),
            child: Padding(
              padding: EdgeInsets.symmetric(
                horizontal: (compactTrigger || isNarrow) ? 8 : 11,
                vertical: 6,
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(current.icon, size: 16, color: cs.primary),
                  if (!compactTrigger) ...[
                    SizedBox(width: isNarrow ? 4 : 6),
                    Flexible(
                      child: ConstrainedBox(
                        constraints: BoxConstraints(maxWidth: maxLabelWidth),
                        child: Text(
                          current.label,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: theme.textTheme.titleSmall?.copyWith(
                            fontSize: 13.5,
                            fontWeight: FontWeight.w700,
                            color: fg,
                            height: 1.2,
                          ),
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(width: 2),
                  Icon(
                    Icons.keyboard_arrow_down_rounded,
                    size: 17,
                    color: cs.primary,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
