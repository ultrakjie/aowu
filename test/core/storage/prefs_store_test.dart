import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/logging/log_entry.dart';
import 'package:dglab/core/storage/prefs_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_prefs_key_value_store.dart';

void main() {
  late FakePrefsKeyValueStore backend;
  late AppLogger logger;
  late PrefsStore store;

  setUp(() {
    backend = FakePrefsKeyValueStore();
    logger = AppLogger(capacity: 100);
    store = PrefsStore(backend: backend, logger: logger);
  });

  String loggedText() =>
      logger.recent.map((entry) => '${entry.tag}|${entry.message}').join('\n');

  List<LogEntry> warns() =>
      logger.recent.where((entry) => entry.level == LogLevel.warn).toList();

  group('标量读写', () {
    test('存的什么类型就按什么类型读回来', () async {
      await store.setString('k.s', 'hello');
      await store.setInt('k.i', 42);
      await store.setBool('k.b', true);
      await store.setDouble('k.d', 1.5);
      await store.setStringList('k.l', const <String>['a', 'b']);

      expect(await store.getString('k.s'), 'hello');
      expect(await store.getInt('k.i'), 42);
      expect(await store.getBool('k.b'), isTrue);
      expect(await store.getDouble('k.d'), 1.5);
      expect(await store.getStringList('k.l'), <String>['a', 'b']);
    });

    test('未配置 → null（这是「未配置」，不是错误）', () async {
      expect(await store.getString('nope'), isNull);
      expect(await store.getInt('nope'), isNull);
      expect(await store.getBool('nope'), isNull);
      expect(warns(), isEmpty, reason: '「没存过」是正常状态，不该产生告警噪音');
    });

    test('⚠️ 类型不符 → 按未配置处理，并留下一条 warn', () async {
      backend.seed('k.i', 'not-a-number');

      expect(await store.getInt('k.i'), isNull);
      expect(loggedText(), contains('偏好项类型不符'));
      expect(loggedText(), contains('String'), reason: '日志要记下实际类型，便于定位是哪一版写坏的');
    });

    test('带默认值的读取', () async {
      expect(await store.stringOr('nope', 'fallback'), 'fallback');
      expect(await store.intOr('nope', 7), 7);
      expect(await store.boolOr('nope', true), isTrue);

      await store.setInt('k.i', 3);
      expect(await store.intOr('k.i', 7), 3);
    });
  });

  group('读写失败', () {
    test('读抛异常 → 回落 null 并记 warn（不让启动路径崩）', () async {
      backend.failReads = true;

      expect(await store.getString('any'), isNull);
      expect(loggedText(), contains('偏好项读取失败'));
    });

    test('写失败 → Err(StorageFailure)，且 key 带在异常里', () async {
      backend.failWrites = true;

      final result = await store.setString('k', 'v');

      expect(result.isErr, isTrue);
      final failure = result.failureOrNull!;
      expect(failure, isA<StorageFailure>());
      expect((failure as StorageFailure).key, 'k');
      expect(failure.message, contains('k'));
      expect(backend.values.containsKey('k'), isFalse, reason: '失败就不该留下痕迹');
    });

    test('删除失败 → Err，而不是静默成功', () async {
      backend.seed('k', 'v');
      backend.failDeletes = true;

      final result = await store.remove('k');

      expect(result.isErr, isTrue);
      expect((result.failureOrNull! as StorageFailure).key, 'k');
    });
  });

  group('键列举', () {
    test('keys / keysWithPrefix', () async {
      backend.seed('llm.providers', '[]');
      backend.seed('llm.models', '[]');
      backend.seed('chat.sessions', '[]');

      expect(await store.keys(), hasLength(3));
      expect(await store.keysWithPrefix('llm.'), <String>{'llm.providers', 'llm.models'});
      expect(await store.keysWithPrefix('nothing.'), isEmpty);
    });

    test('列举失败 → 空集（调用点都是「扫一遍看看有什么」）', () async {
      backend.failKeys = true;

      expect(await store.keys(), isEmpty);
      expect(loggedText(), contains('偏好键列举失败'));
    });
  });

  group('JSON 数组', () {
    test('往返', () async {
      await store.writeJsonList('k', <Map<String, dynamic>>[
        <String, dynamic>{'id': 'a', 'n': 1},
        <String, dynamic>{'id': 'b', 'n': 2},
      ]);

      final rows = await store.readJsonList('k');
      expect(rows, hasLength(2));
      expect(rows.first['id'], 'a');
      expect(rows.first['n'], 1);
    });

    test('未配置 / 空串 → 空列表', () async {
      expect(await store.readJsonList('nope'), isEmpty);
      backend.seed('k', '   ');
      expect(await store.readJsonList('k'), isEmpty);
    });

    test('⚠️ 坏 JSON、非数组 → 空列表（不是抛异常）', () async {
      backend.seed('k1', '{不是数组');
      expect(await store.readJsonList('k1'), isEmpty);
      expect(loggedText(), contains('按空列表处理'));

      backend.seed('k2', '{"id":"a"}'); // 是对象不是数组
      expect(await store.readJsonList('k2'), isEmpty);
    });

    test('⚠️ 单条脏数据只丢那一条，其余照常读出', () async {
      backend.seed('k', '[{"id":"a"}, "我不是对象", 42, {"id":"b"}]');

      final rows = await store.readJsonList('k');

      expect(rows, hasLength(2), reason: '一条脏记录不该让整份配置消失');
      expect(rows.map((row) => row['id']), <String>['a', 'b']);
      expect(loggedText(), contains('丢弃了 2 条脏数据'));
    });
  });

  group('JSON 对象', () {
    test('往返', () async {
      await store.writeJsonMap('k', <String, dynamic>{'a': 1});
      expect(await store.readJsonMap('k'), <String, dynamic>{'a': 1});
    });

    test('未配置 / 坏 JSON / 不是对象 → null', () async {
      expect(await store.readJsonMap('nope'), isNull);

      backend.seed('k1', 'not json');
      expect(await store.readJsonMap('k1'), isNull);
      expect(loggedText(), contains('不是 JSON 对象'));

      backend.seed('k2', '[1,2]');
      expect(await store.readJsonMap('k2'), isNull);
    });
  });
}
