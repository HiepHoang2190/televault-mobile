import 'dart:convert';
import 'dart:isolate';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';

import '../app_secure_storage.dart';
import 'tvenc_format.dart';

export 'tvenc_format.dart'
    show TvencAuthenticationException, TvencFormatException;

/// Thrown when a supplied passphrase does not match a file's `keyVerificationTag`.
class TvencWrongPassphraseException implements Exception {
  const TvencWrongPassphraseException();

  @override
  String toString() =>
      'TvencWrongPassphraseException: passphrase does not match TVENC1 header';
}

/// Per-file AES-256-GCM key and public verification tag derived via HKDF-SHA256.
class TvencDerivedFileKey {
  const TvencDerivedFileKey({
    required this.aesKeyBytes,
    required this.verificationTag,
  });

  final Uint8List aesKeyBytes;
  final Uint8List verificationTag;
}

/// Manages `TVENC1` vault passphrases, PBKDF2 master secrets, and HKDF file keys.
class TvencKeyService {
  TvencKeyService({
    required AppSecureStorage storage,
    required String accountKeyScope,
    this.pbkdf2Iterations = defaultPbkdf2Iterations,
  })  : _storage = storage,
        _accountKeyScope = accountKeyScope {
    if (pbkdf2Iterations < 1) {
      throw ArgumentError.value(
        pbkdf2Iterations,
        'pbkdf2Iterations',
        'Must be at least 1',
      );
    }
  }

  static const int defaultPbkdf2Iterations = 600000;
  static const String _scopePrefix = 'TeleVault-TVENC1-Scope:';

  final AppSecureStorage _storage;
  final String _accountKeyScope;
  final int pbkdf2Iterations;

  final Map<int, Uint8List> _masterSecretCache = <int, Uint8List>{};
  int _lockEpoch = 0;

  String get _passphraseKey => 'tvenc_passphrase_v1_$_accountKeyScope';
  String get _masterChatIndexKey => 'tvenc_master_chats_v1_$_accountKeyScope';
  String _masterSecretKey(int chatId) =>
      'tvenc_master_v1_${_accountKeyScope}_$chatId';

  /// Returns whether a vault passphrase is saved in secure storage for this account.
  Future<bool> hasSavedPassphrase() async {
    final saved = await _readSavedPassphrase();
    return saved != null && saved.isNotEmpty;
  }

  /// Persists [passphrase] and caches its derived master secret for [primaryChatId].
  Future<void> savePassphrase(
    String passphrase, {
    required int primaryChatId,
  }) async {
    if (passphrase.isEmpty) {
      throw ArgumentError.value(passphrase, 'passphrase', 'Must not be empty');
    }

    final epoch = _lockEpoch;
    final masterSecret = await deriveMasterSecret(
      passphrase,
      originChatId: primaryChatId,
    );
    if (_lockEpoch != epoch) {
      _zeroBytes(masterSecret);
      return;
    }
    await _replacePersistedPassphrase(
      passphrase: passphrase,
      chatId: primaryChatId,
      masterSecret: masterSecret,
      epoch: epoch,
    );
  }

  /// Deletes the saved passphrase and all cached master secrets from storage and RAM.
  Future<void> lockDevice() async {
    _lockEpoch++;
    final chatIds = await _readTrackedChatIds();
    chatIds.addAll(_masterSecretCache.keys);

    _clearRamCache();

    for (final chatId in chatIds) {
      await _storage.delete(_masterSecretKey(chatId));
    }
    await _storage.delete(_masterChatIndexKey);
    await _storage.delete(_passphraseKey);
  }

  /// Derives a 32-byte `VaultMasterSecret` using PBKDF2-HMAC-SHA256 on a background isolate.
  Future<Uint8List> deriveMasterSecret(
    String passphrase, {
    required int originChatId,
  }) async {
    final iterations = pbkdf2Iterations;
    final scopeInput = '$_scopePrefix$originChatId';
    return Isolate.run<Uint8List>(() async {
      final saltHash = await Sha256().hash(utf8.encode(scopeInput));
      final pbkdf2 = Pbkdf2(
        macAlgorithm: Hmac.sha256(),
        iterations: iterations,
        bits: 256,
      );
      final secretKey = await pbkdf2.deriveKey(
        secretKey: SecretKey(utf8.encode(passphrase)),
        nonce: saltHash.bytes,
      );
      final bytes = await secretKey.extractBytes();
      return Uint8List.fromList(bytes);
    });
  }

  /// Derives the per-file AES-256-GCM key and 8-byte verification tag via HKDF-SHA256.
  Future<TvencDerivedFileKey> deriveFileKeyFromMaster(
    Uint8List masterSecret,
    Uint8List fileSalt,
  ) async {
    final derived = await deriveTvencFileKey(masterSecret, fileSalt);
    return TvencDerivedFileKey(
      aesKeyBytes: derived.aesKeyBytes,
      verificationTag: derived.verificationTag,
    );
  }

