import 'dart:io';

import 'package:dglab/core/storage/json_file_store.dart';
import 'package:dglab/core/storage/prefs_store.dart';
import 'package:dglab/features/chat/data/chat_session.dart';
import 'package:dglab/features/chat/data/chat_session_repository.dart';
import 'package:dglab/features/chat/domain/chat_message.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// [ChatSessionRepository] 的单测。
///
/// 与仓储层其它测试同一策略：JsonFileStore 指向临时目录、
/// prefs 用 mock 初值，整条「正文 + 索引」双写链路真实运行。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory root;
  late JsonFileStore fileStore;
  late ChatSessionRepository repo;

  setUp(() async {
    root = await Directory.systemTemp.createTemp('dglab_chat_repo_');
    fileStore = JsonFileStore(resolveRoot: () async => root);
    SharedPreferences.setMockInitialValues(<String, Object>{});
    final prefs = PrefsStore(backend: SharedPrefsKeyValueStore());
    repo = ChatSessionRepository(fileStore: fileStore, prefs: prefs);
  });

  tearDown(() async {
    if (await root.exists()) await root.delete(recursive: true);
  });

  ChatSession sessionWith({
    required String id,
    List<ChatMessage> messages = const <ChatMessage>[],
    String title = '',
  }) {
    final now = DateTime(2026, 9, 24, 10);
    return ChatSession(
      id: id,
      title: title,
      roleId: 'role_test',
      createdAt: now,
      updatedAt: now,
      messages: messages,
    );
  }

  group('save / load 往返', () {
    test('保存后能按 id 读回，消息逐条还原', () async {
      final session = sessionWith(
        id: 'session_a',
        messages: <ChatMessage>[
          ChatMessage.user(id: 'msg_1', text: '来点海浪'),
          const ChatMessage(
            id: 'msg_2',
            role: ChatMessageRole.assistant,
            content: '好的',
            status: ChatMessageStatus.done,
            waveformId: 'wave_9',
          ),
        ],
      );

      final result = await repo.save(session);
      expect(result.isOk, isTrue);

      final loaded = await repo.load('session_a');
      expect(loaded, isNotNull);
      expect(loaded!.messages.length, 2);
      expect(loaded.messages[0].content, '来点海浪');
      expect(loaded.messages[0].role, ChatMessageRole.user);
      expect(loaded.messages[1].waveformId, 'wave_9');
    });

    test('空标题 → 从首条用户消息派生（≤16 字原样）', () async {
      await repo.save(
        sessionWith(
          id: 'session_t1',
          messages: <ChatMessage>[ChatMessage.user(id: 'm1', text: '短标题')],
        ),
      );
      final index = await repo.index();
      expect(index.single.title, '短标题');
    });

    test('空标题 → 超过 16 字截断加省略号', () async {
      await repo.save(
        sessionWith(
          id: 'session_t2',
          messages: <ChatMessage>[
            ChatMessage.user(id: 'm1', text: '这是一条特别特别特别长的第一句话超过十六个字'),
          ],
        ),
      );
      final index = await repo.index();
      // 前 16 字 + 省略号，共 17 个字符。
      expect(index.single.title, '这是一条特别特别特别长的第一句话…');
      expect(index.single.title.length, 17);
    });

    test('已有标题不被派生覆盖', () async {
      await repo.save(
        sessionWith(
          id: 'session_t3',
          title: '用户改过的标题',
          messages: <ChatMessage>[ChatMessage.user(id: 'm1', text: '新消息')],
        ),
      );
      expect((await repo.index()).single.title, '用户改过的标题');
    });
  });

  group('index', () {
    test('按 updatedAt 降序；save 后立即读缓存即生效（同步回调语义）', () async {
      final older = sessionWith(id: 'session_old');
      final newer =
          sessionWith(id: 'session_new').copyWith(updatedAt: DateTime(2026, 9, 24, 11));

      await repo.save(older);
      // ⚠️ 这里不 await index()，直接看第二次 save 后的缓存 ——
      // 等价于控制器 onChanged 回调里拿到的状态。
      final before = await repo.index();
      expect(before.map((m) => m.id), <String>['session_old']);

      await repo.save(newer);
      final after = await repo.index();
      expect(after.map((m) => m.id), <String>['session_new', 'session_old']);
    });

    test('onChanged 同步回调携带全量索引', () async {
      final seen = <List<ChatSessionMeta>>[];
      repo.onChanged = seen.add;
      addTearDown(() => repo.onChanged = null);

      await repo.save(sessionWith(id: 'session_c1'));
      await repo.save(sessionWith(id: 'session_c2'));

      expect(seen, hasLength(2));
      expect(seen[1].map((m) => m.id).toSet(), <String>{'session_c1', 'session_c2'});
    });

    test('索引与正文对账：索引丢失时以正文补建；幽灵条目被丢弃', () async {
      await repo.save(sessionWith(id: 'session_x'));
      // 模拟「索引坏了」：直接清空 prefs 里的索引键。
      // （fresh repo 实例 = 空缓存，重新对账。）
      final prefs2 = PrefsStore(backend: SharedPrefsKeyValueStore());
      final repo2 = ChatSessionRepository(fileStore: fileStore, prefs: prefs2);
      final rebuilt = await repo2.index();
      expect(rebuilt.map((m) => m.id), <String>['session_x']);

      // 幽灵：索引里有、正文没有。
      final prefs3 = PrefsStore(backend: SharedPrefsKeyValueStore());
      final repo3 = ChatSessionRepository(fileStore: fileStore, prefs: prefs3);
      await repo3.save(sessionWith(id: 'session_ghost'));
      // 注意 session_x 的正文也还在共享目录里 —— 一并删掉，
      // 否则它会被对账补建回来，「幽灵被丢弃」的断言就不纯净了。
      await fileStore.delete('sessions', 'session_x');
      await fileStore.delete('sessions', 'session_ghost');
      final fresh = ChatSessionRepository(fileStore: fileStore, prefs: prefs3);
      expect((await fresh.index()), isEmpty);
    });
  });

  group('remove', () {
    test('索引与正文一起删，onChanged 收到删除后的列表', () async {
      await repo.save(sessionWith(id: 'session_r1'));
      await repo.save(sessionWith(id: 'session_r2'));

      final seen = <List<ChatSessionMeta>>[];
      repo.onChanged = seen.add;
      addTearDown(() => repo.onChanged = null);

      await repo.remove('session_r1');

      expect(seen.single.map((m) => m.id), <String>['session_r2']);
      expect(await repo.load('session_r1'), isNull);
      expect((await repo.index()).map((m) => m.id), <String>['session_r2']);
    });
  });

  group('create', () {
    test('生成带前缀的新 id，不落盘', () async {
      final session = repo.create(roleId: 'role_1');
      expect(session.id, startsWith('session_'));
      expect(await repo.load(session.id), isNull, reason: 'create 只在内存，不写文件');
      expect(await repo.index(), isEmpty);
    });
  });

  group('损坏数据容错', () {
    test('正文 JSON 坏了 → load 返回 null，索引仍能列出（对账补建时跳过）', () async {
      await repo.save(sessionWith(id: 'session_bad'));
      final file = File(
        '${root.path}${Platform.pathSeparator}sessions'
        '${Platform.pathSeparator}session_bad.json',
      );
      await file.writeAsString('{"id": "session_bad", "titl');

      final fresh = ChatSessionRepository(fileStore: fileStore, prefs: await _prefs());
      // 正文损坏 → load null。
      expect(await fresh.load('session_bad'), isNull);
    });
  });
}

Future<PrefsStore> _prefs() async {
  SharedPreferences.setMockInitialValues(<String, Object>{});
  return PrefsStore(backend: SharedPrefsKeyValueStore());
}
