import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../providers/app_settings_provider.dart';
import '../providers/session_provider.dart';
import '../services/transfer_service.dart';
import '../utils/transfer_format.dart';
import '../widgets/app_ui_components.dart';
import '../widgets/transfer_task_tile.dart';

enum TransferStatusFilter { all, active, failed, done }

/// Clears completed, cancelled, and failed tasks from [queue] and shows
/// feedback via `ScaffoldMessenger` if present.
void clearFinishedTransfersWithFeedback(
  BuildContext context,
  TransferQueue queue,
  AppSettingsProvider settings,
) {
  final finishedCount = queue.tasks
      .where(
        (t) =>
            t.status == TransferStatus.done ||
            t.status == TransferStatus.cancelled ||
            t.status == TransferStatus.failed,
      )
      .length;
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (finishedCount == 0) {
    messenger
      ?..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text(settings.t('transfers_none_to_clear'))),
      );
    return;
  }
  queue.clearFinished();
  messenger
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          settings.t('transfers_cleared_snack', {'count': '$finishedCount'}),
        ),
      ),
    );
}

class TransfersScreen extends StatefulWidget {
  final bool showAppBar;
  final bool showHeader;

  const TransfersScreen({
    super.key,
    this.showAppBar = true,
    this.showHeader = true,
  });

  @override
  State<TransfersScreen> createState() => _TransfersScreenState();
}

class _TransfersScreenState extends State<TransfersScreen> {
  TransferStatusFilter _filter = TransferStatusFilter.all;
  Timer? _floodTickTimer;

  void _syncFloodTicker(Duration? remaining) {
    if (remaining != null && _floodTickTimer == null) {
      _floodTickTimer = Timer.periodic(const Duration(seconds: 1), (_) {
        if (!mounted) {
          _floodTickTimer?.cancel();
          _floodTickTimer = null;
          return;
        }
        setState(() {});
      });
    } else if (remaining == null && _floodTickTimer != null) {
      _floodTickTimer?.cancel();
      _floodTickTimer = null;
    }
  }

  @override
  void dispose() {
    _floodTickTimer?.cancel();
    _floodTickTimer = null;
    super.dispose();
  }

  List<TransferTask> _applyFilter(List<TransferTask> tasks) {
    return switch (_filter) {
      TransferStatusFilter.all => tasks,
      TransferStatusFilter.active => tasks
          .where(
            (t) =>
                t.status == TransferStatus.queued ||
                t.status == TransferStatus.running ||
                t.status == TransferStatus.paused,
          )
          .toList(),
      TransferStatusFilter.failed =>
        tasks.where((t) => t.status == TransferStatus.failed).toList(),
      TransferStatusFilter.done => tasks
          .where(
            (t) =>
                t.status == TransferStatus.done ||
                t.status == TransferStatus.cancelled,
          )
          .toList(),
    };
  }

  void _clearFinished(TransferQueue queue, AppSettingsProvider settings) {
    clearFinishedTransfersWithFeedback(context, queue, settings);
  }

