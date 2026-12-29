import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:path/path.dart' as p;

import '../models/offline_file_record.dart';
import '../utils/file_viewer_kind.dart';
import 'crypto/encrypted_video_proxy_server.dart';
import 'crypto/tvenc_format.dart';
import 'crypto/tvenc_key_service.dart';
import 'readers/cbz_book.dart';

/// Captures a single thumbnail frame (JPEG bytes) from [mediaUri].
typedef VideoFrameCapturer = Future<Uint8List?> Function(String mediaUri);

/// Manages privacy-safe thumbnails for offline downloads.
///
/// - Plain videos cache JPEG frames at `<thumbRootDir>/<chatId>_<messageId>.jpg`.
/// - `.cbz` comics cache page 0 at `<thumbRootDir>/<chatId>_<messageId>.cbz.thumb`.
/// - `TVENC1` encrypted videos ONLY generate/decrypt thumbnails while
///   [keyService] is unlocked. Their disk cache is encrypted with AES-256-GCM
///   (`.tvthumb`) using a key derived from the video's `fileAesKey`, so no
///   plaintext thumbnail ever touches disk. Locking the session immediately
///   zeroizes and evicts all decrypted thumbnails from RAM.
class OfflineThumbnailService extends ChangeNotifier {
  OfflineThumbnailService({
    required String thumbRootDir,
    required TvencKeyService keyService,
    VideoFrameCapturer? frameCapturer,
  })  : _thumbRootDir = thumbRootDir,
        _keyService = keyService,
        _frameCapturer = frameCapturer ?? _defaultMediaKitCapturer {
    _keyService.sessionRevision.addListener(_handleSessionChanged);
    unawaited(_syncUnlockState());
  }

  static const int _nonceLength = 12;
  static const int _macLength = 16;
  static final List<int> _thumbHkdfInfo = utf8.encode('TVENC1-THUMB-KEY');
  static const MethodChannel _nativeThumbChannel = MethodChannel(
    'com.televault.televault/video_thumbnail',
  );

  /// Invokes the Android native `MediaMetadataRetriever` channel to extract a
  /// scaled JPEG frame from either `file://...` or `http://127.0.0.1:...`.
  static Future<Uint8List?> tryExtractNativeVideoThumbnail(
    String mediaUri, {
    int maxSide = 384,
  }) async {
    try {
      final bytes = await _nativeThumbChannel
          .invokeMethod<Uint8List>('extractThumbnail', <String, Object>{
            'uri': mediaUri,
            'maxSide': maxSide,
          })
          .timeout(const Duration(seconds: 8));
      if (bytes != null && bytes.isNotEmpty) return bytes;
      return null;
    } catch (_) {
      return null;
    }
  }

  final String _thumbRootDir;
  final TvencKeyService _keyService;
  final VideoFrameCapturer _frameCapturer;

  final Map<String, Uint8List> _ramPlain = <String, Uint8List>{};
  final Map<String, Uint8List> _ramEncrypted = <String, Uint8List>{};
  final Map<String, Future<Uint8List?>> _inFlight =
      <String, Future<Uint8List?>>{};
  Future<void> _serialQueue = Future<void>.value();

  bool _isVaultUnlocked = false;
  bool _disposed = false;

  /// Whether the vault is currently unlocked for encrypted thumbnail display.
  bool get isVaultUnlocked => _isVaultUnlocked;

  static String _keyOf(int chatId, int messageId) => '${chatId}_$messageId';

  void _handleSessionChanged() {
    if (_disposed) return;
    unawaited(_syncUnlockState());
  }

  Future<void> _syncUnlockState() async {
    final unlocked = await _keyService.isUnlocked();
    if (_disposed) return;
    final changed = unlocked != _isVaultUnlocked;
    _isVaultUnlocked = unlocked;
    if (!unlocked) {
      final hadEncrypted = _ramEncrypted.isNotEmpty;
      _clearEncryptedRam();
      if (changed || hadEncrypted) {
        notifyListeners();
      }
      return;
    }
    if (changed) {
      notifyListeners();
    }
  }

  void _zeroBytes(Uint8List bytes) {
    try {
      bytes.fillRange(0, bytes.length, 0);
    } on UnsupportedError {
      // Unmodifiable typed-data view from platform crypto cannot be mutated.
    }
  }

  void _clearEncryptedRam() {
    for (final bytes in _ramEncrypted.values) {
      _zeroBytes(bytes);
    }
    _ramEncrypted.clear();
  }

  /// Synchronously returns cached thumbnail bytes if available and allowed.
  ///
  /// Always returns `null` for encrypted files while the vault is locked.
  Uint8List? getCachedBytes(
    OfflineFileRecord file, {
    required bool isVaultUnlocked,
  }) {
    final key = _keyOf(file.chatId, file.messageId);
    if (file.isEncrypted) {
      if (!isVaultUnlocked) return null;
      return _ramEncrypted[key];
    }
    return _ramPlain[key];
  }

