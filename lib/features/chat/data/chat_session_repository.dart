import 'dart:async';

import '../../../core/error/app_failure.dart';
import '../../../core/error/result.dart';
import '../../../core/logging/app_logger.dart';
import '../../../core/logging/log_entry.dart';
import '../../../core/storage/json_file_store.dart';
import '../../../core/storage/prefs_store.dart';
import '../../../core/utils/id_generator.dart';
import 'chat_session.dart';

/// 会话仓储：**正文在 JsonFileStore、索引在 prefs**。
///
/// 两级结构（理由见 `json_file_store.dart` 头部）带来的三条不变式：
/// 1. `save` 必须**同时**写正文与索引 —— 只写正文会让列表页看不见这次更新，
///    只写索引则「点进去是旧内容」。
/// 2. `remove` 同理要两边都删，且正文删除失败时**索引也照删**
///    （孤儿正文只是占磁盘，孤儿索引会让用户看到一个打不开的幽灵会话）。
/// 3. 索引是**缓存不是权威**：正文文件才是事实。`index()` 发现索引缺失某正文
///    时以正文补建索引；发现索引多出某正文已不存在的条目时丢弃该条目。
///
/// ## 与 `CrudLocalRepository` 的关系
///
/// 会话没有走那个基类：它一条记录一个**文件**而不是 prefs 里的 JSON 数组
/// （消息正文太大），且实体 id 由外部生成（控制器用 [IdGenerator]）。
/// 但 `onChanged` 同步回调、`watch()` 的语义与基类完全一致 ——
/// 给 Riverpod 喂状态必须用同步回调，不能用流（事件投递过微任务，
/// 「写完立刻读」会拿到旧值；详见该基类头部说明）。
class ChatSessionRepository {
  ChatSessionRepository({
    required this.fileStore,
    required this.prefs,
    this._logger,
    this._collection = 'sessions',
  });

  static const String _indexKey = 'chat.sessionIndex';
  static const String _tag = LogTags.chat;

  final JsonFileStore fileStore;
  final PrefsStore prefs;
  final AppLogger? _logger;
  final String _collection;

  /// 缓存的索引（按 updatedAt 降序）。null 表示尚未加载过。
  List<ChatSessionMeta>? _indexCache;

  /// 同步变更回调（**最多一个订阅者**，语义与 `CrudLocalRepository.onChanged`
  /// 一致）：任何成功落盘的变更都会先更新缓存再回调，回调携带全量索引。
  void Function(List<ChatSessionMeta> items)? onChanged;

  StreamController<List<ChatSessionMeta>>? _broadcast;

  /// 索引流（不可变快照）。给非 Riverpod 的场景留的口子；UI 状态喂给
  /// 请优先用 [onChanged]。
  Stream<List<ChatSessionMeta>> watch() {
    _broadcast ??= StreamController<List<ChatSessionMeta>>.broadcast(
      onListen: () {
        final cache = _indexCache;
        if (cache != null) _broadcast!.add(cache);
      },
    );
    return _broadcast!.stream;
  }

  void _emit() {
    final snapshot = List<ChatSessionMeta>.unmodifiable(_indexCache ?? const <ChatSessionMeta>[]);
    onChanged?.call(snapshot);
    _broadcast?.add(snapshot);
  }

  /// 全量索引（按 updatedAt 降序）。
  ///
  /// 首次调用读 prefs 并做一次**索引 ↔ 正文文件**的对账（见类注释第 3 条）；
  /// 之后的调用走内存缓存。
  Future<List<ChatSessionMeta>> index() async {
    final cached = _indexCache;
    if (cached != null) return cached;

    final stored = <ChatSessionMeta>[
      for (final raw in await prefs.readJsonList(_indexKey))
        ?ChatSessionMeta.fromJson(raw),
    ];
    final byId = <String, ChatSessionMeta>{
      for (final meta in stored) meta.id: meta,
    };

    // 对账：正文文件是权威。
    final fileIds = await fileStore.ids(_collection);
    for (final id in fileIds) {
      if (byId.containsKey(id)) continue;
      final body = await _loadBody(id);
      if (body != null) byId[id] = body.meta;
    }
    byId.removeWhere((id, _) => !fileIds.contains(id));

    final list = byId.values.toList()..sort(_newestFirst);
    _indexCache = list;
    return list;
  }

