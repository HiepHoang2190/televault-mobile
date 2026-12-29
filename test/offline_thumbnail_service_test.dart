import 'dart:io';

import 'package:archive/archive.dart';
import 'package:cryptography/cryptography.dart';
import 'package:cryptography/dart.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/models/offline_file_record.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/encrypted_video_proxy_server.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';
import 'package:televault/services/offline_thumbnail_service.dart';
import 'package:televault/utils/file_viewer_kind.dart';

// Android's SecretKeySpec rejects empty HMAC keys. The default test backend
// accepts them, masking failures in HKDF before frame extraction starts.
class _AndroidCryptography extends DartCryptography {
  @override
  Hmac hmac(HashAlgorithm hashAlgorithm) => _AndroidHmac(hashAlgorithm);
}

class _AndroidHmac extends DartHmac {
  const _AndroidHmac(super.hashAlgorithm);

  @override
  Future<Mac> calculateMac(
    List<int> bytes, {
    required SecretKey secretKey,
    List<int> nonce = const [],
    List<int> aad = const [],
  }) async {
    if ((await secretKey.extractBytes()).isEmpty) {
      throw PlatformException(code: 'error', message: 'Empty key');
    }
    return super.calculateMac(
      bytes,
      secretKey: secretKey,
      nonce: nonce,
      aad: aad,
    );
  }
}

// Minimal valid 1x1 PNG bytes for Image.memory / cache assertions.
final Uint8List _kSamplePng = Uint8List.fromList(<int>[
  0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, // PNG signature
  0x00, 0x00, 0x00, 0x0D, 0x49, 0x48, 0x44, 0x52, // IHDR
  0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01,
  0x08, 0x06, 0x00, 0x00, 0x00, 0x1F, 0x15, 0xC4,
  0x89, 0x00, 0x00, 0x00, 0x0A, 0x49, 0x44, 0x41, // IDAT
  0x54, 0x78, 0x9C, 0x63, 0x00, 0x01, 0x00, 0x00,
  0x05, 0x00, 0x01, 0x0D, 0x0A, 0x2D, 0xB4, 0x00,
  0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, // IEND
  0x42, 0x60, 0x82,
]);

final Uint8List _kFakeJpeg = Uint8List.fromList(<int>[
  0xFF, 0xD8, 0xFF, 0xE0, 0x00, 0x10, 0x4A, 0x46, 0x49, 0x46,
  ...List<int>.generate(64, (i) => (i * 7 + 13) & 0xFF),
  0xFF, 0xD9,
]);