  /// Requests (or loads/generates) a thumbnail for [file].
  ///
  /// Requests are deduplicated per `(chatId, messageId)` and serialized so at
  /// most one frame capture runs at a time.
  Future<Uint8List?> requestThumbnail(OfflineFileRecord file) {
    final key = _keyOf(file.chatId, file.messageId);
    final existing = _inFlight[key];
    if (existing != null) return existing;

    final completer = Completer<Uint8List?>();
    _inFlight[key] = completer.future;

    _serialQueue = _serialQueue.then((_) async {
      try {
        final result = await _loadOrGenerate(file);
        if (!completer.isCompleted) completer.complete(result);
      } catch (_) {
        if (!completer.isCompleted) completer.complete(null);
      } finally {
        _inFlight.remove(key);
      }
    });

    return completer.future;
  }

  Future<Uint8List?> _loadOrGenerate(OfflineFileRecord file) async {
    if (_disposed) return null;
    if (file.kind != ViewerKind.video && file.kind != ViewerKind.comic) {
      return null;
    }
    final offlineFile = File(file.offlinePath);
    if (!offlineFile.existsSync()) return null;

    final key = _keyOf(file.chatId, file.messageId);

    if (file.isEncrypted) {
      return _loadOrGenerateEncryptedVideo(file, offlineFile, key);
    }

    final cachedRam = _ramPlain[key];
    if (cachedRam != null) return cachedRam;

    if (file.kind == ViewerKind.comic) {
      return _loadOrGenerateCbz(offlineFile, key);
    }
    return _loadOrGeneratePlainVideo(offlineFile, key);
  }

  Future<Uint8List?> _loadOrGenerateEncryptedVideo(
    OfflineFileRecord file,
    File offlineFile,
    String key,
  ) async {
    final unlocked = await _keyService.isUnlocked();
    _isVaultUnlocked = unlocked;
    if (!unlocked || _disposed) {
      _clearEncryptedRam();
      return null;
    }

    final cachedRam = _ramEncrypted[key];
    if (cachedRam != null) return cachedRam;

    TvencHeader header;
    final raf = await offlineFile.open();
    try {
      header = await TvencCipher.readHeader(raf);
    } finally {
      await raf.close();
    }

    final derived = await _keyService.tryResolveFileKeyForHeader(header);
    if (derived == null) {
      if (kDebugMode) {
        debugPrint(
          '[OfflineThumb] enc key unresolved chat=${file.chatId} msg=${file.messageId}',
        );
      }
      return null;
    }

    final thumbFile = File(p.join(_thumbRootDir, '$key.tvthumb'));
    Uint8List? thumbKey;
    try {
      thumbKey = await _deriveThumbKey(derived.aesKeyBytes);

      if (thumbFile.existsSync()) {
        final encryptedBytes = await thumbFile.readAsBytes();
        final plain = await _decryptThumb(encryptedBytes, thumbKey);
        if (plain != null && await _keyService.isUnlocked() && !_disposed) {
          _ramEncrypted[key] = plain;
          notifyListeners();
          return plain;
        }
        // Corrupt or stale cache file — fall through to regenerate.
      }

      final session = await EncryptedVideoProxyServer.startSession(
        encryptedFile: offlineFile,
        fileAesKey: derived.aesKeyBytes,
      );
      Uint8List? captured;
      try {
        captured = await _frameCapturer(session.streamUri.toString());
      } finally {
        try {
          await session.dispose();
        } catch (_) {}
      }
      if (captured == null || captured.isEmpty || _disposed) {
        if (kDebugMode) {
          debugPrint(
            '[OfflineThumb] enc capture empty chat=${file.chatId} msg=${file.messageId}',
          );
        }
        return null;
      }

      final sealed = await _encryptThumb(captured, thumbKey);
      await _writeAtomic(thumbFile, sealed);

      if (await _keyService.isUnlocked() && !_disposed) {
        _ramEncrypted[key] = Uint8List.fromList(captured);
        notifyListeners();
        return _ramEncrypted[key];
      }
      return null;
    } finally {
      _zeroBytes(derived.aesKeyBytes);
      if (thumbKey != null) _zeroBytes(thumbKey);
    }
  }

  Future<Uint8List?> _loadOrGeneratePlainVideo(
    File offlineFile,
    String key,
  ) async {
    final thumbFile = File(p.join(_thumbRootDir, '$key.jpg'));
    if (thumbFile.existsSync()) {
      final bytes = await thumbFile.readAsBytes();
      if (bytes.isNotEmpty && !_disposed) {
        _ramPlain[key] = bytes;
        notifyListeners();
        return bytes;
      }
    }

    final captured = await _frameCapturer('file://${offlineFile.path}');
    if (captured == null || captured.isEmpty || _disposed) return null;
    await _writeAtomic(thumbFile, captured);
    _ramPlain[key] = captured;
    notifyListeners();
    return captured;
  }

