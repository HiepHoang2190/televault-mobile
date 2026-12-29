import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';

import '../../locale/app_strings.dart';
import '../../providers/app_settings_provider.dart';
import '../app_ui_components.dart';
import '../entry_tile.dart';

Map<String, String> _readLabels(BuildContext context) {
  try {
    return context.read<AppSettingsProvider>().labels;
  } catch (_) {
    return viStrings();
  }
}

/// Prompts the user to upload selected video files with or without `TVENC1` encryption.
///
/// Returns `true` to encrypt (`TVENC1`), `false` for normal unencrypted upload,
/// or `null` if cancelled/dismissed.
Future<bool?> showEncryptedUploadOptionsDialog(
  BuildContext context, {
  required List<String> videoNames,
  required int totalBytes,
  required String destFolder,
}) {
  return showDialog<bool>(
    context: context,
    barrierDismissible: true,
    builder: (ctx) => _EncryptedUploadOptionsDialog(
      videoNames: videoNames,
      totalBytes: totalBytes,
      destFolder: destFolder,
    ),
  );
}

class _EncryptedUploadOptionsDialog extends StatefulWidget {
  const _EncryptedUploadOptionsDialog({
    required this.videoNames,
    required this.totalBytes,
    required this.destFolder,
  });

  final List<String> videoNames;
  final int totalBytes;
  final String destFolder;

  @override
  State<_EncryptedUploadOptionsDialog> createState() =>
      _EncryptedUploadOptionsDialogState();
}

class _EncryptedUploadOptionsDialogState
    extends State<_EncryptedUploadOptionsDialog> {
  bool _encryptWithTvenc = true;

  @override
  Widget build(BuildContext context) {
    final labels = _readLabels(context);
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final brightness = theme.brightness;
    final maxHeight = MediaQuery.sizeOf(context).height * 0.67;

    final visibleNames = widget.videoNames.take(3).toList();
    final remainingCount = widget.videoNames.length - visibleNames.length;
    final summaryLine = labels['tvenc_upload_count_summary']!
        .replaceAll('{count}', '${widget.videoNames.length}')
        .replaceAll('{size}', formatSize(widget.totalBytes));
    final destLine = labels['tvenc_upload_dest']!
        .replaceAll('{folder}', widget.destFolder);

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
                      const AppIconBadge(
                        icon: Icons.video_file_outlined,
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
                              labels['tvenc_upload_title']!,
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
                                          Icons.movie_outlined,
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
                        const SizedBox(height: 12),
                        Material(
                          color: _encryptWithTvenc
                              ? AppUiTokens.softPrimaryFill(cs, brightness)
                              : cs.surfaceContainerLowest,
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(
                              AppUiTokens.controlRadius,
                            ),
                            side: BorderSide(
                              color: _encryptWithTvenc
                                  ? AppUiTokens.softPrimaryBorder(
                                      cs,
                                      brightness,
                                    )
                                  : cs.outlineVariant.withValues(alpha: 0.6),
                            ),
                          ),
                          clipBehavior: Clip.antiAlias,
                          child: InkWell(
                            onTap: () => setState(
                              () => _encryptWithTvenc = !_encryptWithTvenc,
                            ),
                            child: Padding(
                              padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
                              child: Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Icon(
                                    _encryptWithTvenc
                                        ? Icons.lock_rounded
                                        : Icons.lock_open_rounded,
                                    size: 20,
                                    color: _encryptWithTvenc
                                        ? cs.primary
                                        : cs.onSurfaceVariant,
                                  ),
                                  const SizedBox(width: 10),
                                  Expanded(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          labels['tvenc_upload_encrypt_title']!,
                                          style: theme.textTheme.bodyMedium
                                              ?.copyWith(
                                            fontWeight: FontWeight.w600,
                                            color: _encryptWithTvenc
                                                ? cs.primary
                                                : cs.onSurface,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          _encryptWithTvenc
                                              ? labels[
                                                  'tvenc_upload_encrypt_subtitle']!
                                              : labels[
                                                  'tvenc_upload_standard_hint']!,
                                          style: theme.textTheme.bodySmall
                                              ?.copyWith(
                                            color: cs.onSurfaceVariant,
                                            height: 1.3,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                  const SizedBox(width: 4),
                                  Switch(
                                    value: _encryptWithTvenc,
                                    onChanged: (v) =>
                                        setState(() => _encryptWithTvenc = v),
                                  ),
                                ],
                              ),
                            ),
                          ),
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
                        onPressed: () =>
                            Navigator.of(context).pop(_encryptWithTvenc),
                        child: Text(labels['tvenc_upload_start']!),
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
