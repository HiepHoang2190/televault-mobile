import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';

Uint8List _patternBytes(int length) {
  final out = Uint8List(length);
  for (var i = 0; i < length; i++) {
    out[i] = (i * 37 + 13) & 0xFF;
  }
  return out;
}

void main() {
  late Directory tempDir;
  late AppSecureStorage storage;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('tvenc_format_test_');
    storage = AppSecureStorage(
      supportDirectory: () async => tempDir,
      useFileStore: true,
    );
  });

  tearDown(() {
    if (tempDir.existsSync()) {
      tempDir.deleteSync(recursive: true);
    }
  });

  TvencKeyService makeKeyService({int iterations = 2000}) {
    return TvencKeyService(
      storage: storage,
      accountKeyScope: 'acc_test_1',
      pbkdf2Iterations: iterations,
    );
  }

  test('exposes expected default chunk size and PBKDF2 iteration constants', () {
    expect(TvencCipher.defaultChunkSize, 4 * 1024 * 1024);
    expect(TvencKeyService.defaultPbkdf2Iterations, 600000);

    final defaultService = TvencKeyService(
      storage: storage,
      accountKeyScope: 'acc_defaults',
    );
    expect(defaultService.pbkdf2Iterations, 600000);
  });

  test('encrypts and round-trips 3500-byte payload (4 chunks) with TVENC1 header and metadata', () async {
    const originChatId = -1001234567890;
    const chunkSize = 1024;
    const payloadSize = 3500; // 1024, 1024, 1024, 428

    final keyService = makeKeyService();
    final masterSecret = await keyService.deriveMasterSecret(
      'correct horse battery staple',
      originChatId: originChatId,
    );

    final plainFile = File(p.join(tempDir.path, 'input.mp4'));
    final expectedBytes = _patternBytes(payloadSize);
    await plainFile.writeAsBytes(expectedBytes, flush: true);

    final encryptedFile = File(p.join(tempDir.path, 'payload.tvenc'));
    final encryptProgress = <(int, int)>[];
    await TvencCipher.encryptFile(
      source: plainFile,
      dest: encryptedFile,
      originChatId: originChatId,
      masterSecret: masterSecret,
      meta: const TvencEmbeddedMeta(
        originalName: 'Ky_Niem_Da_Lat_4K.mp4',
        mimeType: 'video/mp4',
      ),
      chunkPlaintextSize: chunkSize,
      onProgress: (processed, total) => encryptProgress.add((processed, total)),
    );

    final rawEncrypted = await encryptedFile.readAsBytes();
    expect(String.fromCharCodes(rawEncrypted.sublist(0, 6)), 'TVENC1');
    expect(rawEncrypted[6], 0x01);
    expect(rawEncrypted[7], 0x01);
    expect(encryptProgress, isNotEmpty);
    expect(encryptProgress.last, (payloadSize, payloadSize));

    final raf = await encryptedFile.open(mode: FileMode.read);
    try {
      final header = await TvencCipher.readHeader(raf);
      expect(header.originChatId, originChatId);
      expect(header.originalPlaintextSize, payloadSize);
      expect(header.chunkPlaintextSize, chunkSize);
      expect(header.fileSalt.length, 16);
      expect(header.baseNonce.length, 12);
      expect(header.keyVerificationTag.length, 8);
      expect(header.dataStartOffset, 68 + header.metaCipherLen + 16);
      expect(header.totalChunks, 4);

      final expectedEncryptedLength =
          header.dataStartOffset + payloadSize + header.totalChunks * 16;
      expect(rawEncrypted.length, expectedEncryptedLength);

      final derived = await keyService.deriveFileKeyFromMaster(
        masterSecret,
        header.fileSalt,
      );
      expect(derived.aesKeyBytes.length, 32);
      expect(derived.verificationTag, header.keyVerificationTag);

      final meta = await TvencCipher.decryptMetadata(raf, header, derived.aesKeyBytes);
      expect(meta.originalName, 'Ky_Niem_Da_Lat_4K.mp4');
      expect(meta.mimeType, 'video/mp4');

      final chunk0 = await TvencCipher.decryptChunk(raf, header, derived.aesKeyBytes, 0);
      final chunk1 = await TvencCipher.decryptChunk(raf, header, derived.aesKeyBytes, 1);
      final chunk2 = await TvencCipher.decryptChunk(raf, header, derived.aesKeyBytes, 2);
      final chunk3 = await TvencCipher.decryptChunk(raf, header, derived.aesKeyBytes, 3);

      expect(chunk0, expectedBytes.sublist(0, 1024));
      expect(chunk1, expectedBytes.sublist(1024, 2048));
      expect(chunk2, expectedBytes.sublist(2048, 3072));
      expect(chunk3, expectedBytes.sublist(3072, 3500));

      final decryptedOut = File(p.join(tempDir.path, 'restored.mp4'));
      final decryptProgress = <(int, int)>[];
      await TvencCipher.decryptToFile(
        encryptedSource: encryptedFile,
        plainDest: decryptedOut,
        fileAesKey: derived.aesKeyBytes,
        onProgress: (written, total) => decryptProgress.add((written, total)),
      );

      expect(await decryptedOut.readAsBytes(), expectedBytes);
      expect(decryptProgress.last, (payloadSize, payloadSize));
    } finally {
      await raf.close();
    }

    // Re-encrypting the same file must use fresh random fileSalt and baseNonce.
    final encryptedFile2 = File(p.join(tempDir.path, 'payload2.tvenc'));
    await TvencCipher.encryptFile(
      source: plainFile,
      dest: encryptedFile2,
      originChatId: originChatId,
      masterSecret: masterSecret,
      meta: const TvencEmbeddedMeta(
        originalName: 'Ky_Niem_Da_Lat_4K.mp4',
        mimeType: 'video/mp4',
      ),
      chunkPlaintextSize: chunkSize,
    );
    final raf1 = await encryptedFile.open(mode: FileMode.read);
    final raf2 = await encryptedFile2.open(mode: FileMode.read);
    try {
      final h1 = await TvencCipher.readHeader(raf1);
      final h2 = await TvencCipher.readHeader(raf2);
      expect(h2.fileSalt, isNot(equals(h1.fileSalt)));
      expect(h2.baseNonce, isNot(equals(h1.baseNonce)));
    } finally {
      await raf1.close();
      await raf2.close();
    }
  });

  group('tamper and truncation defenses', () {
    const originChatId = -100555666;
    const chunkSize = 1024;
    const payloadSize = 3500;

    late File encryptedFile;
    late TvencHeader originalHeader;
    late Uint8List fileAesKey;

    setUp(() async {
      final keyService = makeKeyService();
      final masterSecret = await keyService.deriveMasterSecret(
        'vault-pass-123',
        originChatId: originChatId,
      );
      final plainFile = File(p.join(tempDir.path, 'tamper_src.mp4'));
      await plainFile.writeAsBytes(_patternBytes(payloadSize), flush: true);

      encryptedFile = File(p.join(tempDir.path, 'tamper.tvenc'));
      await TvencCipher.encryptFile(
        source: plainFile,
        dest: encryptedFile,
        originChatId: originChatId,
        masterSecret: masterSecret,
        meta: const TvencEmbeddedMeta(
          originalName: 'secret.mp4',
          mimeType: 'video/mp4',
        ),
        chunkPlaintextSize: chunkSize,
      );

      final raf = await encryptedFile.open(mode: FileMode.read);
      try {
        originalHeader = await TvencCipher.readHeader(raf);
        final derived = await keyService.deriveFileKeyFromMaster(
          masterSecret,
          originalHeader.fileSalt,
        );
        fileAesKey = derived.aesKeyBytes;
      } finally {
        await raf.close();
      }
    });

    test('mutating originalPlaintextSize in header bytes 16..23 breaks metadata authentication', () async {
      final bytes = Uint8List.fromList(await encryptedFile.readAsBytes());
      bytes[16] ^= 0x01; // flip LSB of originalPlaintextSize
      final tampered = File(p.join(tempDir.path, 'tampered_header.tvenc'));
      await tampered.writeAsBytes(bytes, flush: true);

      final raf = await tampered.open(mode: FileMode.read);
      try {
        final tamperedHeader = await TvencCipher.readHeader(raf);
        await expectLater(
          () => TvencCipher.decryptMetadata(raf, tamperedHeader, fileAesKey),
          throwsA(isA<TvencAuthenticationException>()),
        );
        // Also verify passing the pre-mutation header fails because AAD is read from disk.
        await expectLater(
          () => TvencCipher.decryptMetadata(raf, originalHeader, fileAesKey),
          throwsA(isA<TvencAuthenticationException>()),
        );
      } finally {
        await raf.close();
      }
    });

    test('swapping ciphertext bytes of chunk 0 and chunk 1 fails chunk authentication', () async {
      final bytes = Uint8List.fromList(await encryptedFile.readAsBytes());
      const encodedChunkLen = chunkSize + 16;
      final offset0 = originalHeader.dataStartOffset;
      final offset1 = offset0 + encodedChunkLen;

      final chunk0Bytes = Uint8List.fromList(bytes.sublist(offset0, offset0 + encodedChunkLen));
      final chunk1Bytes = Uint8List.fromList(bytes.sublist(offset1, offset1 + encodedChunkLen));
      bytes.setRange(offset0, offset0 + encodedChunkLen, chunk1Bytes);
      bytes.setRange(offset1, offset1 + encodedChunkLen, chunk0Bytes);

      final swapped = File(p.join(tempDir.path, 'swapped_chunks.tvenc'));
      await swapped.writeAsBytes(bytes, flush: true);

      final raf = await swapped.open(mode: FileMode.read);
      try {
        final header = await TvencCipher.readHeader(raf);
        await expectLater(
          () => TvencCipher.decryptChunk(raf, header, fileAesKey, 0),
          throwsA(isA<TvencAuthenticationException>()),
        );
        await expectLater(
          () => TvencCipher.decryptChunk(raf, header, fileAesKey, 1),
          throwsA(isA<TvencAuthenticationException>()),
        );
      } finally {
        await raf.close();
      }
    });

    test('truncating final chunk and adjusting header size causes chunk 2 to fail authentication as final', () async {
      final bytes = Uint8List.fromList(await encryptedFile.readAsBytes());
      const encodedChunkLen = chunkSize + 16;
      final endAfterChunk2 = originalHeader.dataStartOffset + 3 * encodedChunkLen;

      // Truncate chunk 3 (the 428-byte final chunk) and forge header size to 3072 (3 full chunks).
      final truncated = Uint8List.fromList(bytes.sublist(0, endAfterChunk2));
      final bd = ByteData.sublistView(truncated);
      bd.setUint64(16, 3 * chunkSize, Endian.little);

      final truncatedFile = File(p.join(tempDir.path, 'truncated_chunk3.tvenc'));
      await truncatedFile.writeAsBytes(truncated, flush: true);

      final raf = await truncatedFile.open(mode: FileMode.read);
      try {
        final forgedHeader = await TvencCipher.readHeader(raf);
        expect(forgedHeader.totalChunks, 3);
        // Chunk 2 was encrypted with isFinalChunk == 0, so authenticating it as final (1) must fail.
        await expectLater(
          () => TvencCipher.decryptChunk(raf, forgedHeader, fileAesKey, 2),
          throwsA(isA<TvencAuthenticationException>()),
        );
      } finally {
        await raf.close();
      }

      // decryptToFile must also fail and not leave behind a partial plaintext file.
      final plainOut = File(p.join(tempDir.path, 'should_not_exist.mp4'));
      await expectLater(
        () => TvencCipher.decryptToFile(
          encryptedSource: truncatedFile,
          plainDest: plainOut,
          fileAesKey: fileAesKey,
        ),
        throwsA(isA<TvencAuthenticationException>()),
      );
      expect(plainOut.existsSync(), isFalse);
    });

    test('rejects invalid magic, version, flags, and oversized metadata length', () async {
      final base = Uint8List.fromList(await encryptedFile.readAsBytes());

      Future<void> expectFormatError(Uint8List bytes) async {
        final f = File(p.join(tempDir.path, 'bad_${bytes.hashCode}.tvenc'));
        await f.writeAsBytes(bytes, flush: true);
        final raf = await f.open(mode: FileMode.read);
        try {
          await expectLater(
            () => TvencCipher.readHeader(raf),
            throwsA(isA<TvencFormatException>()),
          );
        } finally {
          await raf.close();
        }
      }

      final badMagic = Uint8List.fromList(base)..[0] = 0x58;
      await expectFormatError(badMagic);

      final badVersion = Uint8List.fromList(base)..[6] = 0x02;
      await expectFormatError(badVersion);

      final badFlags = Uint8List.fromList(base)..[7] = 0x00;
      await expectFormatError(badFlags);

      final hugeMeta = Uint8List.fromList(base);
      ByteData.sublistView(hugeMeta).setUint32(64, 65537, Endian.little);
      await expectFormatError(hugeMeta);
    });
  });

  group('TvencKeyService passphrase management and cross-vault unlock', () {
    const primaryChatId = -100111;
    const otherOriginChatId = -100999;
    const passphrase = 'my-vault-passphrase-!@#';

    test('wrong passphrase throws TvencWrongPassphraseException without corrupting saved valid passphrase', () async {
      final keyService = makeKeyService();
      await keyService.savePassphrase(passphrase, primaryChatId: primaryChatId);
      expect(await keyService.hasSavedPassphrase(), isTrue);

      final otherMaster = await keyService.deriveMasterSecret(
        passphrase,
        originChatId: otherOriginChatId,
      );
      final src = File(p.join(tempDir.path, 'cross_vault.mp4'));
      await src.writeAsBytes(_patternBytes(2048), flush: true);
      final enc = File(p.join(tempDir.path, 'cross_vault.tvenc'));
      await TvencCipher.encryptFile(
        source: src,
        dest: enc,
        originChatId: otherOriginChatId,
        masterSecret: otherMaster,
        meta: const TvencEmbeddedMeta(
          originalName: 'cross.mp4',
          mimeType: 'video/mp4',
        ),
        chunkPlaintextSize: 1024,
      );

      final raf = await enc.open(mode: FileMode.read);
      try {
        final header = await TvencCipher.readHeader(raf);

        // Wrong passphrase must fail tag check and keep the already-saved passphrase intact.
        await expectLater(
          () => keyService.unlockHeaderWithPassphrase(
            header,
            'completely-wrong-pass',
            rememberInKeychain: true,
          ),
          throwsA(isA<TvencWrongPassphraseException>()),
        );
        expect(await keyService.hasSavedPassphrase(), isTrue);

        // Simulate cold restart with fresh TvencKeyService backed by the same storage.
        final restartedService = makeKeyService();
        final resolved = await restartedService.tryResolveFileKeyForHeader(header);
        expect(resolved, isNotNull);
        expect(resolved!.verificationTag, header.keyVerificationTag);

        final meta = await TvencCipher.decryptMetadata(raf, header, resolved.aesKeyBytes);
        expect(meta.originalName, 'cross.mp4');

        // lockDevice removes saved passphrase and cached master secrets from storage and RAM.
        await restartedService.lockDevice();
        expect(await restartedService.hasSavedPassphrase(), isFalse);
        expect(await restartedService.tryResolveFileKeyForHeader(header), isNull);

        // A fresh instance must also see locked state.
        final afterLockService = makeKeyService();
        expect(await afterLockService.hasSavedPassphrase(), isFalse);
        expect(await afterLockService.tryResolveFileKeyForHeader(header), isNull);

        // unlockHeaderWithPassphrase with rememberInKeychain: false unlocks without persisting.
        final ephemeralKey = await afterLockService.unlockHeaderWithPassphrase(
          header,
          passphrase,
          rememberInKeychain: false,
        );
        expect(ephemeralKey.verificationTag, header.keyVerificationTag);
        expect(await afterLockService.hasSavedPassphrase(), isFalse);
        expect(await afterLockService.tryResolveFileKeyForHeader(header), isNull);
      } finally {
        await raf.close();
      }
    });

    test('preserves leading and trailing whitespace in saved passphrase across cross-vault unlock', () async {
      const spacedPassphrase = '  secret pass  ';
      final keyService = makeKeyService();
      await keyService.savePassphrase(
        spacedPassphrase,
        primaryChatId: primaryChatId,
      );

      final otherMaster = await keyService.deriveMasterSecret(
        spacedPassphrase,
        originChatId: otherOriginChatId,
      );
      final src = File(p.join(tempDir.path, 'spaced.mp4'));
      await src.writeAsBytes(_patternBytes(1500), flush: true);
      final enc = File(p.join(tempDir.path, 'spaced.tvenc'));
      await TvencCipher.encryptFile(
        source: src,
        dest: enc,
        originChatId: otherOriginChatId,
        masterSecret: otherMaster,
        meta: const TvencEmbeddedMeta(
          originalName: 'spaced.mp4',
          mimeType: 'video/mp4',
        ),
        chunkPlaintextSize: 1024,
      );

      final raf = await enc.open(mode: FileMode.read);
      try {
        final header = await TvencCipher.readHeader(raf);
        final restarted = makeKeyService();
        final resolved = await restarted.tryResolveFileKeyForHeader(header);
        expect(resolved, isNotNull);
        expect(resolved!.verificationTag, header.keyVerificationTag);

        final meta = await TvencCipher.decryptMetadata(
          raf,
          header,
          resolved.aesKeyBytes,
        );
        expect(meta.originalName, 'spaced.mp4');

        // Trimmed variant must NOT match the spaced passphrase.
        await expectLater(
          () => restarted.unlockHeaderWithPassphrase(
            header,
            spacedPassphrase.trim(),
            rememberInKeychain: true,
          ),
          throwsA(isA<TvencWrongPassphraseException>()),
        );
      } finally {
        await raf.close();
      }
    });

    test('lockDevice cancels caching/persistence for in-flight PBKDF2 calls', () async {
      const slowIterations = 150000;
      final keyService = makeKeyService(iterations: slowIterations);

      final saveFuture = keyService.savePassphrase(
        passphrase,
        primaryChatId: primaryChatId,
      );
      await Future<void>.delayed(const Duration(milliseconds: 5));
      await keyService.lockDevice();
      await saveFuture;

      expect(await keyService.hasSavedPassphrase(), isFalse);
      final restarted = makeKeyService(iterations: slowIterations);
      expect(await restarted.hasSavedPassphrase(), isFalse);

      // Also verify tryResolveFileKeyForHeader does not re-cache after lockDevice().
      await keyService.savePassphrase(
        passphrase,
        primaryChatId: primaryChatId,
      );
      final otherMaster = await keyService.deriveMasterSecret(
        passphrase,
        originChatId: otherOriginChatId,
      );
      final src = File(p.join(tempDir.path, 'race.mp4'));
      await src.writeAsBytes(_patternBytes(512), flush: true);
      final enc = File(p.join(tempDir.path, 'race.tvenc'));
      await TvencCipher.encryptFile(
        source: src,
        dest: enc,
        originChatId: otherOriginChatId,
        masterSecret: otherMaster,
        meta: const TvencEmbeddedMeta(
          originalName: 'race.mp4',
          mimeType: 'video/mp4',
        ),
        chunkPlaintextSize: 1024,
      );

      final raf = await enc.open(mode: FileMode.read);
      try {
        final header = await TvencCipher.readHeader(raf);
        final resolveFuture = keyService.tryResolveFileKeyForHeader(header);
        await Future<void>.delayed(const Duration(milliseconds: 5));
        await keyService.lockDevice();
        final resolved = await resolveFuture;

        expect(resolved, isNull);
        expect(await keyService.hasSavedPassphrase(), isFalse);
        expect(await restarted.tryResolveFileKeyForHeader(header), isNull);
      } finally {
        await raf.close();
      }
    });
  });

  test('round-trips 0-byte file cleanly and rejects decryptChunk with clear RangeError', () async {
    final keyService = makeKeyService();
    final masterSecret = await keyService.deriveMasterSecret(
      'empty-test-pass',
      originChatId: -1001,
    );

    final src = File(p.join(tempDir.path, 'empty.mp4'));
    await src.writeAsBytes(const <int>[], flush: true);
    final enc = File(p.join(tempDir.path, 'empty.tvenc'));
    await TvencCipher.encryptFile(
      source: src,
      dest: enc,
      originChatId: -1001,
      masterSecret: masterSecret,
      meta: const TvencEmbeddedMeta(
        originalName: 'empty.mp4',
        mimeType: 'video/mp4',
      ),
      chunkPlaintextSize: 1024,
    );

    final raf = await enc.open(mode: FileMode.read);
    try {
      final header = await TvencCipher.readHeader(raf);
      expect(header.originalPlaintextSize, 0);
      expect(header.totalChunks, 0);
      final derived = await keyService.deriveFileKeyFromMaster(
        masterSecret,
        header.fileSalt,
      );
      final meta = await TvencCipher.decryptMetadata(raf, header, derived.aesKeyBytes);
      expect(meta.originalName, 'empty.mp4');

      await expectLater(
        () => TvencCipher.decryptChunk(raf, header, derived.aesKeyBytes, 0),
        throwsA(
          isA<RangeError>().having(
            (e) => e.message,
            'message',
            'No chunks available',
          ),
        ),
      );

      final out = File(p.join(tempDir.path, 'empty_out.mp4'));
      await TvencCipher.decryptToFile(
        encryptedSource: enc,
        plainDest: out,
        fileAesKey: derived.aesKeyBytes,
      );
      expect(await out.readAsBytes(), isEmpty);
    } finally {
      await raf.close();
    }

    // encryptFile rejects chunkPlaintextSize exceeding Uint32 max.
    await expectLater(
      () => TvencCipher.encryptFile(
        source: src,
        dest: File(p.join(tempDir.path, 'bad_chunk_size.tvenc')),
        originChatId: -1001,
        masterSecret: masterSecret,
        meta: const TvencEmbeddedMeta(
          originalName: 'empty.mp4',
          mimeType: 'video/mp4',
        ),
        chunkPlaintextSize: 0x100000000,
      ),
      throwsA(isA<ArgumentError>()),
    );
  });

  test('decryptChunk fails with TvencAuthenticationException when file is shorter than chunk bounds', () async {
    final keyService = makeKeyService();
    final masterSecret = await keyService.deriveMasterSecret(
      'trunc-bounds-pass',
      originChatId: -1002,
    );
    final src = File(p.join(tempDir.path, 'trunc_src.mp4'));
    await src.writeAsBytes(_patternBytes(2048), flush: true);
    final enc = File(p.join(tempDir.path, 'trunc_full.tvenc'));
    await TvencCipher.encryptFile(
      source: src,
      dest: enc,
      originChatId: -1002,
      masterSecret: masterSecret,
      meta: const TvencEmbeddedMeta(
        originalName: 'trunc_src.mp4',
        mimeType: 'video/mp4',
      ),
      chunkPlaintextSize: 1024,
    );
    final bytes = await enc.readAsBytes();
    final shortFile = File(p.join(tempDir.path, 'trunc_short.tvenc'));
    await shortFile.writeAsBytes(bytes.sublist(0, bytes.length - 10), flush: true);

    final raf = await shortFile.open(mode: FileMode.read);
    try {
      final header = await TvencCipher.readHeader(raf);
      final derived = await keyService.deriveFileKeyFromMaster(
        masterSecret,
        header.fileSalt,
      );
      await expectLater(
        () => TvencCipher.decryptChunk(raf, header, derived.aesKeyBytes, 1),
        throwsA(isA<TvencAuthenticationException>()),
      );
    } finally {
      await raf.close();
    }
  });
}
