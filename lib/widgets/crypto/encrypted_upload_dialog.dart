import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../locale/app_strings.dart';
import '../../providers/app_settings_provider.dart';
import '../../utils/random_filename.dart';
import '../app_ui_components.dart';
import '../entry_tile.dart';

Map<String, String> _readLabels(BuildContext context) {
  try {
    return context.read<AppSettingsProvider>().labels;
  } catch (_) {
    return viStrings();
  }
}

/// User choices collected before enqueueing file uploads.
class UploadOptionsResult {
  const UploadOptionsResult({
    required this.encryptVideos,
    required this.randomizeNames,
  });

  final bool encryptVideos;
  final bool randomizeNames;
}

/// Prompts the user for upload options (optional random file names, and
/// optional `TVENC1` encryption when at least one unencrypted video is selected).
///
/// Returns `null` if cancelled/dismissed.
Future<UploadOptionsResult?> showUploadOptionsDialog(
  BuildContext context, {
  required List<String> fileNames,
  required int videoCount,
  required int totalBytes,
  required String destFolder,
}) {
  return showDialog<UploadOptionsResult>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _UploadOptionsDialog(
      fileNames: fileNames,
      videoCount: videoCount,
      totalBytes: totalBytes,
      destFolder: destFolder,
    ),
  );
}

/// Backward-compatible wrapper for video-only encryption prompts.
///
/// Returns `true` to encrypt (`TVENC1`), `false` for normal unencrypted upload,
/// or `null` if cancelled/dismissed.
Future<bool?> showEncryptedUploadOptionsDialog(
  BuildContext context, {
  required List<String> videoNames,
  required int totalBytes,
  required String destFolder,
}) async {
  final result = await showUploadOptionsDialog(
    context,
    fileNames: videoNames,
    videoCount: videoNames.length,
    totalBytes: totalBytes,
    destFolder: destFolder,
  );
  return result?.encryptVideos;
}

class _UploadOptionsDialog extends StatefulWidget {
  const _UploadOptionsDialog({
    required this.fileNames,
    required this.videoCount,
    required this.totalBytes,
    required this.destFolder,
  });

  final List<String> fileNames;
  final int videoCount;
  final int totalBytes;
  final String destFolder;

  @override
  State<_UploadOptionsDialog> createState() => _UploadOptionsDialogState();
}

class _UploadOptionsDialogState extends State<_UploadOptionsDialog> {
  bool _encryptWithTvenc = true;
  bool _randomizeNames = false;
  late final String _sampleRandomName = widget.fileNames.isNotEmpty
      ? generateRandomFileName(widget.fileNames.first)
      : generateRandomFileName('file.bin');

  bool get _hasVideos => widget.videoCount > 0;

