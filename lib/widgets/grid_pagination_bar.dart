import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../utils/grid_pagination.dart';
import 'app_breakpoints.dart';
import 'app_ui_components.dart';

/// Compact pagination footer for Grid views.
///
/// Hidden when [slice.isPaginated] is false. When `totalPages > 2`, tapping the
/// Soft Primary page indicator opens a lazy `ListView.builder` bottom sheet
/// capped at 2/3 of viewport height so jumping across large vaults stays fast.
class GridPaginationBar extends StatelessWidget {
  final GridPageSlice slice;
  final Map<String, String> labels;
  final ValueChanged<int> onPageChanged;

  const GridPaginationBar({
    super.key,
    required this.slice,
    required this.labels,
    required this.onPageChanged,
  });

  String _formatRange() {
    final tpl = labels['grid_page_range'] ?? '{start}–{end} / {total}';
    return tpl
        .replaceAll('{start}', '${slice.displayStart}')
        .replaceAll('{end}', '${slice.displayEnd}')
        .replaceAll('{total}', '${slice.totalItems}');
  }

  Future<void> _openPageJumpSheet(BuildContext context) async {
    final screenHeight = MediaQuery.sizeOf(context).height;
    final viewInsetsBottom = MediaQuery.viewInsetsOf(context).bottom;
    final maxSheetHeight =
        math.max(160.0, screenHeight * 2 / 3 - viewInsetsBottom);
    final title = labels['grid_jump_to_page'] ?? 'Go to page';
    final itemTpl = labels['grid_page_item_label'] ?? 'Page {page}';

    final picked = await showModalBottomSheet<int>(
      context: context,
      useRootNavigator: true,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxWidth: 640,
        maxHeight: maxSheetHeight,
      ),
      builder: (ctx) {
        final theme = Theme.of(ctx);
        final cs = theme.colorScheme;
        return SafeArea(
          top: false,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
                child: Text(
                  title,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              const Divider(height: 1),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: slice.totalPages,
                  itemBuilder: (itemCtx, page) {
                    final selected = page == slice.currentPage;
                    final pageSlice = GridPageSlice.compute(
                      totalItems: slice.totalItems,
                      requestedPage: page,
                      pageSize: slice.pageSize,
                    );
                    final rangeText = (labels['grid_page_range'] ??
                            '{start}–{end} / {total}')
                        .replaceAll('{start}', '${pageSlice.displayStart}')
                        .replaceAll('{end}', '${pageSlice.displayEnd}')
                        .replaceAll('{total}', '${pageSlice.totalItems}');
                    return ListTile(
                      selected: selected,
                      title: Text(
                        itemTpl.replaceAll('{page}', '${page + 1}'),
                        style: TextStyle(
                          fontWeight:
                              selected ? FontWeight.w700 : FontWeight.w500,
                          color: selected ? cs.primary : null,
                        ),
                      ),
                      trailing: Text(
                        rangeText,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: selected ? cs.primary : cs.onSurfaceVariant,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                      onTap: () => Navigator.pop(itemCtx, page),
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );

    if (picked != null && picked != slice.currentPage) {
      onPageChanged(picked);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!slice.isPaginated) return const SizedBox.shrink();

    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final hPad = AppBreakpoints.horizontalInset(context);
    final canJump = slice.totalPages > 2;

    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Divider(
          height: 1,
          color: cs.outlineVariant.withValues(alpha: AppUiTokens.hairlineAlpha),
        ),
        Material(
          color: cs.surface,
          child: SafeArea(
            top: false,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 36),
              child: Padding(
                padding: EdgeInsets.symmetric(horizontal: hPad, vertical: 2),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        _formatRange(),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: cs.onSurfaceVariant,
                          fontWeight: FontWeight.w600,
                          fontFeatures: const [FontFeature.tabularFigures()],
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    IconButton(
                      key: const ValueKey('grid-page-prev'),
                      tooltip: labels['grid_page_prev'] ?? 'Previous page',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.chevron_left_rounded, size: 20),
                      onPressed: slice.hasPrevious
                          ? () => onPageChanged(slice.currentPage - 1)
                          : null,
                    ),
                    const SizedBox(width: 4),
                    Material(
                      color: AppUiTokens.softPrimaryFill(cs, brightness),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                        side: BorderSide(
                          color: AppUiTokens.softPrimaryBorder(cs, brightness),
                        ),
                      ),
                      clipBehavior: Clip.antiAlias,
                      child: InkWell(
                        key: const ValueKey('grid-page-indicator'),
                        onTap: canJump ? () => _openPageJumpSheet(context) : null,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 9,
                            vertical: 3,
                          ),
                          child: Text(
                            '${slice.currentPage + 1} / ${slice.totalPages}',
                            maxLines: 1,
                            style: theme.textTheme.labelMedium?.copyWith(
                              color: cs.primary,
                              fontWeight: FontWeight.w700,
                              fontFeatures: const [FontFeature.tabularFigures()],
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(width: 4),
                    IconButton(
                      key: const ValueKey('grid-page-next'),
                      tooltip: labels['grid_page_next'] ?? 'Next page',
                      visualDensity: VisualDensity.compact,
                      constraints: const BoxConstraints(
                        minWidth: 32,
                        minHeight: 32,
                      ),
                      padding: EdgeInsets.zero,
                      icon: const Icon(Icons.chevron_right_rounded, size: 20),
                      onPressed: slice.hasNext
                          ? () => onPageChanged(slice.currentPage + 1)
                          : null,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }
}
