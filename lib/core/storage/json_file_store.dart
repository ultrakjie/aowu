import 'dart:io';

import 'package:path_provider/path_provider.dart';

import '../error/app_failure.dart';
import '../error/result.dart';
import '../logging/app_logger.dart';
import '../logging/log_entry.dart';
import '../utils/json_coerce.dart';

/// 根目录解析。生产走 `path_provider`（MethodChannel，`flutter test` 里不可用），
/// 测试注入临时目录。
typedef JsonStoreRootResolver = Future<Directory> Function();

/// 一份 JSON 一个文件的键值存储。
///
/// ## 为什么不能全塞进 prefs
///
/// 会话正文是「几十条消息 × 每条可能上千字」，波形库是一条 1200 帧的数组。
/// 这些放 prefs 有两个恶果：① Android 的 prefs 是**启动时整份读进内存**的 XML，
/// 攒几百 KB 会拖慢冷启动；② 每写一条消息都要把整份 XML 重写一遍。
/// 所以 prefs 只存**索引**（id、标题、时间），正文按 `<collection>/<id>.json` 落盘。
///
/// ## 原子写入
///
/// 直接往目标文件写，一旦进程在写到一半时被杀（移动端太常见了：用户切后台被
/// 系统回收），留下的就是一个**语法残缺的 JSON** —— 而它对应的是用户最在意的
/// 「聊天记录」。所以先写 `<target>.tmp` 再 rename 顶上：目标是「要么旧内容完整，
/// 要么新内容完整」，不存在中间态。
final class JsonFileStore {
  JsonFileStore({JsonStoreRootResolver? resolveRoot, this._logger})
      : _resolveRoot = resolveRoot ?? _defaultRoot;

  final JsonStoreRootResolver _resolveRoot;
  final AppLogger? _logger;

  static const String _tag = LogTags.storage;

  Directory? _root;

  /// 应用文档目录下的 `dglab/` 子目录。
  ///
  /// 不用 `getApplicationSupportDirectory()`：会话记录属于「用户的数据」，
  /// 放在文档目录才符合各平台备份策略（iOS 会随 iTunes/iCloud 备份，
  /// support 目录在部分场景下不会）。
  static Future<Directory> _defaultRoot() async {
    final base = await getApplicationDocumentsDirectory();
    return Directory('${base.path}${Platform.pathSeparator}dglab');
  }

  Future<Directory> _ensureRoot() async {
    final cached = _root;
    if (cached != null) return cached;

    final dir = await _resolveRoot();
    if (!await dir.exists()) await dir.create(recursive: true);
    return _root = dir;
  }

  Future<Directory> _collectionDir(String collection) async {
    final root = await _ensureRoot();
    final dir = Directory('${root.path}${Platform.pathSeparator}${_sanitize(collection)}');
    if (!await dir.exists()) await dir.create(recursive: true);
    return dir;
  }

  Future<File> _fileFor(String collection, String id) async {
    final dir = await _collectionDir(collection);
    return File('${dir.path}${Platform.pathSeparator}${_sanitize(id)}.json');
  }

  /// 只留 `[A-Za-z0-9._-]`，并挡掉 `.` / `..`。
  ///
  /// id 理论上都是我们自己生成的 uuid / `<前缀>_<uuid>`，但会话 id 将来可能来自
  /// 「导入他人分享的记录」—— 那是一个**不可信输入**。一个 `../../` 就能把文件
  /// 写到目录外面去，所以这里必须收敛，不能靠「调用方会传对」。
  static String _sanitize(String raw) {
    final cleaned = raw.replaceAll(RegExp(r'[^A-Za-z0-9._-]'), '_');
    if (cleaned.isEmpty || cleaned == '.' || cleaned == '..') return '_';
    return cleaned;
  }

  // ------------------------------------------------------------------ 写

  Future<Result<void>> put(String collection, String id, Map<String, dynamic> json) async {
    try {
      final file = await _fileFor(collection, id);
      await _atomicWrite(file, JsonCoerce.encode(json));
      return const Result.ok(null);
    } on Object catch (error) {
      _logger?.warn(_tag, 'JSON 落盘失败：$collection/$id', detail: error);
      return Result.err(
        StorageFailure('保存失败：$collection/$id', key: '$collection/$id', cause: error),
      );
    }
  }

  Future<void> _atomicWrite(File target, String content) async {
    final tmp = File('${target.path}.tmp');
    await tmp.writeAsString(content, flush: true);
    try {
      await tmp.rename(target.path);
    } on FileSystemException {
      // Windows 上 rename 不覆盖已存在的目标文件（POSIX 上是原子的覆盖）。
      // 开发机 / 桌面端会走到这里；先删再改名，退化为「两步但顺序可控」。
      if (await target.exists()) await target.delete();
      await tmp.rename(target.path);
    }
  }

  // ------------------------------------------------------------------ 读

  /// 读一份 JSON。**任何异常都当作「没有这份数据」**，返回 null。
  ///
  /// 单个会话文件损坏时，正确行为是「这条记录打不开」，而不是让整个会话列表
  /// 在构建时抛异常白屏。损坏的文件**保留在原地**（不自动删）—— 用户可能还想
  /// 手工抢救里面的文字。
  Future<Map<String, dynamic>?> get(String collection, String id) async {
    try {
      final file = await _fileFor(collection, id);
      if (!await file.exists()) return null;

      final text = await file.readAsString();
      if (text.trim().isEmpty) return null;

      final map = JsonCoerce.asMap(JsonCoerce.decode(text));
      if (map == null) {
        _logger?.warn(_tag, 'JSON 内容无法解析，按缺失处理：$collection/$id');
      }
      return map;
    } on Object catch (error) {
      _logger?.warn(_tag, 'JSON 读取失败：$collection/$id', detail: error);
      return null;
    }
  }

  Future<bool> exists(String collection, String id) async {
    try {
      return await (await _fileFor(collection, id)).exists();
    } on Object {
      return false;
    }
  }

  /// 该集合下全部 id（已排序，便于测试与分页时行为确定）。
  Future<List<String>> ids(String collection) async {
    try {
      final dir = await _collectionDir(collection);
      final out = <String>[];
      await for (final entity in dir.list()) {
        if (entity is! File) continue;
        final name = entity.uri.pathSegments.last;
        if (!name.endsWith('.json')) continue; // 跳过 `.tmp` 残留
        out.add(name.substring(0, name.length - '.json'.length));
      }
      out.sort();
      return out;
    } on Object catch (error) {
      _logger?.warn(_tag, '列举失败：$collection', detail: error);
      return const <String>[];
    }
  }

  // ------------------------------------------------------------------ 删

  Future<Result<void>> delete(String collection, String id) async {
    try {
      final file = await _fileFor(collection, id);
      if (await file.exists()) await file.delete();
      return const Result.ok(null);
    } on Object catch (error) {
      _logger?.warn(_tag, '删除失败：$collection/$id', detail: error);
      return Result.err(
        StorageFailure('删除失败：$collection/$id', key: '$collection/$id', cause: error),
      );
    }
  }

  /// 清空一个集合（删目录再建回来，比逐个删文件快且不会漏掉 `.tmp`）。
  Future<Result<void>> clear(String collection) async {
    try {
      final dir = await _collectionDir(collection);
      if (await dir.exists()) {
        await dir.delete(recursive: true);
        await dir.create(recursive: true);
      }
      return const Result.ok(null);
    } on Object catch (error) {
      _logger?.warn(_tag, '清空失败：$collection', detail: error);
      return Result.err(
        StorageFailure('清空失败：$collection', key: collection, cause: error),
      );
    }
  }
}
