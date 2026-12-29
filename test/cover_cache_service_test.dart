import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/cover_cache_service.dart';

import 'helpers/scripted_td.dart';

void main() {
  late Directory tempDir;

  setUp(() {
    tempDir = Directory.systemTemp.createTempSync('cover_cache_test_');
  });

  tearDown(() {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  test('returns existingLocalPath immediately without calling TDLib', () async {
    final existing = File(p.join(tempDir.path, 'local.jpg'))..writeAsBytesSync([1, 2, 3]);
    final td = ScriptedTd();
    final svc = CoverCacheService(td: td, cacheRootPath: p.join(tempDir.path, 'covers'));

    final result = await svc.getCoverPath(
      chatId: -100,
      messageId: 10,
      existingLocalPath: existing.path,
    );
    expect(result, existing.path);
    expect(td.sent, isEmpty);
    svc.dispose();
  });

  test('prefers document.thumbnail fast path and deduplicates concurrent requests', () async {
    final thumbSrc = File(p.join(tempDir.path, 'thumb.jpg'))..writeAsBytesSync([9, 8, 7]);
    final td = ScriptedTd();
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 42,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'cover.png',
            'thumbnail': {
              'file': {'id': 999},
            },
            'document': {'id': 111, 'size': 500000},
          },
        },
      },
    ];
    td.responses['downloadFile'] = [
      {
        '@type': 'file',
        'id': 999,
        'local': {'is_downloading_completed': true, 'path': thumbSrc.path},
      },
    ];

    final svc = CoverCacheService(td: td, cacheRootPath: p.join(tempDir.path, 'covers'));
    final results = await Future.wait([
      svc.getCoverPath(chatId: -100, messageId: 42),
      svc.getCoverPath(chatId: -100, messageId: 42),
    ]);

    expect(results[0], isNotNull);
    expect(results[0], results[1]);
    expect(File(results[0]!).existsSync(), isTrue);
    expect(td.sent.where((r) => r['@type'] == 'getMessage').length, 1);
    final dlReq = td.sent.singleWhere((r) => r['@type'] == 'downloadFile');
    expect(dlReq['file_id'], 999);
    expect(dlReq['synchronous'], isTrue);

    svc.dispose();
  });

  test('records negative cooldown on failure and skips immediate retry', () async {
    final td = ScriptedTd();
    td.throwOn['getMessage'] = Exception('timeout');
    final svc = CoverCacheService(
      td: td,
      cacheRootPath: p.join(tempDir.path, 'covers'),
      failureCooldown: const Duration(minutes: 1),
    );

    expect(await svc.getCoverPath(chatId: -100, messageId: 55), isNull);
    expect(await svc.getCoverPath(chatId: -100, messageId: 55), isNull);
    expect(td.sent.where((r) => r['@type'] == 'getMessage').length, 1);

    svc.dispose();
  });
}
