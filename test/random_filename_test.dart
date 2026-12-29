import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/utils/entry_name.dart';
import 'package:televault/utils/random_filename.dart';

void main() {
  group('generateRandomFileName', () {
    test('preserves extension and passes entry name validation', () {
      final rng = Random(42);
      final name = generateRandomFileName('my secret video.mp4', random: rng);
      expect(name, matches(RegExp(r'^[a-z0-9]{12}\.mp4$')));
      expect(validateVaultEntryName(name), isNull);

      final comic = generateRandomFileName('One Piece 01.cbz', random: rng);
      expect(comic, matches(RegExp(r'^[a-z0-9]{12}\.cbz$')));
      expect(validateVaultEntryName(comic), isNull);
    });

    test('handles files without extension and dotfiles', () {
      final rng = Random(7);
      expect(
        generateRandomFileName('README', stemLength: 10, random: rng),
        matches(RegExp(r'^[a-z0-9]{10}$')),
      );
      expect(
        generateRandomFileName('.gitignore', stemLength: 10, random: rng),
        matches(RegExp(r'^[a-z0-9]{10}$')),
      );
    });
  });

  group('generateRandomVaultPath', () {
    test('preserves parent folder and extension', () {
      final path = generateRandomVaultPath(
        '/Videos/2026/clip.mp4',
        random: Random(1),
      );
      expect(path, matches(RegExp(r'^/Videos/2026/[a-z0-9]{12}\.mp4$')));
    });

    test('normalizes root path cleanly', () {
      final path = generateRandomVaultPath('/photo.jpg', random: Random(2));
      expect(path, matches(RegExp(r'^/[a-z0-9]{12}\.jpg$')));
    });

    test('avoids collisions when usedPaths is provided', () {
      final used = <String>{};
      final first = generateRandomVaultPath(
        '/a/file.mp4',
        random: Random(99),
        usedPaths: used,
      );
      // Force the first call to collide by creating a fresh Random with the same seed.
      final second = generateRandomVaultPath(
        '/a/file.mp4',
        random: Random(99),
        usedPaths: used,
      );
      expect(second, isNot(equals(first)));
      expect(used, containsAll(<String>[first, second]));
    });
  });
}
