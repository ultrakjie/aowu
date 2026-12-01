import 'dart:convert';

import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/storage/crud_local_repository.dart';
import 'package:dglab/core/storage/prefs_store.dart';
import 'package:dglab/core/utils/json_coerce.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:meta/meta.dart';

import '../../support/fake_prefs_key_value_store.dart';

// ---------------------------------------------------------------- 测试实体

@immutable
class Note {
  const Note({required this.id, required this.title, this.pinned = false});

  final String id;
  final String title;
  final bool pinned;

  @override
  bool operator ==(Object other) =>
      other is Note && other.id == id && other.title == title && other.pinned == pinned;

  @override
  int get hashCode => Object.hash(id, title, pinned);

  @override
  String toString() => 'Note($id / $title / pinned=$pinned)';
}

/// 一个「薄子类」的样板：四个适配器 + 改名规则，其余全从基类继承。
final class NoteRepository extends CrudLocalRepository<Note> {
  NoteRepository({required super.prefs, super.logger});

  @override
  String get idPrefix => 'note';

  @override
  String get storageKey => 'test.notes';

  @override
  String idOf(Note item) => item.id;

  @override
  Map<String, dynamic> toJson(Note item) => <String, dynamic>{
        'id': item.id,
        'title': item.title,
        'pinned': item.pinned,
      };

  /// 缺 id → null（基类会丢弃）；其余字段坏掉就取默认值。
  @override
  Note? fromJson(Map<String, dynamic> json) {
    final id = JsonCoerce.asString(json['id']);
    if (id == null || id.isEmpty) return null;
    return Note(
      id: id,
      title: JsonCoerce.asStringOr(json['title'], '未命名'),
      pinned: JsonCoerce.asBoolOr(json['pinned'], false),
    );
  }

  @override
  Note duplicateWith(Note source, {required String newId, String? newName}) =>
      Note(id: newId, title: newName ?? source.title, pinned: source.pinned);
}

/// 「子类忘了校验 id」的病态实现，用于验证基类的最后一道兜底。
final class BadRepository extends CrudLocalRepository<Note> {
  BadRepository({required super.prefs, super.logger});

  @override
  String get idPrefix => 'bad';

  @override
  String get storageKey => 'test.bad';

  @override
  String idOf(Note item) => '';

  @override
  Map<String, dynamic> toJson(Note item) => <String, dynamic>{'id': item.id};

  @override
  Note? fromJson(Map<String, dynamic> json) => const Note(id: '', title: '');

  @override
  Note duplicateWith(Note source, {required String newId, String? newName}) => source;
}

// ---------------------------------------------------------------- 测试

