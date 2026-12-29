import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:televault/services/cover_cache_service.dart';
import 'package:televault/utils/cover_picker.dart';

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

  test('prefetchCovers skips cached, downloads uncached, emits progress and onCoverCached', () async {
    final existing = File(p.join(tempDir.path, 'existing.jpg'))..writeAsBytesSync([1, 2, 3]);
    final thumbSrc = File(p.join(tempDir.path, 'thumb2.jpg'))..writeAsBytesSync([4, 5, 6]);
    final td = ScriptedTd();
    td.responses['getMessage'] = [
      {
        '@type': 'message',
        'id': 20,
        'chat_id': -100,
        'content': {
          '@type': 'messageDocument',
          'document': {
            'file_name': 'cover.jpg',
            'thumbnail': {
              'file': {'id': 200},
            },
            'document': {'id': 201, 'size': 1000},
          },
        },
      },
    ];
    td.responses['downloadFile'] = [
      {
        '@type': 'file',
        'id': 200,
        'local': {'is_downloading_completed': true, 'path': thumbSrc.path},
      },
    ];

    final svc = CoverCacheService(td: td, cacheRootPath: p.join(tempDir.path, 'covers'));
    final events = <CoverPrefetchProgress>[];
    final cachedEvents = <int>[];
    final sub1 = svc.prefetchProgress.stream.listen(events.add);
    final sub2 = svc.onCoverCached.stream.listen((e) => cachedEvents.add(e.messageId));

    final summary = await svc.prefetchCovers(
      chatId: -100,
      targets: [
        CoverPrefetchTarget(
          folderPath: '/A/',
          folderName: 'A',
          messageId: 10,
          localPath: existing.path,
        ),
        const CoverPrefetchTarget(
          folderPath: '/B/',
          folderName: 'B',
          messageId: 20,
        ),
      ],
      concurrency: 2,
    );

    expect(summary.running, isFalse);
    expect(summary.cancelled, isFalse);
    expect(summary.total, 2);
    expect(summary.processed, 2);
    expect(summary.cached, 1);
    expect(summary.downloaded, 1);
    expect(summary.failed, 0);
    await Future<void>.delayed(Duration.zero);
    expect(cachedEvents, [20]);
    expect(events.any((e) => e.running), isTrue);
    expect(events.last.running, isFalse);

    await sub1.cancel();
    await sub2.cancel();
    svc.dispose();
  });

  test('prefetchCovers handles empty targets and supports cancelPrefetch', () async {
    final td = ScriptedTd();
    final svc = CoverCacheService(td: td, cacheRootPath: p.join(tempDir.path, 'covers'));
    final empty = await svc.prefetchCovers(chatId: -100, targets: const []);
    expect(empty.total, 0);
    expect(empty.running, isFalse);

    svc.cancelPrefetch();
    final cancelled = await svc.prefetchCovers(
      chatId: -100,
      targets: const [
        CoverPrefetchTarget(folderPath: '/A/', folderName: 'A', messageId: 1),
      ],
    );
    // Calling cancel before starting is reset by prefetchCovers; cancel during run stops workers.
    expect(cancelled.total, 1);
    svc.dispose();
  });
}