  @override
  Widget build(BuildContext context) {
    final labels = _readLabels(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.67;

    final visibleNames = widget.fileNames.take(3).toList();
    final remainingCount = widget.fileNames.length - visibleNames.length;
    final summaryLine = labels['upload_options_count_summary']!
        .replaceAll('{count}', '${widget.fileNames.length}')
        .replaceAll('{size}', formatSize(widget.totalBytes));
    final destLine = labels['tvenc_upload_dest']!
        .replaceAll('{folder}', widget.destFolder);
    final title = _hasVideos
        ? labels['tvenc_upload_title']!
        : labels['upload_options_title']!;
    final confirmLabel = _hasVideos
        ? labels['tvenc_upload_start']!
        : labels['upload_action_start']!;

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
      },
      child: Focus(
        autofocus: true,
        child: Dialog(
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(AppUiTokens.cardRadius),
            side: BorderSide(
              color: cs.outlineVariant.withValues(alpha: 0.45),
            ),
          ),
          clipBehavior: Clip.antiAlias,
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 440,
              maxHeight: maxHeight,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 18, 12, 12),
                  child: Row(
                    children: [
                      AppIconBadge(
                        icon: _hasVideos
                            ? Icons.video_file_outlined
                            : Icons.upload_file_outlined,
                        size: 36,
                        iconSize: 18,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text(
                              title,
                              style: theme.textTheme.titleMedium?.copyWith(
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            const SizedBox(height: 2),
                            Text(
                              summaryLine,
                              style: theme.textTheme.bodySmall?.copyWith(
                                color: cs.onSurfaceVariant,
                              ),
                            ),
                          ],
                        ),
                      ),
                      IconButton(
                        icon: const Icon(Icons.close_rounded, size: 20),
                        visualDensity: VisualDensity.compact,
                        onPressed: () => Navigator.of(context).pop(null),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Flexible(
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.fromLTRB(20, 16, 20, 16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        DecoratedBox(
                          decoration: BoxDecoration(
                            color: cs.surfaceContainerHigh,
                            borderRadius:
                                BorderRadius.circular(AppUiTokens.controlRadius),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.all(12),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                for (final name in visibleNames)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: Row(
                                      children: [
                                        Icon(
                                          _hasVideos
                                              ? Icons.movie_outlined
                                              : Icons.insert_drive_file_outlined,
                                          size: 16,
                                          color: cs.onSurfaceVariant,
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: Text(
                                            name,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: theme.textTheme.bodySmall
                                                ?.copyWith(
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                if (remainingCount > 0)
                                  Padding(
                                    padding: const EdgeInsets.only(bottom: 4),
                                    child: Text(
                                      labels['tvenc_upload_more_files']!
                                          .replaceAll(
                                        '{count}',
                                        '$remainingCount',
                                      ),
                                      style:
                                          theme.textTheme.bodySmall?.copyWith(
                                        color: cs.onSurfaceVariant,
                                      ),
                                    ),
                                  ),
                                Text(
                                  destLine,
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: theme.textTheme.bodySmall?.copyWith(
                                    color: cs.onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        if (_hasVideos) ...[
                          const SizedBox(height: 12),
                          _OptionToggleCard(
                            selected: _encryptWithTvenc,
                            icon: _encryptWithTvenc
                                ? Icons.lock_rounded
                                : Icons.lock_open_rounded,
                            title: labels['tvenc_upload_encrypt_title']!,
                            subtitle: _encryptWithTvenc
                                ? labels['tvenc_upload_encrypt_subtitle']!
                                : labels['tvenc_upload_standard_hint']!,
                            switchKey: const ValueKey('upload-encrypt-switch'),
                            cs: cs,
                            brightness: brightness,
                            onChanged: (v) =>
                                setState(() => _encryptWithTvenc = v),
                          ),
                        ],
                        const SizedBox(height: 12),
                        _OptionToggleCard(
                          selected: _randomizeNames,
                          icon: Icons.shuffle_rounded,
                          title: labels['upload_random_name_title']!,
                          subtitle: _randomizeNames
                              ? labels['upload_random_name_preview']!
                                  .replaceAll('{example}', _sampleRandomName)
                              : labels['upload_random_name_subtitle']!,
                          switchKey: const ValueKey('upload-random-name-switch'),
                          cs: cs,
                          brightness: brightness,
                          onChanged: (v) =>
                              setState(() => _randomizeNames = v),
                        ),
                      ],
                    ),
                  ),
                ),
                const Divider(height: 1),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
                  child: Row(
                    mainAxisAlignment: MainAxisAlignment.end,
                    children: [
                      TextButton(
                        onPressed: () => Navigator.of(context).pop(null),
                        child: Text(labels['action_cancel']!),
                      ),
                      const SizedBox(width: 8),
                      FilledButton(
                        key: const ValueKey('upload-options-confirm-btn'),
                        onPressed: () => Navigator.of(context).pop(
                          UploadOptionsResult(
                            encryptVideos: _hasVideos && _encryptWithTvenc,
                            randomizeNames: _randomizeNames,
                          ),
                        ),
                        child: Text(confirmLabel),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _OptionToggleCard extends StatelessWidget {
  const _OptionToggleCard({
    required this.selected,
    required this.icon,
    required this.title,
    required this.subtitle,
    required this.switchKey,
    required this.cs,
    required this.brightness,
    required this.onChanged,
  });

  final bool selected;
  final IconData icon;
  final String title;
  final String subtitle;
  final Key switchKey;
  final ColorScheme cs;
  final Brightness brightness;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Material(
      color: selected
          ? AppUiTokens.softPrimaryFill(cs, brightness)
          : cs.surfaceContainerLowest,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(AppUiTokens.controlRadius),
        side: BorderSide(
          color: selected
              ? AppUiTokens.softPrimaryBorder(cs, brightness)
              : cs.outlineVariant.withValues(alpha: 0.6),
        ),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => onChanged(!selected),
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.center,
            children: [
              Icon(
                icon,
                size: 20,
                color: selected ? cs.primary : cs.onSurfaceVariant,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: theme.textTheme.bodyMedium?.copyWith(
                        fontWeight: FontWeight.w600,
                        color: selected ? cs.primary : cs.onSurface,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: cs.onSurfaceVariant,
                        height: 1.3,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 4),
              Switch(
                key: switchKey,
                value: selected,
                onChanged: onChanged,
              ),
            ],
          ),
        ),
      ),
    );
  }
}
