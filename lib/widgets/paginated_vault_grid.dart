import 'package:flutter/material.dart';

import '../utils/grid_pagination.dart';
import 'grid_pagination_bar.dart';

/// Reusable paginated [GridView.builder] wrapper that caps rendered items per
/// page to keep scrolling smooth and memory bounded across large vaults.
class PaginatedVaultGrid extends StatefulWidget {
  final Object resetKey;
  final int totalCount;
  final int pageSize;
  final SliverGridDelegate gridDelegate;
  final EdgeInsetsGeometry? padding;
  final double cacheExtent;
  final ScrollController? controller;
  final Widget Function(BuildContext context, int globalIndex) itemBuilder;
  final Map<String, String> labels;
  final ValueChanged<int>? onPageChanged;

  const PaginatedVaultGrid({
    super.key,
    required this.resetKey,
    required this.totalCount,
    this.pageSize = kDefaultGridPageSize,
    required this.gridDelegate,
    this.padding,
    this.cacheExtent = 300.0,
    this.controller,
    required this.itemBuilder,
    required this.labels,
    this.onPageChanged,
  });

  @override
  State<PaginatedVaultGrid> createState() => _PaginatedVaultGridState();
}

class _PaginatedVaultGridState extends State<PaginatedVaultGrid> {
  int _page = 0;
  ScrollController? _internalController;

  ScrollController get _activeController =>
      widget.controller ?? (_internalController ??= ScrollController());

  @override
  void initState() {
    super.initState();
    if (widget.controller == null) {
      _internalController = ScrollController();
    }
  }

  @override
  void didUpdateWidget(PaginatedVaultGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      if (widget.controller == null) {
        _internalController ??= ScrollController();
      } else {
        _internalController?.dispose();
        _internalController = null;
      }
    }
    if (oldWidget.resetKey != widget.resetKey && _page != 0) {
      _page = 0;
      _jumpToTop();
    }
  }

  void _jumpToTop() {
    final c = widget.controller ?? _internalController;
    if (c != null && c.hasClients) {
      c.jumpTo(0.0);
    }
  }

  void _setPage(int nextPage) {
    if (nextPage == _page) return;
    setState(() => _page = nextPage);
    _jumpToTop();
    widget.onPageChanged?.call(nextPage);
  }

  @override
  void dispose() {
    _internalController?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final slice = GridPageSlice.compute(
      totalItems: widget.totalCount,
      requestedPage: _page,
      pageSize: widget.pageSize,
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(
          child: GridView.builder(
            controller: _activeController,
            padding: widget.padding,
            cacheExtent: widget.cacheExtent,
            gridDelegate: widget.gridDelegate,
            itemCount: slice.itemCount,
            itemBuilder: (ctx, localIdx) =>
                widget.itemBuilder(ctx, slice.globalIndex(localIdx)),
          ),
        ),
        GridPaginationBar(
          slice: slice,
          labels: widget.labels,
          onPageChanged: _setPage,
        ),
      ],
    );
  }
}
