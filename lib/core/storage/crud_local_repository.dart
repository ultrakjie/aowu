import 'dart:async';

import '../error/app_failure.dart';
import '../error/result.dart';
import '../logging/app_logger.dart';
import '../logging/log_entry.dart';
import '../utils/id_generator.dart';
import 'prefs_store.dart';

/// 本地 CRUD 仓储基类（4 处复用：服务商 / 模型 / 角色 / 自定义波形库）。
///
/// ## 复用点在哪，不在哪
///
/// - **在基类**：JSON 往返落 prefs、id 查找与去重、`duplicate` 的 id 生成与写回、
///   脏数据逐条容错、写成功后才更新缓存、变更广播。
/// - **在子类**：三个「实体适配器」（[idOf] / [fromJson] / [toJson]）与
///   [duplicateWith]（「怎么改名字」四处各不同：角色是「xxx 副本」，
///   波形是「xxx (2)」）。
///
/// 硬把「改名字」塞进基类就会长出 `if (item is ChatRole) …` 这种类型判断 ——
/// 那是把子类的知识搬进基类，复用度反而下降。
///
/// ## 为什么缓存 + 广播而不是每次读盘
///
/// prefs 的读取在首次 `getInstance()` 之后全在内存，但**每个条目要过一次
/// `jsonDecode`**。设置页在一帧里会问好几次（列表 + 当前项 + 徽标），
/// 每次重新解析就是浪费。缓存 + 变更时推快照，读路径就是纯内存操作。
abstract class CrudLocalRepository<T> {
  CrudLocalRepository({
    required this._prefs,
    this._logger,
  });

  final PrefsStore _prefs;
  final AppLogger? _logger;

  final StreamController<List<T>> _changes = StreamController<List<T>>.broadcast();
  List<T>? _cache;
  bool _disposed = false;

  static const String _tag = LogTags.storage;

  /// 新建 id 的前缀（如 `prov` / `model` / `role` / `wave`），
  /// 让落盘的数据和日志里一眼能看出实体类型。
  ///
  /// 做成抽象 getter 而不是构造参数：它由实体类型唯一决定，子类写死即可；
  /// 走构造参数会让每个薄子类的构造函数都得转发一次，还会挡住 `super.` 超参。
  String get idPrefix;

  // ------------------------------------------------------------ 子类实现

  /// prefs 里的键名，同时也是导出文件名。
  String get storageKey;

  String idOf(T item);

  Map<String, dynamic> toJson(T item);

  /// 解析单条。**返回 null 表示这条不合法，基类会丢弃它**。
  ///
  /// 之所以用「返回 null」而不是「抛异常」：读本地数据必然遇到被改坏 / 旧版本
  /// 写下的残留行，用异常表达这种**预期内**的脏数据，会让调用点被迫写
  /// `try/catch` 当控制流用。
  ///
  /// 实现约定：内部一律走 `JsonCoerce`（`core/utils/json_coerce.dart`），
  /// 单个字段坏掉就用默认值，只有「连 id 都没有」才返回 null。
  T? fromJson(Map<String, dynamic> json);

  /// 复制为一份**换了 id** 的新实体。
  ///
  /// [newName] 由子类决定怎么用；为 null 表示「沿用原名字」（调用方没给新名字）。
  /// id 与写回由基类负责，子类只管「照抄 + 换标识 + 改名」。
  T duplicateWith(T source, {required String newId, String? newName});

  // ------------------------------------------------------------ 读

