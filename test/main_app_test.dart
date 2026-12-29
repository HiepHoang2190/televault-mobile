import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/main.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/providers/app_update_provider.dart';
import 'package:televault/providers/session_provider.dart';
import 'package:televault/services/app_secure_storage.dart';
import 'package:televault/services/telegram/telegram_api_credentials_store.dart';

void main() {
  testWidgets(
    'TeleVaultApp disables the MaterialApp debug banner and handles post-frame theme sync cleanly',
    (tester) async {
      final tempDir = Directory.systemTemp.createTempSync('main_app_test_');
      addTearDown(() {
        if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
      });

      final settings = AppSettingsProvider();
      final updater = AppUpdateProvider(autoCheckOnAttach: false);
      final session = SessionProvider(
        credentialsStore: TelegramApiCredentialsStore(
          storage: AppSecureStorage(supportDirectory: () async => tempDir),
        ),
      );
      addTearDown(settings.dispose);
      addTearDown(updater.dispose);
      addTearDown(session.dispose);

      await tester.pumpWidget(
        MultiProvider(
          providers: [
            ChangeNotifierProvider.value(value: settings),
            ChangeNotifierProvider.value(value: updater),
            ChangeNotifierProvider<SessionProvider>.value(value: session),
          ],
          child: const TeleVaultApp(),
        ),
      );
      // Exercise post-frame MacosWindowTheme.sync callback cleanly without MissingPluginException.
      await tester.pump();
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pump();

      final app = tester.widget<MaterialApp>(find.byType(MaterialApp));
      expect(app.debugShowCheckedModeBanner, isFalse);
      expect(find.byType(CheckedModeBanner), findsNothing);
      expect(tester.takeException(), isNull);
    },
  );
}
