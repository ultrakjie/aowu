import 'package:shared_preferences/shared_preferences.dart';

import '../error/app_failure.dart';
import '../error/result.dart';
import '../logging/app_logger.dart';
import '../logging/log_entry.dart';
import '../utils/json_coerce.dart';

/// 普通键值存储的**最小接口**。
///
/// 与 [SecureKeyValueStore] 同一个理由：`shared_preferences` 走 MethodChannel，
/// `flutter test` 里没有平台实现，直接依赖它 = 「服务商列表 / 角色列表 / 会话索引」
/// 这些仓储在单测里全部不可达。而它们恰恰是最该被测的（键名拼错、脏数据容错、
/// 写失败不能污染缓存）。
///
/// 只暴露一个 `Object?` 读写口（而不是 `getString`/`getInt`/… 十来个方法），
/// 是因为真实的 prefs 值域就这五种，类型判断集中在 [SharedPrefsKeyValueStore.write]
/// 一处比散成十个方法更好审。
abstract interface class PrefsKeyValueStore {
  Future<Object?> read(String key);

  Future<void> write(String key, Object value);

  Future<void> delete(String key);

  Future<Set<String>> keys();
}

/// 生产实现：`shared_preferences` 直通。
///
/// ⚠️ **不要**把 API Key 之类的东西写进来。prefs 在 Android 上是明文 XML、
/// iOS 上是明文 plist，连 root 都不用就能读。密钥一律走
/// `core/storage/secure_store.dart`（见 docs/01「存储选型」表）。
final class SharedPrefsKeyValueStore implements PrefsKeyValueStore {
  SharedPrefsKeyValueStore({SharedPreferences? prefs}) : _injected = prefs;

  final SharedPreferences? _injected;
  SharedPreferences? _cache;

  /// `getInstance()` 是异步的（首次要读整份文件），之后全在内存里。
  /// 所以这里缓存实例，但**接口仍声明成异步** —— 让「调用点不用关心
  /// 此刻是首次还是后续」比省掉一个 `await` 重要。
  Future<SharedPreferences> get _prefs async =>
      _cache ??= _injected ?? await SharedPreferences.getInstance();

  @override
  Future<Object?> read(String key) async => (await _prefs).get(key);

  @override
  Future<void> write(String key, Object value) async {
    final prefs = await _prefs;
    final accepted = switch (value) {
      String v => prefs.setString(key, v),
      int v => prefs.setInt(key, v),
      double v => prefs.setDouble(key, v),
      bool v => prefs.setBool(key, v),
      List<String> v => prefs.setStringList(key, v),
      _ => throw ArgumentError.value(
          value,
          'value',
          'prefs 只支持 String / int / double / bool / List<String>',
        ),
    };
    // `setX` 返回 false 表示平台侧拒绝写入（不是异常）。当成功处理会让
    // 「保存了但重启就没了」变成一个静默的假象，所以这里主动抛出去。
    if (!await accepted) {
      throw StateError('偏好项被平台拒绝写入：$key');
    }
  }

  @override
  Future<void> delete(String key) async {
    await (await _prefs).remove(key);
  }

  @override
  Future<Set<String>> keys() async => (await _prefs).getKeys();
}

/// 类型化的 prefs 封装：读带回退、写回 `Result`、JSON 数组/对象一把梭。
///
/// ## 为什么错误策略是「读静默、写显式」
///
/// - **读**失败（类型不符 / 平台异常）一律回落到「未配置」。调用方（服务商列表、
///   角色列表、上次选的模型…）本来就都定义了默认值，这里抛异常只会让启动路径
///   多一条崩溃可能，却没有任何补救动作。原因记进日志，便于事后诊断。
/// - **写**失败必须让用户知道 —— 用户点了「保存」而数据没落盘，是必须给反馈的。
///   所以写路径返回 `Result<void>`，由 UI 决定怎么呈现。
final class PrefsStore {
  PrefsStore({PrefsKeyValueStore? backend, this._logger})
      : _backend = backend ?? SharedPrefsKeyValueStore();

  final PrefsKeyValueStore _backend;
  final AppLogger? _logger;

  static const String _tag = LogTags.storage;

  // ------------------------------------------------------------------ 读

  Future<String?> getString(String key) => _read<String>(key);

  Future<bool?> getBool(String key) => _read<bool>(key);

  Future<int?> getInt(String key) => _read<int>(key);

  Future<double?> getDouble(String key) => _read<double>(key);

  Future<List<String>?> getStringList(String key) => _read<List<String>>(key);

  /// 带默认值的读取，省掉调用点的 `?? 默认值`（语义相同，但少一次眼误）。
  Future<String> stringOr(String key, String fallback) async =>
      await getString(key) ?? fallback;

