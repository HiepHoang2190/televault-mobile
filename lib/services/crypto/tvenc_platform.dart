import 'dart:io';

import 'package:flutter/services.dart';

/// Device-bound credentials are never written through the ordinary settings store.
class TvencPlatform {
  static const _channel = MethodChannel('com.televault.televault/tvenc');

  static Future<Uint8List?> derive(
    String password,
    Uint8List salt,
    int iterations,
  ) async {
    if (!Platform.isAndroid && !Platform.isIOS) return null;
    try {
      final result = await _channel.invokeMethod<Uint8List>('derive', {
        'password': password,
        'salt': salt,
        'iterations': iterations,
      });
      if (result?.length == 32) return result;
    } on Exception {
      // Older devices may lack a native SHA-256 PBKDF2 implementation.
    }
    return null;
  }

  static Future<bool> available() async {
    try {
      return await _channel.invokeMethod<bool>('available') ?? false;
    } on Exception {
      return false;
    }
  }

  static Future<bool> store(
    String id,
    Uint8List key,
    String reason,
    String cancel,
  ) async {
    return await _channel.invokeMethod<bool>('store', {
          'id': id,
          'key': key,
          'reason': reason,
          'cancel': cancel,
        }) ??
        false;
  }

  static Future<Uint8List?> read(String id, String reason, String cancel) =>
      _channel.invokeMethod<Uint8List>('read', {
        'id': id,
        'reason': reason,
        'cancel': cancel,
      });

  static Future<void> remove(String id) =>
      _channel.invokeMethod<void>('remove', {'id': id});
}