  @override
  Widget build(BuildContext context) {
    final queue = context.read<SessionProvider>().queue;
    final settings = context.watch<AppSettingsProvider>();
    final s = settings.labels;
    final cs = Theme.of(context).colorScheme;

    return StreamBuilder<void>(
      stream: queue.changes.stream,
      builder: (context, _) {
        final uploads =
            queue.tasks.where((t) => t.kind == TransferKind.upload).toList();
        final downloads =
            queue.tasks.where((t) => t.kind == TransferKind.download).toList();
        final upSpeed = queue.uploadBytesPerSecond;
        final dlSpeed = queue.downloadBytesPerSecond;
        final floodRem = queue.floodWaitRemaining;
        _syncFloodTicker(floodRem);
        final showTelemetry = upSpeed > 0 || dlSpeed > 0 || floodRem != null;

        final tabBar = TabBar(
          tabs: [
            Tab(
              text: '${settings.t('upload_tab_upload')} (${uploads.length})',
            ),
            Tab(
              text:
                  '${settings.t('upload_tab_download')} (${downloads.length})',
            ),
          ],
        );

        final body = Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (showTelemetry)
              Material(
                color: cs.surfaceContainerLow,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 8, 14, 0),
                  child: Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (upSpeed > 0)
                        AppStatusBadge(
                          label: '↑ ${formatTransferSpeed(upSpeed)}',
                        ),
                      if (dlSpeed > 0)
                        AppStatusBadge(
                          label: '↓ ${formatTransferSpeed(dlSpeed)}',
                        ),
                      if (floodRem != null)
                        AppStatusBadge(
                          label: settings.t(
                            'transfers_flood_wait',
                            {'seconds': '${floodRem.inSeconds}'},
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            Material(
              color: cs.surface,
              child: SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                child: Row(
                  children: [
                    for (final f in TransferStatusFilter.values)
                      Padding(
                        padding: const EdgeInsets.only(right: 8),
                        child: AppCapsulePill(
                          icon: switch (f) {
                            TransferStatusFilter.all =>
                              Icons.all_inclusive_rounded,
                            TransferStatusFilter.active => Icons.sync_rounded,
                            TransferStatusFilter.failed =>
                              Icons.error_outline_rounded,
                            TransferStatusFilter.done =>
                              Icons.check_circle_outline_rounded,
                          },
                          label: switch (f) {
                            TransferStatusFilter.all =>
                              s['transfers_filter_all']!,
                            TransferStatusFilter.active =>
                              s['transfers_filter_active']!,
                            TransferStatusFilter.failed =>
                              s['transfers_filter_failed']!,
                            TransferStatusFilter.done =>
                              s['transfers_filter_done']!,
                          },
                          active: _filter == f,
                          onTap: () => setState(() => _filter = f),
                        ),
                      ),
                  ],
                ),
              ),
            ),
            const Divider(height: 1),
            Expanded(
              child: TabBarView(
                children: [
                  _TaskList(
                    kind: TransferKind.upload,
                    allKindTasks: uploads,
                    tasks: _applyFilter(uploads),
                    queue: queue,
                    settings: settings,
                  ),
                  _TaskList(
                    kind: TransferKind.download,
                    allKindTasks: downloads,
                    tasks: _applyFilter(downloads),
                    queue: queue,
                    settings: settings,
                  ),
                ],
              ),
            ),
          ],
        );

        if (widget.showAppBar) {
          return DefaultTabController(
            length: 2,
            child: Scaffold(
              appBar: AppBar(
                title: Text(settings.t('transfers_title')),
                actions: [
                  IconButton(
                    key: const ValueKey<String>('transfers_clear_finished_btn'),
                    tooltip: s['upload_clear_finished'],
                    icon: const Icon(Icons.cleaning_services_outlined),
                    onPressed: () => _clearFinished(queue, settings),
                  ),
                ],
                bottom: tabBar,
              ),
              body: body,
            ),
          );
        }

        return DefaultTabController(
          length: 2,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (widget.showHeader)
                AppSectionHeader(
                  icon: Icons.swap_vert_rounded,
                  title: settings.t('transfers_title'),
                  showBottomDivider: false,
                  trailing: IconButton(
                    key: const ValueKey<String>('transfers_clear_finished_btn'),
                    constraints: const BoxConstraints.tightFor(
                      width: 36,
                      height: 36,
                    ),
                    padding: EdgeInsets.zero,
                    iconSize: 20,
                    tooltip: s['upload_clear_finished'],
                    icon: const Icon(Icons.cleaning_services_outlined),
                    onPressed: () => _clearFinished(queue, settings),
                  ),
                ),
              Material(color: cs.surface, child: tabBar),
              Expanded(child: body),
            ],
          ),
        );
      },
    );
  }
}

class _TaskList extends StatelessWidget {
  final TransferKind kind;
  final List<TransferTask> allKindTasks;
  final List<TransferTask> tasks;
  final TransferQueue queue;
  final AppSettingsProvider settings;
  const _TaskList({
    required this.kind,
    required this.allKindTasks,
    required this.tasks,
    required this.queue,
    required this.settings,
  });

  @override
  Widget build(BuildContext context) {
    final s = settings.labels;
    final hasQueuedOrPaused = allKindTasks.any(
      (t) => t.status == TransferStatus.queued || t.status == TransferStatus.paused,
    );
    final hasActive = allKindTasks.any(
      (t) =>
          t.status == TransferStatus.queued ||
          t.status == TransferStatus.running ||
          t.status == TransferStatus.paused,
    );
    final hasFailed = allKindTasks.any((t) => t.status == TransferStatus.failed);
    final paused = queue.isKindPaused(kind);
    final showActions = hasActive || hasFailed;

    final listContent = tasks.isEmpty
        ? AppEmptyState(
            icon: Icons.swap_vert_rounded,
            title: settings.t('transfers_empty'),
          )
        : ListView.builder(
            padding: const EdgeInsets.symmetric(vertical: 8),
            itemCount: tasks.length,
            itemBuilder: (context, i) {
              final t = tasks[tasks.length - 1 - i];
              return TransferTaskTile(task: t, queue: queue, settings: settings);
            },
          );

    if (!showActions) return listContent;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(14, 8, 14, 4),
          child: Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              if (hasActive)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: Icon(
                    paused ? Icons.play_arrow_rounded : Icons.pause_rounded,
                    size: 16,
                  ),
                  label: Text(
                    paused
                        ? (s['transfers_resume_all'] ?? 'Resume')
                        : (s['transfers_pause_all'] ?? 'Pause'),
                  ),
                  onPressed: () =>
                      paused ? queue.resumeKind(kind) : queue.pauseKind(kind),
                ),
              if (hasQueuedOrPaused)
                OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.close_rounded, size: 16),
                  label: Text(s['transfers_cancel_all'] ?? 'Cancel queued'),
                  onPressed: () => queue.cancelKind(kind),
                ),
              if (hasFailed)
                FilledButton.tonalIcon(
                  style: FilledButton.styleFrom(
                    visualDensity: VisualDensity.compact,
                    tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                  ),
                  icon: const Icon(Icons.refresh_rounded, size: 16),
                  label: Text(s['transfers_retry_failed'] ?? 'Retry failed'),
                  onPressed: () => queue.retryFailedKind(kind),
                ),
            ],
          ),
        ),
        const Divider(height: 1),
        Expanded(child: listContent),
      ],
    );
  }
}