  Future<Uint8List?> _loadOrGenerateCbz(File offlineFile, String key) async {
    final thumbFile = File(p.join(_thumbRootDir, '$key.cbz.thumb'));
    if (thumbFile.existsSync()) {
      final bytes = await thumbFile.readAsBytes();
      if (bytes.isNotEmpty && !_disposed) {
        _ramPlain[key] = bytes;
        notifyListeners();
        return bytes;
      }
    }

    final book = await CbzBook.openFile(offlineFile.path, maxCachedPages: 1);
    try {
      if (book.pageCount <= 0) return null;
      final firstPage = await book.getPageBytes(0);
      if (firstPage.isEmpty || _disposed) return null;
      await _writeAtomic(thumbFile, firstPage);
      _ramPlain[key] = firstPage;
      notifyListeners();
      return firstPage;
    } finally {
      await book.close();
    }
  }

  /// Persists a thumbnail captured live during playback (e.g. from
  /// `VideoPlayerScreen`) so thumbnails always populate even if background
  /// frame capture timed out.
  ///
  /// When [isEncrypted] is `true`, the bytes are sealed with AES-256-GCM to
  /// `<chatId>_<messageId>.tvthumb` using the video's HKDF-derived thumb key;
  /// no plaintext thumbnail ever touches disk.
  Future<void> saveCapturedThumbnail({
    required int chatId,
    required int messageId,
    required String offlinePath,
    required bool isEncrypted,
    required Uint8List jpegBytes,
  }) async {
    if (_disposed || jpegBytes.isEmpty) return;
    final key = _keyOf(chatId, messageId);
    if (!isEncrypted) {
      final thumbFile = File(p.join(_thumbRootDir, '$key.jpg'));
      await _writeAtomic(thumbFile, jpegBytes);
      if (_disposed) return;
      _ramPlain[key] = Uint8List.fromList(jpegBytes);
      notifyListeners();
      return;
    }

    final unlocked = await _keyService.isUnlocked();
    _isVaultUnlocked = unlocked;
    if (!unlocked || _disposed) return;

    final offlineFile = File(offlinePath);
    if (!offlineFile.existsSync()) return;

    TvencHeader header;
    final raf = await offlineFile.open();
    try {
      header = await TvencCipher.readHeader(raf);
    } finally {
      await raf.close();
    }

    final derived = await _keyService.tryResolveFileKeyForHeader(header);
    if (derived == null) return;

    Uint8List? thumbKey;
    try {
      thumbKey = await _deriveThumbKey(derived.aesKeyBytes);
      final sealed = await _encryptThumb(jpegBytes, thumbKey);
      final thumbFile = File(p.join(_thumbRootDir, '$key.tvthumb'));
      await _writeAtomic(thumbFile, sealed);

      if (await _keyService.isUnlocked() && !_disposed) {
        _ramEncrypted[key] = Uint8List.fromList(jpegBytes);
        notifyListeners();
      } else if (kDebugMode) {
        debugPrint(
          '[OfflineThumb] save skipped locked chat=$chatId msg=$messageId',
        );
      }
    } finally {
      _zeroBytes(derived.aesKeyBytes);
      if (thumbKey != null) _zeroBytes(thumbKey);
    }
  }

  /// Removes RAM and disk thumbnails for a single offline file.
  Future<void> removeThumbnail(int chatId, int messageId) async {
    final key = _keyOf(chatId, messageId);
    final enc = _ramEncrypted.remove(key);
    if (enc != null) _zeroBytes(enc);
    _ramPlain.remove(key);

    for (final ext in const ['.tvthumb', '.jpg', '.cbz.thumb']) {
      final f = File(p.join(_thumbRootDir, '$key$ext'));
      if (f.existsSync()) {
        try {
          await f.delete();
        } catch (_) {}
      }
    }
    if (!_disposed) notifyListeners();
  }

  /// Removes all RAM and disk thumbnails.
  Future<void> clearAllThumbnails() async {
    _clearEncryptedRam();
    _ramPlain.clear();
    final dir = Directory(_thumbRootDir);
    if (dir.existsSync()) {
      try {
        await dir.delete(recursive: true);
      } catch (_) {}
    }
    if (!_disposed) notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _keyService.sessionRevision.removeListener(_handleSessionChanged);
    _clearEncryptedRam();
    _ramPlain.clear();
    super.dispose();
  }