  /// 全部条目（保持存储顺序）。[refresh] 为 true 时强制重新读盘。
  ///
  /// 返回**不可变快照**：调用方（Riverpod state）持有同一个 List 原地增删时，
  /// 引用恒等会让 `==` 过滤判成「没变」而不刷新界面。
  Future<List<T>> all({bool refresh = false}) async {
    final cached = _cache;
    if (!refresh && cached != null) return List<T>.unmodifiable(cached);

    final rows = await _prefs.readJsonList(storageKey);
    final items = <T>[];
    for (final row in rows) {
      T? item;
      try {
        item = fromJson(row);
      } on Object catch (error) {
        _logger?.warn(_tag, '$storageKey 有一条数据无法解析，已丢弃', detail: error);
        continue;
      }
      if (item == null) {
        _logger?.warn(_tag, '$storageKey 有一条数据被 fromJson 判为不合法，已丢弃');
        continue;
      }
      if (idOf(item).isEmpty) {
        // id 是主键，缺了它无法 upsert / remove，留着就是一颗地雷。
        _logger?.warn(_tag, '$storageKey 有一条数据缺少 id，已丢弃');
        continue;
      }
      items.add(item);
    }
    _cache = items;
    return List<T>.unmodifiable(items);
  }

  Future<T?> byId(String id) async {
    for (final item in await all()) {
      if (idOf(item) == id) return item;
    }
    return null;
  }

  Future<bool> contains(String id) async => await byId(id) != null;

  // ------------------------------------------------------------ 写

  /// 有则替换、无则追加。按 [idOf] 判等。
  Future<Result<void>> upsert(T item) async {
    final id = idOf(item);
    if (id.isEmpty) {
      return Result.err(StorageFailure('条目标识为空，拒绝写入：$storageKey', key: storageKey));
    }

    final items = List<T>.of(await all());
    final index = items.indexWhere((existing) => idOf(existing) == id);
    if (index >= 0) {
      items[index] = item;
    } else {
      items.add(item);
    }
    return _persist(items);
  }

  /// 批量写入（预置目录首次导入）。同 id 的按 [upsert] 语义覆盖。
  Future<Result<void>> upsertAll(Iterable<T> values) async {
    final items = List<T>.of(await all());
    for (final item in values) {
      final id = idOf(item);
      if (id.isEmpty) {
        _logger?.warn(_tag, '跳过一条无 id 的待写入项：$storageKey');
        continue;
      }
      final index = items.indexWhere((existing) => idOf(existing) == id);
      if (index >= 0) {
        items[index] = item;
      } else {
        items.add(item);
      }
    }
    return _persist(items);
  }

  /// 删除。**幂等**：删一个不存在的 id 算成功（重复点删除按钮不该报错）。
  Future<Result<void>> remove(String id) async {
    final items = List<T>.of(await all());
    final before = items.length;
    items.removeWhere((item) => idOf(item) == id);
    if (items.length == before) return const Result.ok(null);
    return _persist(items);
  }

  /// 复制一份（「复制角色」/「另存为变体」）。
  ///
  /// 生成新 id 与写回在基类，改名在子类 —— 见类文档的设计取舍。
  Future<Result<T>> duplicate(String id, {String? newName}) async {
    final source = await byId(id);
    if (source == null) {
      return Result.err(StorageFailure('未找到要复制的条目：$id', key: storageKey));
    }

    final copy = duplicateWith(source, newId: IdGenerator.prefixed(idPrefix), newName: newName);
    final written = await upsert(copy);
    return written.fold(Result<T>.err, (_) => Result<T>.ok(copy));
  }

  /// 按 id 读取 → 变换 → 写回，返回**变换后**的对象。
  ///
  /// 「改个开关 / 记一次测试结果 / 改个名字」这类操作都会写成
  /// 「读出旧值 → copyWith → 写回」。这个模式抄四遍就一定会有人漏掉
  /// 「先查存在性」那一步，于是对着一份已删条目凭空造出一个新条目。
  /// 所以收敛到基类一处，且**找不到时返回 `Err` 而不是静默新建**。
  Future<Result<T>> updateById(String id, T Function(T current) transform) async {
    final current = await byId(id);
    if (current == null) {
      return Result.err(StorageFailure('条目不存在：$id', key: storageKey));
    }
    final next = transform(current);
    final written = await upsert(next);
    return written.fold(Result<T>.err, (_) => Result<T>.ok(next));
  }

  /// 整份替换。用于「恢复默认 / 清空重建」，日常增删请用 [upsert] / [remove]。
  Future<Result<void>> replaceAll(Iterable<T> values) => _persist(List<T>.of(values));

