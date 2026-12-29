import 'dart:math';

import 'package:path/path.dart' as p;

const String _kRandomNameAlphabet = 'abcdefghijklmnopqrstuvwxyz0123456789';

/// Generates a lowercase alphanumeric stem of [length] characters using
/// `Random.secure()` by default.
String generateRandomStem({int length = 12, Random? random}) {
  final rng = random ?? Random.secure();
  final buffer = StringBuffer();
  for (var i = 0; i < length; i++) {
    buffer.write(_kRandomNameAlphabet[rng.nextInt(_kRandomNameAlphabet.length)]);
  }
  return buffer.toString();
}

/// Replaces [originalName] with a random alphanumeric stem while preserving
/// its extension (e.g. `.mp4`, `.jpg`, `.cbz`).
///
/// Files with no extension or dotfiles without a secondary extension (e.g.
/// `.gitignore`) receive just the random stem.
String generateRandomFileName(
  String originalName, {
  int stemLength = 12,
  Random? random,
}) {
  final ext = p.posix.extension(originalName);
  final stem = generateRandomStem(length: stemLength, random: random);
  if (ext.isEmpty) return stem;
  return '$stem$ext';
}

/// Replaces the basename of [destPath] with a random filename while preserving
/// the parent folder and file extension.
///
/// If [usedPaths] is provided, retries until a path not yet in [usedPaths] is
/// generated and records the chosen path inside [usedPaths].
String generateRandomVaultPath(
  String destPath, {
  int stemLength = 12,
  Random? random,
  Set<String>? usedPaths,
}) {
  final rawDir = p.posix.dirname(destPath);
  final normalizedDir = rawDir == '.' || rawDir == '/'
      ? '/'
      : '${rawDir.startsWith('/') ? rawDir : '/$rawDir'}${rawDir.endsWith('/') ? '' : '/'}';
  final baseName = p.posix.basename(destPath);

  String candidate;
  do {
    final randomName = generateRandomFileName(
      baseName,
      stemLength: stemLength,
      random: random,
    );
    candidate = '$normalizedDir$randomName';
  } while (usedPaths != null && usedPaths.contains(candidate));

  usedPaths?.add(candidate);
  return candidate;
}
