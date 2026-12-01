import '../error/app_failure.dart';
import '../error/result.dart';
import '../logging/app_logger.dart';
import 'secure_key_value_store.dart';

/// 密钥仓库。**全应用唯一允许接触密钥明文的地方。**
///
/// ## 不变量
///
/// 1. 密钥只在这里进出，且**只往里存、从不往外记**：本类的日志只出现
///    providerId 与掩码后的形态（见 [maskKey]），方法参数不进日志。
/// 2. 对外一律返回 `Result`，不抛异常 —— 判断「有没有密钥」必须用
///    [hasApiKey] 或 `fold`，**不能用 `valueOrNull`**：`Ok(null)` 与
///    `Err(...)` 的 `valueOrNull` 都是 `null`，这条是刻意写进文档的坑。
/// 3. 键名由 [storeKeyFor] 从 providerId 推导，**不接受调用方直接给键名** ——
///    否则拼错键名会表现为「保存成功但读不到」，且没有任何报错。
///
/// ## 缓存
///
/// Keystore / Keychain 读取是**跨进程调用**（Android 真机上 10–50ms 量级），
/// 而工具调用循环一轮可能连发好几次请求。所以命中后缓存在内存里。
///
/// 只缓存**命中**，不缓存未命中：未命中往往是「用户还没配」，
/// 每次重读代价可忽略；而一旦把 null 也缓存住，用户刚存完密钥、
/// 某个更早构造的实例就会一直返回 null，症状是「设置了密钥却说没配」。
/// 写入/删除时同步更新缓存，因此不存在陈旧窗口。
class SecureStore {
  SecureStore({SecureKeyValueStore? backend, this._logger})
      : _backend = backend ?? FlutterSecureKeyValueStore();

  /// 键名前缀。**不要改**：改了等于把已有用户的密钥全部孤立。
  static const String _kApiKeyPrefix = 'llm_apikey_';

  static const String tag = 'SecureStore';

  /// providerId → 存储键名。
  ///
  /// `LlmProvider.apiKeyRef` 存的应当就是这个值（设置页用它判断「已配置」），
  /// 这样「界面说有」和「实际能读到」用的是同一个字符串。
  static String storeKeyFor(String providerId) => '$_kApiKeyPrefix$providerId';

  final SecureKeyValueStore _backend;
  final AppLogger? _logger;

  /// providerId → 密钥明文。**仅缓存命中项**，见类文档。
  final Map<String, String> _cache = <String, String>{};

  /// 已缓存的条数（诊断用）。
  int get cachedCount => _cache.length;

  /// 保存密钥。
  ///
  /// 传入空白串等价于[deleteApiKey]：设置页的「清空」按钮就是想删掉它，
  /// 存一个空串进去会让 `hasApiKey` 返回 true，从而把「未配置」判成「已配置」。
  Future<Result<void>> putApiKey(String providerId, String plain) async {
    if (providerId.trim().isEmpty) {
      return const Result.err(StorageFailure('providerId 为空，无法保存密钥'));
    }
    // 粘贴时带的换行/空格是最常见的「密钥无效」假象来源，入口统一去掉。
    final key = plain.trim();
    if (key.isEmpty) return deleteApiKey(providerId);

    try {
      await _backend.write(storeKeyFor(providerId), key);
    } catch (error) {
      _logger?.warn(tag, '保存密钥失败', detail: 'provider=$providerId');
      return Result.err(
        StorageFailure('保存密钥失败，请确认设备已设置锁屏密码', cause: error, key: storeKeyFor(providerId)),
      );
    }
    _cache[providerId] = key;
    _logger?.info(tag, '已保存密钥 ${maskKey(key)}', detail: 'provider=$providerId');
    return const Result.ok(null);
  }

  /// 读取密钥明文。
  ///
  /// 真正的调用点只有 `AuthInterceptor`。**不要**把这东西的结果放进任何
  /// 会进日志的对象里（`LlmProvider`、请求体、异常信息都不行）。
  Future<Result<String?>> getApiKey(String providerId) async {
    final cached = _cache[providerId];
    if (cached != null) return Result.ok(cached);

    try {
      final value = await _backend.read(storeKeyFor(providerId));
      if (value == null || value.trim().isEmpty) return const Result.ok(null);
      _cache[providerId] = value;
      return Result.ok(value);
    } catch (error) {
      _logger?.warn(tag, '读取密钥失败', detail: 'provider=$providerId');
      return Result.err(
        StorageFailure('读取本机密钥失败，请到设置页重新保存一次密钥', cause: error, key: storeKeyFor(providerId)),
      );
    }
  }

  Future<Result<void>> deleteApiKey(String providerId) async {
    _cache.remove(providerId);
    try {
      await _backend.delete(storeKeyFor(providerId));
      return const Result.ok(null);
    } catch (error) {
      return Result.err(
        StorageFailure('删除密钥失败', cause: error, key: storeKeyFor(providerId)),
      );
    }
  }

  /// 是否已配置密钥。**业务判断用这个，不要用 `getApiKey(...).valueOrNull != null`。**
  Future<Result<bool>> hasApiKey(String providerId) async {
    if (_cache.containsKey(providerId)) return const Result.ok(true);
    return (await getApiKey(providerId)).map((value) => value != null);
  }

  /// 清空内存缓存。密钥在**本应用之外**被改动过（例如恢复备份）时调用。
  void invalidateCache() => _cache.clear();

  /// 打码后的密钥，**唯一允许进日志 / 界面的形态**。
  ///
  /// 保留前 4 位与后 4 位：用户要确认「我粘的是不是这把」，
  /// 全打码反而让人只能靠删除重存来验证。短密钥不留首尾 —— 留了就等于没打码。
  static String maskKey(String key) {
    final value = key.trim();
    if (value.isEmpty) return '';
    if (value.length <= 12) return '****';
    return '${value.substring(0, 4)}****${value.substring(value.length - 4)}';
  }
}