  /// Resolves a fresh copy of the 32-byte `VaultMasterSecret` for [originChatId].
  ///
  /// Callers should zeroize the returned buffer when done. Returns `null` if no
  /// cached master secret or saved passphrase is available for this device.
  Future<Uint8List?> tryResolveMasterSecretForChat(int originChatId) async {
    final epoch = _lockEpoch;

    final ramMaster = _masterSecretCache[originChatId];
    if (ramMaster != null) {
      return Uint8List.fromList(ramMaster);
    }

    final storedMasterB64 = await _storage.read(_masterSecretKey(originChatId));
    if (_lockEpoch != epoch) return null;
    if (storedMasterB64 != null && storedMasterB64.isNotEmpty) {
      try {
        final decoded = base64Decode(storedMasterB64);
        if (decoded.length == 32) {
          final storedMaster = Uint8List.fromList(decoded);
          _storeRamMaster(originChatId, storedMaster);
          return Uint8List.fromList(storedMaster);
        }
      } on FormatException {
        // Fall through to passphrase derivation.
      }
    }

    final savedPassphrase = await _readSavedPassphrase();
    if (_lockEpoch != epoch ||
        savedPassphrase == null ||
        savedPassphrase.isEmpty) {
      return null;
    }

    final derivedMaster = await deriveMasterSecret(
      savedPassphrase,
      originChatId: originChatId,
    );
    if (_lockEpoch != epoch) {
      _zeroBytes(derivedMaster);
      return null;
    }
    await _persistMasterSecret(originChatId, derivedMaster, epoch: epoch);
    if (_lockEpoch != epoch) return null;
    return Uint8List.fromList(derivedMaster);
  }

  /// Attempts to resolve a matching file key from RAM cache, stored master secret,
  /// or saved passphrase (re-deriving for [header.originChatId] across vaults).
  Future<TvencDerivedFileKey?> tryResolveFileKeyForHeader(
    TvencHeader header,
  ) async {
    final epoch = _lockEpoch;

    final ramMaster = _masterSecretCache[header.originChatId];
    if (ramMaster != null) {
      final derived = await deriveFileKeyFromMaster(ramMaster, header.fileSalt);
      if (_lockEpoch != epoch) {
        _zeroBytes(derived.aesKeyBytes);
        return null;
      }
      if (_constantTimeEquals(
        derived.verificationTag,
        header.keyVerificationTag,
      )) {
        return derived;
      }
      _zeroBytes(derived.aesKeyBytes);
    }

    final storedMasterB64 =
        await _storage.read(_masterSecretKey(header.originChatId));
    if (_lockEpoch != epoch) {
      return null;
    }
    if (storedMasterB64 != null && storedMasterB64.isNotEmpty) {
      Uint8List? storedMaster;
      try {
        final decoded = base64Decode(storedMasterB64);
        if (decoded.length == 32) {
          storedMaster = Uint8List.fromList(decoded);
        }
      } on FormatException {
        storedMaster = null;
      }
      if (storedMaster != null) {
        final derived = await deriveFileKeyFromMaster(
          storedMaster,
          header.fileSalt,
        );
        if (_lockEpoch != epoch) {
          _zeroBytes(storedMaster);
          _zeroBytes(derived.aesKeyBytes);
          return null;
        }
        if (_constantTimeEquals(
          derived.verificationTag,
          header.keyVerificationTag,
        )) {
          _storeRamMaster(header.originChatId, storedMaster);
          return derived;
        }
        _zeroBytes(storedMaster);
        _zeroBytes(derived.aesKeyBytes);
      }
    }

    final savedPassphrase = await _readSavedPassphrase();
    if (_lockEpoch != epoch ||
        savedPassphrase == null ||
        savedPassphrase.isEmpty) {
      return null;
    }

    final derivedMaster = await deriveMasterSecret(
      savedPassphrase,
      originChatId: header.originChatId,
    );
    if (_lockEpoch != epoch) {
      _zeroBytes(derivedMaster);
      return null;
    }
    final derived = await deriveFileKeyFromMaster(
      derivedMaster,
      header.fileSalt,
    );
    if (_lockEpoch != epoch) {
      _zeroBytes(derivedMaster);
      _zeroBytes(derived.aesKeyBytes);
      return null;
    }
    if (_constantTimeEquals(
      derived.verificationTag,
      header.keyVerificationTag,
    )) {
      await _persistMasterSecret(
        header.originChatId,
        derivedMaster,
        epoch: epoch,
      );
      if (_lockEpoch != epoch) {
        _zeroBytes(derived.aesKeyBytes);
        return null;
      }
      return derived;
    }

    _zeroBytes(derivedMaster);
    _zeroBytes(derived.aesKeyBytes);
    return null;
  }

