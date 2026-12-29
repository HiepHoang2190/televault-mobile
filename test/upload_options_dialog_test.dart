import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:provider/provider.dart';
import 'package:televault/providers/app_settings_provider.dart';
import 'package:televault/settings/app_settings.dart';
import 'package:televault/widgets/crypto/encrypted_upload_dialog.dart';

void main() {
  Widget buildApp({
    required List<String> fileNames,
    required int videoCount,
    required void Function(UploadOptionsResult?) onResult,
  }) {
    final settings = AppSettingsProvider()..locale = AppLocale.vi;
    return ChangeNotifierProvider<AppSettingsProvider>.value(
      value: settings,
      child: MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () async {
                  final res = await showUploadOptionsDialog(
                    context,
                    fileNames: fileNames,
                    videoCount: videoCount,
                    totalBytes: 1024 * 1024 * 4,
                    destFolder: '/Vault/',
                  );
                  onResult(res);
                },
                child: const Text('Open'),
              ),
            ),
          ),
        ),
      ),
    );
  }

  testWidgets('non-video upload shows random name switch only and returns result',
      (tester) async {
    UploadOptionsResult? result;
    await tester.pumpWidget(
      buildApp(
        fileNames: const ['secret.pdf'],
        videoCount: 0,
        onResult: (r) => result = r,
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('upload-encrypt-switch')), findsNothing);
    expect(find.byKey(const ValueKey('upload-random-name-switch')), findsOneWidget);

    final randomSwitch = find.byKey(const ValueKey('upload-random-name-switch'));
    await tester.ensureVisible(randomSwitch);
    await tester.pumpAndSettle();
    await tester.tap(randomSwitch);
    await tester.pumpAndSettle();
    expect(find.textContaining('Ví dụ:'), findsOneWidget);
    expect(find.textContaining('.pdf'), findsWidgets);

    await tester.tap(find.byKey(const ValueKey('upload-options-confirm-btn')));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.encryptVideos, isFalse);
    expect(result!.randomizeNames, isTrue);
  });

  testWidgets('video upload shows both encrypt and random name switches',
      (tester) async {
    UploadOptionsResult? result;
    await tester.pumpWidget(
      buildApp(
        fileNames: const ['clip.mp4'],
        videoCount: 1,
        onResult: (r) => result = r,
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    expect(find.byKey(const ValueKey('upload-encrypt-switch')), findsOneWidget);
    expect(find.byKey(const ValueKey('upload-random-name-switch')), findsOneWidget);

    final randomSwitch = find.byKey(const ValueKey('upload-random-name-switch'));
    await tester.ensureVisible(randomSwitch);
    await tester.pumpAndSettle();
    await tester.tap(randomSwitch);
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('upload-options-confirm-btn')));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.encryptVideos, isTrue);
    expect(result!.randomizeNames, isTrue);
  });

  testWidgets('cancel returns null', (tester) async {
    UploadOptionsResult? result = const UploadOptionsResult(
      encryptVideos: true,
      randomizeNames: true,
    );
    await tester.pumpWidget(
      buildApp(
        fileNames: const ['doc.cbz'],
        videoCount: 0,
        onResult: (r) => result = r,
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Huỷ'));
    await tester.pumpAndSettle();

    expect(result, isNull);
  });
}