void main() {
  const noteA = Note(id: 'a', title: '甲');
  const noteB = Note(id: 'b', title: '乙', pinned: true);
  const noteA2 = Note(id: 'a', title: '甲改');

  late FakePrefsKeyValueStore backend;
  late AppLogger logger;
  late NoteRepository repo;

  setUp(() {
    backend = FakePrefsKeyValueStore();
    logger = AppLogger(capacity: 200);
    repo = NoteRepository(prefs: PrefsStore(backend: backend, logger: logger), logger: logger);
  });

  tearDown(() async {
    await repo.dispose();
  });

  String loggedText() =>
      logger.recent.map((entry) => '${entry.tag}|${entry.message}').join('\n');

  group('基本 CRUD', () {
    test('空仓储 → 空列表，byId 为 null', () async {
      expect(await repo.all(), isEmpty);
      expect(await repo.byId('a'), isNull);
      expect(await repo.contains('a'), isFalse);
    });

    test('upsert 追加 → 读回；byId / contains 命中', () async {
      expect((await repo.upsert(noteA)).isOk, isTrue);

      expect(await repo.all(), <Note>[noteA]);
      expect(await repo.byId('a'), noteA);
      expect(await repo.contains('a'), isTrue);
      expect(await repo.contains('zzz'), isFalse);
    });

    test('⚠️ 同 id 再 upsert 是**替换**而不是追加', () async {
      await repo.upsert(noteA);
      await repo.upsert(noteA2);

      final items = await repo.all();
      expect(items, hasLength(1), reason: '按 id 去重，否则设置页会出现两条同名服务商');
      expect(items.single.title, '甲改');
      expect(items.single, noteA2);
    });

    test('upsert 后写入的是**整个列表**（读回时不依赖内存）', () async {
      await repo.upsert(noteA);
      await repo.upsert(noteB);

      // 换一个仓储实例读同一份 backend，模拟「下次启动」。
      final reopened = NoteRepository(prefs: PrefsStore(backend: backend));
      addTearDown(reopened.dispose);

      expect(await reopened.all(), <Note>[noteA, noteB]);
    });

    test('remove 只删命中的那条', () async {
      await repo.upsertAll(<Note>[noteA, noteB]);

      expect((await repo.remove('a')).isOk, isTrue);
      expect(await repo.all(), <Note>[noteB]);
    });

    test('⚠️ remove 不存在的 id 算成功（幂等，重复点删除按钮不该报错）', () async {
      await repo.upsert(noteA);
      final before = backend.writeCount;

      final result = await repo.remove('nope');

      expect(result.isOk, isTrue);
      expect(backend.writeCount, before, reason: '什么都没删掉就不该产生一次写盘');
      expect(await repo.all(), <Note>[noteA]);
    });

    test('upsertAll 一次写盘', () async {
      final result = await repo.upsertAll(<Note>[noteA, noteB]);

      expect(result.isOk, isTrue);
      expect(backend.writeCount, 1, reason: '批量导入预置目录不该逐条写');
      expect(await repo.all(), <Note>[noteA, noteB]);
    });

    test('replaceAll 整份替换', () async {
      await repo.upsertAll(<Note>[noteA, noteB]);
      await repo.replaceAll(<Note>[noteB]);

      expect(await repo.all(), <Note>[noteB]);
    });
  });

  group('id 兜底', () {
    test('⚠️ id 为空 → 拒绝写入，而不是存进去一颗地雷', () async {
      final bad = BadRepository(prefs: PrefsStore(backend: backend));
      addTearDown(bad.dispose);

      final result = await bad.upsert(const Note(id: '', title: '无名'));

      expect(result.isErr, isTrue);
      expect(result.failureOrNull, isA<StorageFailure>());
      expect(await bad.all(), isEmpty);
    });

    test('⚠️ 子类判掉的行（缺 id）→ 丢弃并记 warn', () async {
      backend.seed('test.notes', jsonEncode(<Object>[
        <String, dynamic>{'id': 'a', 'title': '甲'},
        <String, dynamic>{'title': '没有 id'},
      ]));

      expect(await repo.all(), <Note>[noteA]);
      expect(loggedText(), contains('不合法'));
    });

    test('⚠️ 子类忘了校验 id 时，基类还有一道兜底', () async {
      final bad = BadRepository(
        prefs: PrefsStore(backend: backend, logger: logger),
        logger: logger,
      );
      addTearDown(bad.dispose);
      backend.seed('test.bad', jsonEncode(<Object>[
        <String, dynamic>{'id': 'a'},
      ]));

      expect(await bad.all(), isEmpty);
      expect(loggedText(), contains('缺少 id'));
    });
  });

  group('脏数据容错', () {
    test('单条坏数据只丢那一条，其余照常读出', () async {
      backend.seed('test.notes', jsonEncode(<Object>[
        <String, dynamic>{'id': 'a', 'title': '甲'},
        'not an object',
        <String, dynamic>{'id': 'b', 'title': '乙', 'pinned': true},
      ]));

      expect(await repo.all(), <Note>[noteA, noteB]);
    });

    test('整份不是 JSON 数组 → 空列表，不抛', () async {
      backend.seed('test.notes', '{"id":"a"}');
      expect(await repo.all(), isEmpty);
    });

    test('坏 JSON → 空列表，不抛', () async {
      backend.seed('test.notes', '{坏了');
      expect(await repo.all(), isEmpty);
    });

    test('字段类型不符 → 取默认值而不是丢掉整条', () async {
      // `title` 不是字符串、`pinned` 不是可识别的布尔写法 → 都用默认值。
      backend.seed('test.notes', jsonEncode(<Object>[
        <String, dynamic>{'id': 'a', 'title': 123, 'pinned': 'maybe'},
      ]));

      expect(await repo.all(), <Note>[const Note(id: 'a', title: '未命名')]);
    });
  });

  group('写失败', () {
    test('⚠️ 写失败 → Err，且**缓存不被污染**（不显示「看似已保存」的假象）', () async {
      await repo.upsert(noteA);
      backend.failWrites = true;

      final result = await repo.upsert(noteB);
      expect(result.isErr, isTrue);

      expect(await repo.all(), <Note>[noteA], reason: '失败后界面必须还是旧数据');
      // 换实例读盘，确认「盘上」也确实没有 noteB。
      final reopened = NoteRepository(prefs: PrefsStore(backend: backend));
      addTearDown(reopened.dispose);
      expect(await reopened.all(), <Note>[noteA]);
    });

    test('写失败不广播（订阅方不该收到一次假更新）', () async {
      final seen = <List<Note>>[];
      final sub = repo.watch().listen(seen.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();
      expect(seen, hasLength(1)); // 初始值

      backend.failWrites = true;
      await repo.upsert(noteA);
      await pumpEventQueue();

      expect(seen, hasLength(1), reason: '写失败还广播，界面会把没保存的数据当成已保存');
    });
  });

  group('缓存与刷新', () {
    test('第二次 all() 不重复读盘', () async {
      await repo.upsert(noteA);
      final reads = backend.readCount;

      await repo.all();
      await repo.all();

      expect(backend.readCount, reads, reason: '设置页一帧会问好几次，每次读盘+解码是浪费');
    });

    test('refresh: true 绕过缓存（外部改动可见）', () async {
      await repo.upsert(noteA);
      backend.seed('test.notes', jsonEncode(<Object>[
        <String, dynamic>{'id': 'b', 'title': '乙'},
      ]));

      expect(await repo.all(refresh: true), <Note>[const Note(id: 'b', title: '乙')]);
    });

    test('返回的是不可变快照（原地改会让 == 过滤判成没变）', () async {
      await repo.upsert(noteA);
      final items = await repo.all();

      expect(() => items.add(noteB), throwsUnsupportedError);
    });
  });

  group('duplicate', () {
    test('生成新 id、按子类规则改名，原条目保留', () async {
      await repo.upsert(noteA);

      final result = await repo.duplicate('a', newName: '甲 副本');

      expect(result.isOk, isTrue);
      final copy = result.valueOrNull!;
      expect(copy.id, isNot('a'));
      expect(copy.id, startsWith('note_'), reason: 'id 前缀让落盘数据与日志能自证类型');
      expect(copy.title, '甲 副本');
      expect(copy.pinned, noteA.pinned);
      expect(await repo.all(), hasLength(2));
      expect(await repo.byId('a'), noteA, reason: '复制不能动原件');
    });

    test('不给新名字 → 沿用原名（改名规则由子类决定）', () async {
      await repo.upsert(noteB);
      final copy = (await repo.duplicate('b')).valueOrNull!;

      expect(copy.title, noteB.title);
      expect(copy.pinned, isTrue, reason: '非 id 字段应原样照抄');
    });

    test('两次复制得到不同 id', () async {
      await repo.upsert(noteA);
      final first = (await repo.duplicate('a')).valueOrNull!;
      final second = (await repo.duplicate('a')).valueOrNull!;

      expect(first.id, isNot(second.id));
    });

    test('复制不存在的 id → Err（不是抛异常）', () async {
      final result = await repo.duplicate('nope');

      expect(result.isErr, isTrue);
      expect(result.failureOrNull, isA<StorageFailure>());
    });

    test('复制结果已落盘', () async {
      await repo.upsert(noteA);
      final copy = (await repo.duplicate('a')).valueOrNull!;

      final reopened = NoteRepository(prefs: PrefsStore(backend: backend));
      addTearDown(reopened.dispose);
      expect(await reopened.byId(copy.id), copy);
    });
  });

  group('watch', () {
    test('先推当前值，再推每次变更', () async {
      await repo.upsert(noteA);

      final seen = <List<Note>>[];
      final sub = repo.watch().listen(seen.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();

      expect(seen, hasLength(1), reason: '先推当前值，订阅方不必自己再读一次');
      expect(seen.first, <Note>[noteA]);

      await repo.upsert(noteB);
      await pumpEventQueue();

      expect(seen, hasLength(2));
      expect(seen.last, <Note>[noteA, noteB]);
    });

    test('remove 也广播', () async {
      await repo.upsertAll(<Note>[noteA, noteB]);

      final seen = <List<Note>>[];
      final sub = repo.watch().listen(seen.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();

      await repo.remove('a');
      await pumpEventQueue();

      expect(seen.last, <Note>[noteB]);
    });

    test('广播的是不可变快照', () async {
      final seen = <List<Note>>[];
      final sub = repo.watch().listen(seen.add);
      addTearDown(sub.cancel);
      await repo.upsert(noteA);
      await pumpEventQueue();

      expect(() => seen.last.add(noteB), throwsUnsupportedError);
    });

    test('dispose 后不再广播，且不抛', () async {
      final seen = <List<Note>>[];
      final sub = repo.watch().listen(seen.add);
      addTearDown(sub.cancel);
      await pumpEventQueue();

      await repo.dispose();
      await repo.upsert(noteA);
      await pumpEventQueue();

      expect(seen, hasLength(1), reason: 'dispose 后写入只该落盘，不该再碰已关闭的 controller');
    });
  });
}
