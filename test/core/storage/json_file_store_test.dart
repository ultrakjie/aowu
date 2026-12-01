import 'dart:convert';
import 'dart:io';

import 'package:dglab/core/storage/json_file_store.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory root;
  late JsonFileStore store;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('dglab_json_store_');
    store = JsonFileStore(resolveRoot: () async => root);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  File fileOf(String collection, String name) =>
      File('${root.path}${Platform.pathSeparator}$collection${Platform.pathSeparator}$name');

  group('读写往返', () {
    test('put → get', () async {
      final result = await store.put('sessions', 's1', <String, dynamic>{
        'id': 's1',
        'title': '第一次对话',
        'messages': <Object>[
          <String, dynamic>{'role': 'user', 'content': '你好'},
        ],
      });

      expect(result.isOk, isTrue);

      final read = await store.get('sessions', 's1');
      expect(read, isNotNull);
      expect(read!['title'], '第一次对话');
      expect((read['messages']! as List<dynamic>).length, 1);
    });

    test('中文按 UTF-8 落盘（不是转义序列堆）', () async {
      await store.put('sessions', 's1', <String, dynamic>{'title': '中文标题'});

      final text = await fileOf('sessions', 's1.json').readAsString();
      expect(text, contains('中文标题'));
    });

    test('同一 id 覆盖写', () async {
      await store.put('sessions', 's1', <String, dynamic>{'title': '旧'});
      await store.put('sessions', 's1', <String, dynamic>{'title': '新'});

      expect((await store.get('sessions', 's1'))!['title'], '新');
      expect(await store.ids('sessions'), hasLength(1));
    });

    test('不存在 → null（不是抛异常）', () async {
      expect(await store.get('sessions', 'nope'), isNull);
      expect(await store.exists('sessions', 'nope'), isFalse);
    });

    test('exists 命中', () async {
      await store.put('sessions', 's1', <String, dynamic>{'id': 's1'});
      expect(await store.exists('sessions', 's1'), isTrue);
    });
  });

  group('损坏数据', () {
    test('⚠️ 坏 JSON → null，且**原文件保留**（用户可能还想手工抢救）', () async {
      final file = fileOf('sessions', 'broken.json');
      await file.parent.create(recursive: true);
      await file.writeAsString('{"title": "被截断的会话');

      expect(await store.get('sessions', 'broken'), isNull);
      expect(await file.exists(), isTrue);
    });

    test('空文件 → null', () async {
      final file = fileOf('sessions', 'empty.json');
      await file.parent.create(recursive: true);
      await file.writeAsString('   ');

      expect(await store.get('sessions', 'empty'), isNull);
    });

    test('合法 JSON 但不是对象 → null', () async {
      final file = fileOf('sessions', 'arr.json');
      await file.parent.create(recursive: true);
      await file.writeAsString('[1,2,3]');

      expect(await store.get('sessions', 'arr'), isNull);
    });
  });

  group('列举', () {
    test('只列 .json 且已排序（跳过 .tmp 残留）', () async {
      await store.put('sessions', 'b', <String, dynamic>{'id': 'b'});
      await store.put('sessions', 'a', <String, dynamic>{'id': 'a'});
      await store.put('sessions', 'c', <String, dynamic>{'id': 'c'});
      // 模拟一次「写到一半被杀」留下的临时文件。
      await fileOf('sessions', 'z.json.tmp').writeAsString('{}');

      expect(await store.ids('sessions'), <String>['a', 'b', 'c']);
    });

    test('集合不存在 → 空列表', () async {
      expect(await store.ids('nothing'), isEmpty);
    });

    test('集合之间互不串', () async {
      await store.put('sessions', 'x', <String, dynamic>{'id': 'x'});
      await store.put('waveforms', 'x', <String, dynamic>{'id': 'x'});

      expect(await store.ids('sessions'), <String>['x']);
      expect(await store.ids('waveforms'), <String>['x']);
    });
  });

  group('删除', () {
    test('delete 命中', () async {
      await store.put('sessions', 's1', <String, dynamic>{'id': 's1'});

      expect((await store.delete('sessions', 's1')).isOk, isTrue);
      expect(await store.get('sessions', 's1'), isNull);
      expect(await store.exists('sessions', 's1'), isFalse);
    });

    test('delete 不存在的算成功（幂等）', () async {
      expect((await store.delete('sessions', 'nope')).isOk, isTrue);
    });

    test('clear 清空整个集合，且目录仍可用', () async {
      await store.put('sessions', 'a', <String, dynamic>{'id': 'a'});
      await store.put('sessions', 'b', <String, dynamic>{'id': 'b'});

      expect((await store.clear('sessions')).isOk, isTrue);
      expect(await store.ids('sessions'), isEmpty);

      // 清空后还能继续写（目录要被重建）。
      expect((await store.put('sessions', 'c', <String, dynamic>{'id': 'c'})).isOk, isTrue);
      expect(await store.ids('sessions'), <String>['c']);
    });
  });

  group('原子写', () {
    test('成功后不残留 .tmp', () async {
      await store.put('sessions', 's1', <String, dynamic>{'id': 's1'});

      expect(await fileOf('sessions', 's1.json.tmp').exists(), isFalse);
      expect(await fileOf('sessions', 's1.json').exists(), isTrue);
    });

    test('重复覆盖写也不残留 .tmp（Windows 上 rename 不覆盖已存在文件）', () async {
      await store.put('sessions', 's1', <String, dynamic>{'v': 1});
      await store.put('sessions', 's1', <String, dynamic>{'v': 2});

      expect(await fileOf('sessions', 's1.json.tmp').exists(), isFalse);
      expect((await store.get('sessions', 's1'))!['v'], 2);
    });
  });

  group('路径收敛', () {
    test('⚠️ id 里的路径分隔符与 `..` 被净化，写不出目录外', () async {
      final result = await store.put('sessions', '../../evil', <String, dynamic>{'id': 'evil'});

      expect(result.isOk, isTrue);
      // 净化后落在集合目录内（`/` → `_`，`..` → `_`）。
      expect(await fileOf('sessions', '.._.._evil.json').exists(), isTrue);
      // 而 root 的上一级不该出现任何东西。
      final escaped = File('${root.parent.path}${Platform.pathSeparator}evil.json');
      expect(await escaped.exists(), isFalse);
    });

    test('id 恰好是 `.` / `..` → 退化为占位名而不是隐藏文件或目录穿越', () async {
      expect((await store.put('sessions', '.', <String, dynamic>{'id': '.'})).isOk, isTrue);
      expect((await store.put('sessions', '..', <String, dynamic>{'id': '..'})).isOk, isTrue);

      expect(await store.get('sessions', '.'), isNotNull);
      expect(await store.get('sessions', '..'), isNotNull);
      expect(await store.ids('sessions'), <String>['_']);
    });

    test('集合名同样被净化', () async {
      expect((await store.put('a/b', 'x', <String, dynamic>{'id': 'x'})).isOk, isTrue);
      expect(await fileOf('a_b', 'x.json').exists(), isTrue);
    });
  });

  group('写失败', () {
    test('⚠️ 目标路径被目录占用 → Err（不是静默丢失）', () async {
      await Directory('${root.path}${Platform.pathSeparator}sessions${Platform.pathSeparator}x.json')
          .create(recursive: true);

      final result = await store.put('sessions', 'x', <String, dynamic>{'id': 'x'});

      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('sessions/x'));
    });
  });

  group('根目录', () {
    test('首次访问自动创建', () async {
      final nested = Directory('${root.path}${Platform.pathSeparator}a${Platform.pathSeparator}b');
      final nestedStore = JsonFileStore(resolveRoot: () async => nested);

      await nestedStore.put('sessions', 's1', <String, dynamic>{'id': 's1'});

      expect(await nested.exists(), isTrue);
    });

    test('root 解析只发生一次（path_provider 是跨进程调用）', () async {
      var calls = 0;
      final counting = JsonFileStore(resolveRoot: () async {
        calls++;
        return root;
      });

      await counting.put('sessions', 'a', <String, dynamic>{'id': 'a'});
      await counting.put('sessions', 'b', <String, dynamic>{'id': 'b'});
      await counting.get('sessions', 'a');

      expect(calls, 1);
    });
  });

  test('落盘内容是合法 JSON（可被 jsonDecode 直接读）', () async {
    await store.put('sessions', 's1', <String, dynamic>{'id': 's1', 'n': 3});

    final text = await fileOf('sessions', 's1.json').readAsString();
    expect(jsonDecode(text), <String, dynamic>{'id': 's1', 'n': 3});
  });
}
