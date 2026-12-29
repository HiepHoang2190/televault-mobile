import 'dart:io';

import 'package:flutter/services.dart';

/// Đồng bộ title bar / nền cửa sổ macOS với theme Flutter.
class MacosWindowTheme {
  MacosWindowTheme._();

  static const _channel =
      OptionalMethodChannel('com.televault.televault/window');

  static Future<void> sync(Brightness brightness) async {
    if (!Platform.isMacOS) return;
    try {
      await _channel.invokeMethod<void>('setAppearance', {
        'dark': brightness == Brightness.dark,
      });
    } on MissingPluginException {
      // Bỏ qua trong môi trường test hoặc embedder không đăng ký channel.
    } on PlatformException {
      // Bỏ qua nếu channel chưa sẵn sàng (tests, non-macOS embedder).
    }
  }
}