  /// 读正文。不存在或损坏返回 null。
  Future<ChatSession?> load(String id) => _loadBody(id);

  /// 保存会话（正文 + 索引），并派生标题。
  ///
  /// [session.updatedAt] 若早于现有记录，索引仍以传入值为准 ——
  /// 由调用方（控制器）负责 bump 时间；仓储不做隐式时间修改，
  /// 否则「导入旧会话」会被误标成刚刚更新。
  Future<Result<void>> save(ChatSession session) async {
    var effective = session;
    // 标题派生：只在标题为空时做一次，避免每次保存都改标题
    //（用户手动改过的标题不能被首条用户消息覆盖回来）。
    if (effective.title.trim().isEmpty) {
      final derived = ChatSession.deriveTitle(effective.messages);
      if (derived.isNotEmpty) {
        effective = effective.copyWith(title: derived);
      }
    }

    final bodyWritten = await _writeBody(effective);
    if (!bodyWritten) {
      return Result<void>.err(StorageFailure('会话保存失败', key: effective.id));
    }
    await _upsertIndex(effective.meta);
    _emit();
    return const Result<void>.ok(null);
  }

  /// 新建一个空会话（不落盘 —— 首条消息发出时才 save，
  /// 避免用户点「新建」又切走后攒一堆空会话文件）。
  ChatSession create({required String roleId}) {
    final now = DateTime.now();
    return ChatSession(
      id: IdGenerator.prefixed('session'),
      title: '',
      roleId: roleId,
      createdAt: now,
      updatedAt: now,
    );
  }

  Future<Result<void>> remove(String id) async {
    // 先删索引：即使正文删除失败，列表也不再显示（孤儿正文只是占磁盘）。
    _indexCache = [
      for (final meta in _indexCache ?? const <ChatSessionMeta>[])
        if (meta.id != id) meta,
    ];
    final indexResult = await prefs.writeJsonList(
      _indexKey,
      <Map<String, dynamic>>[for (final meta in _indexCache!) meta.toJson()],
    );
    _emit();

    try {
      await fileStore.delete(_collection, id);
    } on Object catch (error) {
      _logger?.warn(_tag, '会话正文删除失败：$id', detail: error);
    }
    return indexResult;
  }

  // ---------------------------------------------------------------- 内部

  Future<ChatSession?> _loadBody(String id) async {
    final raw = await fileStore.get(_collection, id);
    return raw == null ? null : ChatSession.fromJson(raw);
  }

  Future<bool> _writeBody(ChatSession session) async {
    final result = await fileStore.put(_collection, session.id, session.toJson());
    if (result.isOk) return true;
    result.fold(
      (failure) => _logger?.warn(_tag, '会话正文保存失败：${session.id}', detail: failure),
      (_) {},
    );
    return false;
  }

  Future<void> _upsertIndex(ChatSessionMeta meta) async {
    final current = [
      for (final existing in _indexCache ?? const <ChatSessionMeta>[])
        if (existing.id != meta.id) existing,
    ];
    current.add(meta);
    current.sort(_newestFirst);
    _indexCache = current;

    final result = await prefs.writeJsonList(
      _indexKey,
      <Map<String, dynamic>>[for (final item in current) item.toJson()],
    );
    result.fold(
      (failure) => _logger?.warn(_tag, '会话索引保存失败：${failure.message}'),
      (_) {},
    );
  }

  static int _newestFirst(ChatSessionMeta a, ChatSessionMeta b) =>
      b.updatedAt.compareTo(a.updatedAt);
}