  /// 变更流：**先推当前值，再推后续变更**。
  ///
  /// ⚠️ **不要用它给 Riverpod 状态喂值**（见 [onChanged]）：流的事件投递要经过
  /// 若干微任务，「改完立刻读 state」拿到的可能还是旧值 —— 在测试里表现为
  /// 「断言已执行、事件随后才到」，在 UI 里表现为多一帧的陈旧。
  /// 它适合非 Riverpod 的消费者（导出服务、日志、将来的桌面端桥接）。
  Stream<List<T>> watch() {
    late final StreamController<List<T>> controller;
    StreamSubscription<List<T>>? changes;
    var stopped = false;

    controller = StreamController<List<T>>(
      onListen: () {
        // ⚠️ ① 先**同步**订阅变更源。
        //
        // 这里刻意不用 `async*` 写：`async*` 生成器要等消费方请求下一事件
        // 才会执行到 `yield* _changes.stream`，而在此之前发生的广播**会丢**。
        // 这个窗口在真实使用中几乎撞不上，但它是一条静默的数据丢失路径，
        // 不值得为了少写几行而留下。
        changes = _changes.stream.listen(
          (items) {
            if (!stopped) controller.add(items);
          },
          onDone: () {
            if (stopped) return;
            stopped = true;
            // close() 在「上游已关」时也要走一遍，否则订阅方永远等不到 done。
            unawaited(controller.close());
          },
        );

        // ② 再补推当前值。
        //
        // 「变更可能早于当前值到达」是刻意接受的：宁可重复一帧（订阅方拿到的
        // 都是全量快照，重复无害），也不要为了严格顺序而重新引入丢事件的窗口。
        unawaited(
          all().then((items) {
            if (!stopped) controller.add(items);
          }),
        );
      },
      onCancel: () async {
        stopped = true;
        await changes?.cancel();
        changes = null;
      },
    );
    return controller.stream;
  }

  /// 变更回调，**在 [upsert] / [remove] 等写操作内部同步触发**。
  ///
  /// 与 [watch] 的分工：这是给「要在同一个事件循环里看到新值」的消费者用的
  /// （典型是 Riverpod 控制器 —— 界面在写操作返回后立刻读 state）。
  /// 只保留**一个**订阅者：本项目的用法是「一个仓储 ↔ 一个控制器」，
  /// 需要多播就用 [watch]。
  ///
  /// 参数是**不可变快照**，理由同 [all] 的返回值。
  void Function(List<T> items)? onChanged;

  Future<void> dispose() async {
    _disposed = true;
    // 必须清掉：否则会一直握着已销毁的订阅方（在 Riverpod 里就是一个死掉的 Notifier）。
    onChanged = null;
    await _changes.close();
  }

  // ------------------------------------------------------------ 内部

  /// 落盘 → **成功才**更新缓存 → 广播。
  ///
  /// ⚠️ 顺序不能反。先更新缓存再落盘的话，写失败时界面会显示一份「看起来已保存」
  /// 的数据，重启后消失 —— 比直接报错难查得多。
  Future<Result<void>> _persist(List<T> items) async {
    final encoded = <Map<String, dynamic>>[];
    for (final item in items) {
      try {
        encoded.add(toJson(item));
      } on Object catch (error) {
        _logger?.warn(_tag, '$storageKey 有一条数据无法序列化，已跳过', detail: error);
      }
    }

    final written = await _prefs.writeJsonList(storageKey, encoded);
    if (written.isErr) return written;

    _cache = List<T>.of(items);
    _emit();
    return const Result.ok(null);
  }

  void _emit() {
    if (_disposed) return;
    final snapshot = List<T>.unmodifiable(_cache ?? <T>[]);
    // ① 同步回调：让「写操作返回后立刻读状态」的消费者拿到新值。
    onChanged?.call(snapshot);
    // ② 广播：给流订阅方（投递是异步的，见 watch() 的说明）。
    if (!_changes.isClosed) _changes.add(snapshot);
  }
}