  Future<Uint8List> _deriveThumbKey(Uint8List fileAesKey) async {
    final hkdf = Hkdf(hmac: Hmac.sha256(), outputLength: 32);
    final out = await hkdf.deriveKey(
      secretKey: SecretKey(fileAesKey),
      // Explicit HKDF-SHA256 default salt preserves existing .tvthumb keys
      // and avoids passing an empty HMAC key to Android's SecretKeySpec.
      nonce: Uint8List(32),
      info: _thumbHkdfInfo,
    );
    return Uint8List.fromList(await out.extractBytes());
  }

  Future<Uint8List> _encryptThumb(Uint8List plain, Uint8List thumbKey) async {
    final rng = Random.secure();
    final nonce = Uint8List.fromList(
      List<int>.generate(_nonceLength, (_) => rng.nextInt(256)),
    );
    final box = await AesGcm.with256bits().encrypt(
      plain,
      secretKey: SecretKey(thumbKey),
      nonce: nonce,
    );
    final builder = BytesBuilder(copy: false)
      ..add(nonce)
      ..add(box.cipherText)
      ..add(box.mac.bytes);
    return builder.toBytes();
  }

  Future<Uint8List?> _decryptThumb(Uint8List blob, Uint8List thumbKey) async {
    if (blob.length <= _nonceLength + _macLength) return null;
    final nonce = blob.sublist(0, _nonceLength);
    final macStart = blob.length - _macLength;
    final cipherText = blob.sublist(_nonceLength, macStart);
    final macBytes = blob.sublist(macStart);
    try {
      final clear = await AesGcm.with256bits().decrypt(
        SecretBox(cipherText, nonce: nonce, mac: Mac(macBytes)),
        secretKey: SecretKey(thumbKey),
      );
      return Uint8List.fromList(clear);
    } on SecretBoxAuthenticationError {
      return null;
    }
  }

  Future<void> _writeAtomic(File dest, Uint8List bytes) async {
    await dest.parent.create(recursive: true);
    final part = File('${dest.path}.part');
    try {
      await part.writeAsBytes(bytes, flush: true);
      if (dest.existsSync()) {
        await dest.delete();
      }
      await part.rename(dest.path);
    } catch (_) {
      if (part.existsSync()) {
        try {
          await part.delete();
        } catch (_) {}
      }
      rethrow;
    }
  }

  static Future<void> _waitForControllerTextureId(
    VideoController controller, {
    Duration timeout = const Duration(seconds: 4),
  }) async {
    if (controller.id.value != null) return;
    final completer = Completer<void>();
    void listener() {
      if (controller.id.value != null && !completer.isCompleted) {
        completer.complete();
      }
    }

    controller.id.addListener(listener);
    try {
      await completer.future.timeout(timeout);
    } catch (_) {
    } finally {
      controller.id.removeListener(listener);
    }
  }

  static Future<Uint8List?> _defaultMediaKitCapturer(String mediaUri) async {
    if (!kIsWeb && Platform.isAndroid) {
      final nativeBytes = await tryExtractNativeVideoThumbnail(mediaUri);
      if (nativeBytes != null && nativeBytes.isNotEmpty) {
        return nativeBytes;
      }
    }

    MediaKit.ensureInitialized();
    final player = Player();
    // Attach a VideoController with software decoding so media_kit initializes
    // a real video output that supports screenshot readback on desktop/iOS.
    final controller = VideoController(
      player,
      configuration: const VideoControllerConfiguration(
        enableHardwareAcceleration: false,
      ),
    );
    try {
      await controller.platform.future.timeout(const Duration(seconds: 4));
      await player.setVolume(0);
      await player.open(Media(mediaUri), play: true);
      await _waitForControllerTextureId(controller);
      try {
        await controller.waitUntilFirstFrameRendered
            .timeout(const Duration(seconds: 5));
      } catch (_) {}
      // Allow AndroidVideoController.widListener() (`vo=gpu` + `seek(0)`) to settle.
      await Future<void>.delayed(const Duration(milliseconds: 450));
      try {
        await player.stream.position
            .firstWhere((pos) => pos > Duration.zero)
            .timeout(const Duration(seconds: 3));
      } catch (_) {}

      Uint8List? shot;
      for (var attempt = 0; attempt < 3; attempt++) {
        if (attempt > 0) {
          await Future<void>.delayed(const Duration(milliseconds: 400));
        }
        shot = await player
            .screenshot(format: 'image/jpeg')
            .timeout(const Duration(seconds: 4));
        if ((shot == null || shot.isEmpty) && attempt == 2) {
          shot = await player.screenshot().timeout(const Duration(seconds: 4));
        }
        if (shot != null && shot.isNotEmpty) break;
      }
      await player.pause();
      if (kDebugMode && (shot == null || shot.isEmpty)) {
        debugPrint('[OfflineThumb] headless capture returned empty bytes');
      }
      return shot;
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[OfflineThumb] headless capture failed: ${e.runtimeType}');
      }
      return null;
    } finally {
      await player.dispose();
    }
  }
}
