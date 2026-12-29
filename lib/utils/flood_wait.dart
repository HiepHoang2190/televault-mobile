const int kFloodWaitBufferSeconds = 2;
const int kFloodWaitPauseThresholdSeconds = 60;

final RegExp _kFloodMarkerRe = RegExp(
  r'too many requests|FLOOD_(?:PREMIUM_)?WAIT',
  caseSensitive: false,
);
final RegExp _kFlood429Re = RegExp(
  r'(?:http|status|code|error)\s*[:=]?\s*429\b|\b429\s+(?:too\s+many|rate\s+limit)',
  caseSensitive: false,
);
final RegExp _kFloodSecondsRe = RegExp(
  r'(?:retry after|FLOOD_(?:PREMIUM_)?WAIT)[_\s:-]*(\d+)',
  caseSensitive: false,
);

/// Parses Telegram FloodWait seconds from an error message or exception.
///
/// Returns `null` if [error] is not a rate-limit / flood-wait error.
int? parseFloodWaitSeconds(Object? error) {
  if (error == null) return null;
  final msg = error.toString();
  if (!_kFlood429Re.hasMatch(msg) && !_kFloodMarkerRe.hasMatch(msg)) return null;
  final match = _kFloodSecondsRe.firstMatch(msg);
  final parsed = match != null ? int.tryParse(match.group(1) ?? '') : null;
  if (parsed != null && parsed > 0) return parsed;
  return 30;
}
