import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/crypto/tvenc_format.dart';
import 'package:televault/services/crypto/tvenc_key_service.dart';

void main() {
  late Directory tempDir;
  late AppSecureStorage storage;
  late DateTime fakeNow;

  const int chatA = -100111222;
  const int chatB = -100333444;
  const int fastIterations = 2000;
  const String passphrase = 'session-lock-passphrase';

  TvencKeyService makeService({
    TvencAutoLockPolicy defaultPolicy = TvencAutoLockPolicy.after5Min,
  }) {
    return TvencKeyService(
      storage: storage,
      accountKeyScope: 'test_autolock',
      pbkdf2Iterations: fastIterations,
      defaultPolicy: defaultPolicy,
      clock: () => fakeNow,
    );
  }

  Future<TvencHeader> createEncryptedHeader(
    TvencKeyService svc, {
    required int originChatId,
    required String name,
  }) async {
    final src = File(p.join(tempDir.path, '${name}_src.bin'));
    final dst = File(p.join(tempDir.path, '$name.tvenc'));
    await src.writeAsBytes(Uint8List.fromList(List<int>.generate(64, (i) => i)));
    final master = await svc.deriveMasterSecret(
      passphrase,
      originChatId: originChatId,
    );
    await TvencCipher.encryptFile(
      source: src,
      dest: dst,
      originChatId: originChatId,
      masterSecret: master,
      meta: TvencEmbeddedMeta(originalName: name, mimeType: 'video/mp4'),
      chunkPlaintextSize: 1024,
    );
    final raf = await dst.open();
    try {
      return await TvencCipher.readHeader(raf);
    } finally {
      await raf.close();
    }
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('tvenc_autolock_test_');
    storage = AppSecureStorage(
      supportDirectory: () async => tempDir,
      useFileStore: true,
    );
    fakeNow = DateTime.utc(2026, 12, 29, 9, 0, 0);
  });

  tearDown(() async {
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('timed policy (after5Min) keeps key in RAM only and locks on app kill', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'a.mp4');

    final derived = await svc.unlockHeaderWithPassphrase(
      header,
      passphrase,
      rememberInKeychain: true,
    );
    expect(derived.aesKeyBytes, hasLength(32));
    expect(await svc.isUnlocked(), isTrue);
    // Must NOT persist passphrase in AppSecureStorage under timed policy.
    expect(await svc.hasSavedPassphrase(), isFalse);
    expect(await svc.tryResolveFileKeyForHeader(header), isNotNull);

    // Simulate kill & restart by creating a fresh TvencKeyService over the same storage.
    final restarted = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    expect(await restarted.isUnlocked(), isFalse);
    expect(await restarted.tryResolveFileKeyForHeader(header), isNull);
  });

  test('background timeout keeps unlocked at 4m59s and locks at 5m00s', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'b.mp4');
    await svc.unlockHeaderWithPassphrase(
      header,
      passphrase,
      rememberInKeychain: true,
    );

    await svc.onAppBackgrounded();
    fakeNow = fakeNow.add(const Duration(minutes: 4, seconds: 59));
    expect(await svc.onAppResumed(), isFalse);
    expect(await svc.isUnlocked(), isTrue);
    expect(await svc.tryResolveFileKeyForHeader(header), isNotNull);

    await svc.onAppBackgrounded();
    fakeNow = fakeNow.add(const Duration(minutes: 5));
    expect(await svc.onAppResumed(), isTrue);
    expect(await svc.isUnlocked(), isFalse);
    expect(await svc.tryResolveFileKeyForHeader(header), isNull);
  });

  test('immediate policy locks right when app moves to background', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.immediate);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'c.mp4');
    await svc.unlockHeaderWithPassphrase(
      header,
      passphrase,
      rememberInKeychain: true,
    );
    expect(await svc.isUnlocked(), isTrue);

    await svc.onAppBackgrounded();
    expect(await svc.isUnlocked(), isFalse);
    expect(await svc.tryResolveFileKeyForHeader(header), isNull);
  });

  test('cross-vault originChatId unlock works in RAM-only mode', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    final headerA = await createEncryptedHeader(svc, originChatId: chatA, name: 'va.mp4');
    final headerB = await createEncryptedHeader(svc, originChatId: chatB, name: 'vb.mp4');

    await svc.unlockHeaderWithPassphrase(
      headerA,
      passphrase,
      rememberInKeychain: true,
    );
    expect(await svc.hasSavedPassphrase(), isFalse);

    final keyB = await svc.tryResolveFileKeyForHeader(headerB);
    expect(keyB, isNotNull);
    expect(keyB!.aesKeyBytes, hasLength(32));
  });

  test('switching never -> after5Min purges Keychain while keeping RAM; after5Min -> never persists', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.never);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'sw.mp4');

    await svc.savePassphrase(passphrase, primaryChatId: chatA);
    expect(await svc.hasSavedPassphrase(), isTrue);

    await svc.setAutoLockPolicy(TvencAutoLockPolicy.after5Min);
    expect(await svc.hasSavedPassphrase(), isFalse);
    expect(await svc.isUnlocked(), isTrue);
    expect(await svc.tryResolveFileKeyForHeader(header), isNotNull);

    // Fresh instance sees locked after kill.
    final killed = makeService();
    expect(await killed.getAutoLockPolicy(), TvencAutoLockPolicy.after5Min);
    expect(await killed.isUnlocked(), isFalse);

    // Switch back to never while current session is unlocked in RAM -> persists!
    await svc.setAutoLockPolicy(TvencAutoLockPolicy.never);
    expect(await svc.hasSavedPassphrase(), isTrue);
    final restarted = makeService();
    expect(await restarted.getAutoLockPolicy(), TvencAutoLockPolicy.never);
    expect(await restarted.isUnlocked(), isTrue);
    expect(await restarted.tryResolveFileKeyForHeader(header), isNotNull);
  });

  test('lockDevice preserves the selected auto-lock policy', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.never);
    await svc.setAutoLockPolicy(TvencAutoLockPolicy.after15Min);
    await svc.savePassphrase(passphrase, primaryChatId: chatA);
    expect(await svc.isUnlocked(), isTrue);

    await svc.lockDevice();
    expect(await svc.isUnlocked(), isFalse);
    expect(await svc.hasSavedPassphrase(), isFalse);
    expect(await svc.getAutoLockPolicy(), TvencAutoLockPolicy.after15Min);
  });

  test('wrong passphrase with policyOverride does not mutate saved policy or Keychain', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.never);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'neg.mp4');
    await svc.savePassphrase(passphrase, primaryChatId: chatA);

    await expectLater(
      svc.unlockHeaderWithPassphrase(
        header,
        'wrong-passphrase',
        rememberInKeychain: true,
        policyOverride: TvencAutoLockPolicy.immediate,
      ),
      throwsA(isA<TvencWrongPassphraseException>()),
    );

    expect(await svc.getAutoLockPolicy(), TvencAutoLockPolicy.never);
    expect(await svc.hasSavedPassphrase(), isTrue);
  });

  test('onAppResumed cancels in-flight onAppBackgrounded timestamp', () async {
    final svc = makeService(defaultPolicy: TvencAutoLockPolicy.after5Min);
    final header = await createEncryptedHeader(svc, originChatId: chatA, name: 'lc.mp4');
    await svc.unlockHeaderWithPassphrase(
      header,
      passphrase,
      rememberInKeychain: true,
    );

    final bgFuture = svc.onAppBackgrounded();
    final resumedLocked = await svc.onAppResumed();
    await bgFuture;

    expect(resumedLocked, isFalse);
    fakeNow = fakeNow.add(const Duration(minutes: 10));
    // Must stay unlocked because resume already happened after background call.
    expect(await svc.isUnlocked(), isTrue);
  });
}