  Future<bool> boolOr(String key, bool fallback) async => await getBool(key) ?? fallback;

  Future<int> intOr(String key, int fallback) async => await getInt(key) ?? fallback;

  Future<T?> _read<T>(String key) async {
    try {
      final raw = await _backend.read(key);
      if (raw is T) return raw;
      if (raw != null) {
        // 典型来源：上一版把该键写成 String，这一版按 int 读。
        _logger?.warn(
          _tag,
          '偏好项类型不符，按未配置处理：$key（实际 ${raw.runtimeType}）',
        );
      }
      return null;
    } on Object catch (error) {
      _logger?.warn(_tag, '偏好项读取失败，回退默认值：$key', detail: error);
      return null;
    }
  }

  // ------------------------------------------------------------------ 写

  Future<Result<void>> setString(String key, String value) => _write(key, value);

  Future<Result<void>> setBool(String key, bool value) => _write(key, value);

  Future<Result<void>> setInt(String key, int value) => _write(key, value);

  Future<Result<void>> setDouble(String key, double value) => _write(key, value);

  Future<Result<void>> setStringList(String key, List<String> value) => _write(key, value);

  Future<Result<void>> remove(String key) async {
    try {
      await _backend.delete(key);
      return const Result.ok(null);
    } on Object catch (error) {
      _logger?.warn(_tag, '偏好项删除失败：$key', detail: error);
      return Result.err(StorageFailure('删除失败：$key', key: key, cause: error));
    }
  }

  Future<Result<void>> _write(String key, Object value) async {
    try {
      await _backend.write(key, value);
      return const Result.ok(null);
    } on Object catch (error) {
      _logger?.warn(_tag, '偏好项写入失败：$key', detail: error);
      return Result.err(StorageFailure('保存失败：$key', key: key, cause: error));
    }
  }

  // ------------------------------------------------------------------ 键

  /// 列出全部键。读不到时回空集（而不是抛）—— 调用点都是「扫一遍看看有什么」。
  Future<Set<String>> keys() async {
    try {
      return Set<String>.unmodifiable(await _backend.keys());
    } on Object catch (error) {
      _logger?.warn(_tag, '偏好键列举失败', detail: error);
      return const <String>{};
    }
  }

  Future<Set<String>> keysWithPrefix(String prefix) async {
    final all = await keys();
    return Set<String>.unmodifiable(all.where((key) => key.startsWith(prefix)));
  }

  // ------------------------------------------------------------- JSON 读写

  /// 读一个 JSON **数组**（`CrudLocalRepository` 的底座）。
  ///
  /// ⚠️ 单条坏数据**只丢那一条**。整份解析失败就让服务商列表 / 角色列表全空，
  /// 这种「一条脏记录毁掉全部配置」的爆炸半径完全没必要 —— 其余条目明明是可用的。
  Future<List<Map<String, dynamic>>> readJsonList(String key) async {
    final raw = await _read<String>(key);
    if (raw == null || raw.trim().isEmpty) return <Map<String, dynamic>>[];

    final decoded = JsonCoerce.decode(raw);
    if (decoded is! List) {
      _logger?.warn(_tag, '偏好项不是 JSON 数组，按空列表处理：$key');
      return <Map<String, dynamic>>[];
    }

    final out = <Map<String, dynamic>>[];
    for (var i = 0; i < decoded.length; i++) {
      final map = JsonCoerce.asMap(decoded[i]);
      if (map == null) {
        _logger?.warn(_tag, 'JSON 数组第 $i 项不是对象，已丢弃：$key');
        continue;
      }
      out.add(map);
    }
    if (out.length != decoded.length) {
      _logger?.warn(_tag, '读取 $key 时丢弃了 ${decoded.length - out.length} 条脏数据');
    }
    return out;
  }

  Future<Result<void>> writeJsonList(String key, List<Map<String, dynamic>> items) =>
      _write(key, JsonCoerce.encode(items));

  /// 读一个 JSON **对象**。坏数据与非对象一律当「没有」。
  Future<Map<String, dynamic>?> readJsonMap(String key) async {
    final raw = await _read<String>(key);
    if (raw == null || raw.trim().isEmpty) return null;

    final decoded = JsonCoerce.decode(raw);
    final map = JsonCoerce.asMap(decoded);
    if (map == null) {
      _logger?.warn(_tag, '偏好项不是 JSON 对象，按未配置处理：$key');
    }
    return map;
  }

  Future<Result<void>> writeJsonMap(String key, Map<String, dynamic> json) =>
      _write(key, JsonCoerce.encode(json));
}