void main() {
  late Directory tempDir;
  late Directory thumbDir;
  late AppSecureStorage storage;
  late TvencKeyService keyService;

  const int chatId = -100555666;
  const String passphrase = 'thumb-secret-passphrase';

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('offline_thumb_test_');
    thumbDir = Directory(p.join(tempDir.path, 'thumbs'));
    storage = AppSecureStorage(
      supportDirectory: () async => tempDir,
      useFileStore: true,
    );
    keyService = TvencKeyService(
      storage: storage,
      accountKeyScope: 'thumb_test',
      pbkdf2Iterations: 2000,
      defaultPolicy: TvencAutoLockPolicy.after5Min,
    );
  });

  tearDown(() async {
    keyService.dispose();
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  Future<OfflineFileRecord> createEncryptedVideoRecord(int messageId) async {
    final src = File(p.join(tempDir.path, 'src_$messageId.mp4'));
    final dst = File(p.join(tempDir.path, 'enc_$messageId.mp4.tvenc'));
    await src.writeAsBytes(Uint8List.fromList(List<int>.generate(256, (i) => i)));
    final master = await keyService.deriveMasterSecret(
      passphrase,
      originChatId: chatId,
    );
    await TvencCipher.encryptFile(
      source: src,
      dest: dst,
      originChatId: chatId,
      masterSecret: master,
      meta: const TvencEmbeddedMeta(
        originalName: 'secret.mp4',
        mimeType: 'video/mp4',
      ),
      chunkPlaintextSize: 1024,
    );
    return OfflineFileRecord(
      chatId: chatId,
      messageId: messageId,
      vaultTitle: 'My Vault',
      vaultPath: '/Videos/secret.mp4.tvenc',
      displayName: 'secret.mp4',
      offlinePath: dst.path,
      size: await dst.length(),
      sha256: 'abc',
      kind: ViewerKind.video,
      isEncrypted: true,
      downloadedAt: DateTime.utc(2026, 12, 29),
    );
  }

  test(
    'encrypted video thumbnail requires unlock, writes encrypted .tvthumb (no raw JPEG), wipes RAM on lock, and re-decrypts without recapturing',
    () async {
      final record = await createEncryptedVideoRecord(10);
      var captureCount = 0;
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        frameCapturer: (uri) async {
          captureCount++;
          expect(uri, startsWith('http://127.0.0.1:'));
          return _kFakeJpeg;
        },
      );
      addTearDown(svc.dispose);

      // While locked: must NOT capture or return bytes.
      expect(await svc.requestThumbnail(record), isNull);
      expect(captureCount, 0);
      expect(svc.getCachedBytes(record, isVaultUnlocked: false), isNull);

      // Unlock session.
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      final first = await svc.requestThumbnail(record);
      expect(first, equals(_kFakeJpeg));
      expect(captureCount, 1);

      // Verify disk file is encrypted (.tvthumb) with no raw JPEG header.
      final tvthumbFile = File(p.join(thumbDir.path, '${chatId}_10.tvthumb'));
      expect(tvthumbFile.existsSync(), isTrue);
      final rawDisk = await tvthumbFile.readAsBytes();
      expect(rawDisk.sublist(0, 2), isNot(equals([0xFF, 0xD8])));
      expect(File(p.join(thumbDir.path, '${chatId}_10.jpg')).existsSync(), isFalse);

      // Lock session -> RAM cache immediately cleared & hidden.
      keyService.lockSession();
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(svc.isVaultUnlocked, isFalse);
      expect(svc.getCachedBytes(record, isVaultUnlocked: false), isNull);
      expect(svc.getCachedBytes(record, isVaultUnlocked: true), isNull);

      // Re-unlock -> decrypts from .tvthumb WITHOUT calling frameCapturer again!
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      final second = await svc.requestThumbnail(record);
      expect(second, equals(_kFakeJpeg));
      expect(captureCount, 1);
    },
  );

  test(
    'Android can generate an encrypted thumbnail after password unlock',
    () async {
      final record = await createEncryptedVideoRecord(11);
      final raf = await File(record.offlinePath).open();
      final header = await TvencCipher.readHeader(raf).whenComplete(raf.close);
      final original = Cryptography.instance;
      addTearDown(() => Cryptography.instance = original);
      Cryptography.instance = _AndroidCryptography();
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        frameCapturer: (_) async => _kFakeJpeg,
      );
      addTearDown(svc.dispose);
      await keyService.unlockHeaderWithPassphrase(
        header,
        passphrase,
        rememberInKeychain: true,
      );

      expect(await svc.requestThumbnail(record), equals(_kFakeJpeg));
      expect(
        File(p.join(thumbDir.path, '${chatId}_11.tvthumb')).existsSync(),
        isTrue,
      );
    },
  );

  test('plain video caches .jpg and cbz caches page 0', () async {
    final plainVideo = File(p.join(tempDir.path, 'plain.mp4'));
    await plainVideo.writeAsBytes([1, 2, 3, 4]);
    final videoRec = OfflineFileRecord(
      chatId: chatId,
      messageId: 20,
      vaultTitle: 'My Vault',
      vaultPath: '/Videos/plain.mp4',
      displayName: 'plain.mp4',
      offlinePath: plainVideo.path,
      size: 4,
      sha256: 'v',
      kind: ViewerKind.video,
      isEncrypted: false,
      downloadedAt: DateTime.utc(2026, 12, 29),
    );

    final archive = Archive()
      ..addFile(ArchiveFile('01.png', _kSamplePng.length, _kSamplePng));
    final cbzFile = File(p.join(tempDir.path, 'comic.cbz'));
    await cbzFile.writeAsBytes(ZipEncoder().encode(archive));
    final cbzRec = OfflineFileRecord(
      chatId: chatId,
      messageId: 21,
      vaultTitle: 'My Vault',
      vaultPath: '/Comics/comic.cbz',
      displayName: 'comic.cbz',
      offlinePath: cbzFile.path,
      size: await cbzFile.length(),
      sha256: 'c',
      kind: ViewerKind.comic,
      isEncrypted: false,
      downloadedAt: DateTime.utc(2026, 12, 29),
    );

    var captureCount = 0;
    final svc = OfflineThumbnailService(
      thumbRootDir: thumbDir.path,
      keyService: keyService,
      frameCapturer: (uri) async {
        captureCount++;
        expect(uri, startsWith('file://'));
        return _kFakeJpeg;
      },
    );
    addTearDown(svc.dispose);

    expect(await svc.requestThumbnail(videoRec), equals(_kFakeJpeg));
    expect(captureCount, 1);
    expect(File(p.join(thumbDir.path, '${chatId}_20.jpg')).existsSync(), isTrue);

    expect(await svc.requestThumbnail(cbzRec), equals(_kSamplePng));
    expect(
      File(p.join(thumbDir.path, '${chatId}_21.cbz.thumb')).existsSync(),
      isTrue,
    );

    await svc.removeThumbnail(chatId, 20);
    expect(File(p.join(thumbDir.path, '${chatId}_20.jpg')).existsSync(), isFalse);
  });

  test(
    'saveCapturedThumbnail persists plain .jpg and encrypted .tvthumb cleanly',
    () async {
      final encRecord = await createEncryptedVideoRecord(30);
      final plainVideo = File(p.join(tempDir.path, 'live_plain.mp4'));
      await plainVideo.writeAsBytes([1, 2, 3]);
      final plainRecord = OfflineFileRecord(
        chatId: chatId,
        messageId: 31,
        vaultTitle: 'My Vault',
        vaultPath: '/Videos/live_plain.mp4',
        displayName: 'live_plain.mp4',
        offlinePath: plainVideo.path,
        size: 3,
        sha256: 'lp',
        kind: ViewerKind.video,
        isEncrypted: false,
        downloadedAt: DateTime.utc(2026, 12, 29),
      );

      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
      );
      addTearDown(svc.dispose);

      // Plain save works regardless of lock state.
      await svc.saveCapturedThumbnail(
        chatId: chatId,
        messageId: 31,
        offlinePath: plainVideo.path,
        isEncrypted: false,
        jpegBytes: _kFakeJpeg,
      );
      expect(File(p.join(thumbDir.path, '${chatId}_31.jpg')).existsSync(), isTrue);
      expect(
        svc.getCachedBytes(plainRecord, isVaultUnlocked: false),
        equals(_kFakeJpeg),
      );

      // Encrypted save while locked must be a no-op (no plaintext leak).
      await svc.saveCapturedThumbnail(
        chatId: chatId,
        messageId: 30,
        offlinePath: encRecord.offlinePath,
        isEncrypted: true,
        jpegBytes: _kFakeJpeg,
      );
      expect(
        File(p.join(thumbDir.path, '${chatId}_30.tvthumb')).existsSync(),
        isFalse,
      );

      // Unlock and save encrypted thumbnail -> writes .tvthumb, no .jpg.
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);
      await svc.saveCapturedThumbnail(
        chatId: chatId,
        messageId: 30,
        offlinePath: encRecord.offlinePath,
        isEncrypted: true,
        jpegBytes: _kFakeJpeg,
      );
      final tvthumb = File(p.join(thumbDir.path, '${chatId}_30.tvthumb'));
      expect(tvthumb.existsSync(), isTrue);
      expect(
        (await tvthumb.readAsBytes()).sublist(0, 2),
        isNot(equals([0xFF, 0xD8])),
      );
      expect(File(p.join(thumbDir.path, '${chatId}_30.jpg')).existsSync(), isFalse);
      expect(
        svc.getCachedBytes(encRecord, isVaultUnlocked: true),
        equals(_kFakeJpeg),
      );
    },
  );

  test(
    'requestThumbnail retries encrypted video after initial empty capture and notifies listeners',
    () async {
      final encRecord = await createEncryptedVideoRecord(40);
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);

      var attempts = 0;
      var notifications = 0;
      final svc = OfflineThumbnailService(
        thumbRootDir: thumbDir.path,
        keyService: keyService,
        frameCapturer: (uri) async {
          attempts++;
          expect(uri, startsWith('http://127.0.0.1:'));
          if (attempts == 1) return null;
          return _kFakeJpeg;
        },
      );
      svc.addListener(() => notifications++);
      addTearDown(svc.dispose);

      // First attempt returns null (e.g. contention with live VideoPlayerScreen).
      expect(await svc.requestThumbnail(encRecord), isNull);
      expect(attempts, 1);
      expect(
        File(p.join(thumbDir.path, '${chatId}_40.tvthumb')).existsSync(),
        isFalse,
      );

      // Subsequent retry succeeds, writes .tvthumb, caches in RAM, and notifies.
      final notificationsBefore = notifications;
      final retried = await svc.requestThumbnail(encRecord);
      expect(retried, equals(_kFakeJpeg));
      expect(attempts, 2);
      expect(
        File(p.join(thumbDir.path, '${chatId}_40.tvthumb')).existsSync(),
        isTrue,
      );
      expect(
        svc.getCachedBytes(encRecord, isVaultUnlocked: true),
        equals(_kFakeJpeg),
      );
      expect(notifications, greaterThan(notificationsBefore));
    },
  );

  test(
    'decryptChunk returns mutable Uint8List and proxy dispose succeeds after serving chunk 0',
    () async {
      final encRecord = await createEncryptedVideoRecord(50);
      await keyService.savePassphrase(passphrase, primaryChatId: chatId);

      final encFile = File(encRecord.offlinePath);
      final raf = await encFile.open(mode: FileMode.read);
      final TvencHeader header;
      try {
        header = await TvencCipher.readHeader(raf);
      } finally {
        await raf.close();
      }

      final derived = await keyService.tryResolveFileKeyForHeader(header);
      expect(derived, isNotNull);

      final raf2 = await encFile.open(mode: FileMode.read);
      try {
        final plain = await TvencCipher.decryptChunk(
          raf2,
          header,
          derived!.aesKeyBytes,
          0,
        );
        expect(plain, isNotEmpty);
        // Must NOT throw UnsupportedError (regression for _UnmodifiableUint8ArrayView on Android).
        expect(() => plain.fillRange(0, plain.length, 0), returnsNormally);
      } finally {
        await raf2.close();
      }

      final session = await EncryptedVideoProxyServer.startSession(
        encryptedFile: encFile,
        fileAesKey: derived.aesKeyBytes,
      );
      final client = HttpClient();
      try {
        final req = await client.getUrl(session.streamUri);
        req.headers.set(HttpHeaders.rangeHeader, 'bytes=0-63');
        final res = await req.close();
        expect(res.statusCode, HttpStatus.partialContent);
        final body = await res.fold<List<int>>(
          <int>[],
          (acc, chunk) => acc..addAll(chunk),
        );
        expect(body.length, 64);
      } finally {
        client.close(force: true);
      }

      // Disposing after caching chunk 0 must not throw UnsupportedError.
      await expectLater(session.dispose(), completes);
    },
  );

  test(
    'tryExtractNativeVideoThumbnail invokes com.televault.televault/video_thumbnail MethodChannel',
    () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      const channel = MethodChannel('com.televault.televault/video_thumbnail');
      String? capturedUri;
      int? capturedMaxSide;

      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'extractThumbnail') {
          final args = call.arguments as Map<Object?, Object?>;
          capturedUri = args['uri'] as String?;
          capturedMaxSide = args['maxSide'] as int?;
          return _kFakeJpeg;
        }
        return null;
      });
      addTearDown(() {
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
            .setMockMethodCallHandler(channel, null);
      });

      final res = await OfflineThumbnailService.tryExtractNativeVideoThumbnail(
        'http://127.0.0.1:45678/stream/token/secret.mp4',
        maxSide: 384,
      );
      expect(res, equals(_kFakeJpeg));
      expect(capturedUri, 'http://127.0.0.1:45678/stream/token/secret.mp4');
      expect(capturedMaxSide, 384);
    },
  );
}
