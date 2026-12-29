import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:televault/models/caption_codec.dart';
import 'package:televault/models/vault_entry.dart';
import 'package:televault/services/telegram/td_api_builders.dart';

void main() {
  group('VaultEncryptionMeta & caption_codec TVENC compatibility', () {
    test('encodes and decodes single-part (v: 1) encrypted VaultEntry', () {
      final entry = VaultEntry(
        messageId: 101,
        path: '/Videos/Clip.mp4.tvenc',
        size: 1048576,
        sha256: 'deadbeef01',
        mtime: DateTime.utc(2026, 12, 29, 0, 0),
        enc: const VaultEncryptionMeta(origExt: 'mp4'),
      );

      final encoded = encodeCaption(entry);
      final map = jsonDecode(encoded) as Map<String, dynamic>;
      expect(map['v'], 1);
      expect(map['enc'], {'v': 1, 'origExt': 'mp4'});

      final decoded = decodeCaption(101, encoded);
      expect(decoded, isNotNull);
      expect(decoded!.path, '/Videos/Clip.mp4.tvenc');
      expect(decoded.enc, isNotNull);
      expect(decoded.enc!.version, 1);
      expect(decoded.enc!.origExt, 'mp4');
      expect(decoded.isEncrypted, isTrue);
      expect(decoded.displayName, 'Clip.mp4');
    });

    test('encodes and decodes multi-part (v: 2) encrypted VaultEntry', () {
      final entry = VaultEntry(
        messageId: 202,
        path: '/Videos/Clip.mp4.tvenc',
        size: 2500000000,
        sha256: 'cafebabe02',
        mtime: DateTime.utc(2026, 12, 29, 12, 30),
        parts: const [
          VaultFilePart(messageId: 202, offset: 0, size: 1992294400),
          VaultFilePart(messageId: 203, offset: 1992294400, size: 507705600),
        ],
        enc: const VaultEncryptionMeta(origExt: 'mp4'),
      );

      final encoded = encodeCaption(entry);
      final map = jsonDecode(encoded) as Map<String, dynamic>;
      expect(map['v'], 2);
      expect(map['enc'], {'v': 1, 'origExt': 'mp4'});
      expect(map['parts'], hasLength(2));

      final decoded = decodeCaption(202, encoded);
      expect(decoded, isNotNull);
      expect(decoded!.parts, hasLength(2));
      expect(decoded.enc, isNotNull);
      expect(decoded.enc!.version, 1);
      expect(decoded.enc!.origExt, 'mp4');
      expect(decoded.isEncrypted, isTrue);
      expect(decoded.displayName, 'Clip.mp4');
    });

    test('desktop rename/move compatibility when enc field is stripped', () {
      const legacyDesktopCaption =
          '{"v":1,"path":"/Moved/Clip.mp4.tvenc","size":100,"sha256":"abc","mtime":"2026-12-29T00:00:00.000Z"}';

      final decoded = decodeCaption(303, legacyDesktopCaption);
      expect(decoded, isNotNull);
      expect(decoded!.enc, isNull);
      expect(decoded.isEncrypted, isTrue);
      expect(decoded.displayName, 'Clip.mp4');
    });

    test('displayName restores origExt when stripped name has no extension and handles case-insensitivity', () {
      final noExtEntry = VaultEntry(
        messageId: 401,
        path: '/Videos/Clip.TVENC',
        size: 100,
        sha256: 'abc',
        mtime: DateTime.utc(2026, 12, 29),
        enc: const VaultEncryptionMeta(origExt: 'mkv'),
      );
      expect(noExtEntry.isEncrypted, isTrue);
      expect(noExtEntry.displayName, 'Clip.mkv');

      final plainEntry = VaultEntry(
        messageId: 402,
        path: '/Videos/Plain.mp4',
        size: 100,
        sha256: 'abc',
        mtime: DateTime.utc(2026, 12, 29),
      );
      expect(plainEntry.isEncrypted, isFalse);
      expect(plainEntry.displayName, 'Plain.mp4');
    });

    test('encodePartCaption formats shard caption and decodeCaption skips it', () {
      final shard = encodePartCaption(777, 1);
      expect(jsonDecode(shard), {'v': 2, 'partOf': 777, 'index': 1});
      expect(decodeCaption(778, shard), isNull);
    });

    test('shouldDisableContentTypeDetection enables flag for .tvenc and .bin', () {
      expect(shouldDisableContentTypeDetection('/tmp/payload_1a2b.tvenc'), isTrue);
      expect(shouldDisableContentTypeDetection('/tmp/PAYLOAD.TVENC'), isTrue);
      expect(shouldDisableContentTypeDetection('/tmp/shard.bin'), isTrue);
      expect(shouldDisableContentTypeDetection('/tmp/clip.mp4'), isFalse);
    });
  });
}