  /// Verifies [passphrase] against [header.keyVerificationTag] and optionally
  /// saves it in secure storage without disturbing existing secrets on mismatch.
  Future<TvencDerivedFileKey> unlockHeaderWithPassphrase(
    TvencHeader header,
    String passphrase, {
    required bool rememberInKeychain,
  }) async {
    final epoch = _lockEpoch;
    final masterSecret = await deriveMasterSecret(
      passphrase,
      originChatId: header.originChatId,
    );
    final derived = await deriveFileKeyFromMaster(
      masterSecret,
      header.fileSalt,
    );

    if (!_constantTimeEquals(
      derived.verificationTag,
      header.keyVerificationTag,
    )) {
      _zeroBytes(masterSecret);
      _zeroBytes(derived.aesKeyBytes);
      throw const TvencWrongPassphraseException();
    }

    if (rememberInKeychain && _lockEpoch == epoch) {
      await _replacePersistedPassphrase(
        passphrase: passphrase,
        chatId: header.originChatId,
        masterSecret: masterSecret,
        epoch: epoch,
      );
    } else {
      _zeroBytes(masterSecret);
    }

    return derived;
  }

  Future<String?> _readSavedPassphrase() async {
    final raw = await _storage.read(_passphraseKey);
    if (raw == null || raw.isEmpty) return null;
    try {
      return utf8.decode(base64Decode(raw));
    } on FormatException {
      return null;
    }
  }

  static String _encodePassphrase(String passphrase) {
    return base64Encode(utf8.encode(passphrase));
  }

  Future<void> _replacePersistedPassphrase({
    required String passphrase,
    required int chatId,
    required Uint8List masterSecret,
    required int epoch,
  }) async {
    final existingPassphrase = await _readSavedPassphrase();
    if (_lockEpoch != epoch) {
      _zeroBytes(masterSecret);
      return;
    }
    if (existingPassphrase != passphrase) {
      final staleChats = await _readTrackedChatIds();
      staleChats.addAll(_masterSecretCache.keys);
      if (_lockEpoch != epoch) {
        _zeroBytes(masterSecret);
        return;
      }
      _clearRamCache();
      for (final staleChatId in staleChats) {
        if (staleChatId != chatId) {
          await _storage.delete(_masterSecretKey(staleChatId));
        }
      }
      if (_lockEpoch != epoch) {
        _zeroBytes(masterSecret);
        return;
      }
      await _storage.write(_passphraseKey, _encodePassphrase(passphrase));
      await _storage.write(
        _masterSecretKey(chatId),
        base64Encode(masterSecret),
      );
      await _writeTrackedChatIds(<int>{chatId});
      if (_lockEpoch != epoch) {
        _zeroBytes(masterSecret);
        await _storage.delete(_masterSecretKey(chatId));
        await _storage.delete(_masterChatIndexKey);
        await _storage.delete(_passphraseKey);
        return;
      }
      _storeRamMaster(chatId, masterSecret);
      return;
    }

    await _persistMasterSecret(chatId, masterSecret, epoch: epoch);
  }

  Future<void> _persistMasterSecret(
    int chatId,
    Uint8List masterSecret, {
    required int epoch,
  }) async {
    if (_lockEpoch != epoch) {
      _zeroBytes(masterSecret);
      return;
    }
    _storeRamMaster(chatId, masterSecret);
    await _storage.write(_masterSecretKey(chatId), base64Encode(masterSecret));
    final chatIds = await _readTrackedChatIds();
    if (chatIds.add(chatId)) {
      await _writeTrackedChatIds(chatIds);
    }
    if (_lockEpoch != epoch) {
      _clearRamCache();
      await _storage.delete(_masterSecretKey(chatId));
      await _storage.delete(_masterChatIndexKey);
    }
  }

  void _storeRamMaster(int chatId, Uint8List masterSecret) {
    final previous = _masterSecretCache[chatId];
    if (previous != null && !identical(previous, masterSecret)) {
      _zeroBytes(previous);
    }
    _masterSecretCache[chatId] = masterSecret;
  }

  void _clearRamCache() {
    for (final secret in _masterSecretCache.values) {
      _zeroBytes(secret);
    }
    _masterSecretCache.clear();
  }

  Future<Set<int>> _readTrackedChatIds() async {
    final raw = await _storage.read(_masterChatIndexKey);
    if (raw == null || raw.isEmpty) return <int>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.whereType<int>().toSet();
      }
    } on FormatException {
      // Ignore corrupted index; individual entries will be overwritten.
    }
    return <int>{};
  }

  Future<void> _writeTrackedChatIds(Set<int> chatIds) async {
    final sorted = chatIds.toList()..sort();
    await _storage.write(_masterChatIndexKey, jsonEncode(sorted));
  }

  static bool _constantTimeEquals(Uint8List a, Uint8List b) {
    if (a.length != b.length) return false;
    var diff = 0;
    for (var i = 0; i < a.length; i++) {
      diff |= a[i] ^ b[i];
    }
    return diff == 0;
  }

  static void _zeroBytes(Uint8List bytes) {
    bytes.fillRange(0, bytes.length, 0);
  }
}
