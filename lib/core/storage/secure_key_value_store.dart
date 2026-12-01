import 'package:flutter_secure_storage/flutter_secure_storage.dart';

/// 加密键值存储的**最小接口**。
///
/// 存在的唯一理由是**可测试性**：`flutter_secure_storage` 全部走
/// MethodChannel，在 `flutter test` 里没有平台实现，一调用就抛
/// `MissingPluginException`。若 [SecureStore] 直接依赖插件类型，
/// 「密钥读写」这条路径就永远只能靠真机手测 —— 而它恰好是
/// 最容易写错（键名拼错、缓存没失效、空串语义）的地方。
///
/// 因此把插件挡在这一层后面：生产用 [FlutterSecureKeyValueStore]，
/// 测试用内存实现（`test/support/` 里）。
abstract interface class SecureKeyValueStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);

  Future<void> delete(String key);
}

/// 生产实现：Android Keystore / iOS Keychain 直通。
///
/// ## Android 选项（改这里之前先看这段）
///
/// ⚠️ `flutter_secure_storage` **10.0 起删掉了 `encryptedSharedPreferences` 参数**，
/// 网上教程里那句 `AndroidOptions(encryptedSharedPreferences: true)` 在本项目
/// （11.2.0）**编译不过**。原因是它不再是「可选项」——默认实现已经是
/// AES-GCM 存储 + RSA-OAEP 密钥包装，且要求 API 23+（与本项目 `minSdk 23` 一致）。
/// 所以这里显式写 `AndroidOptions()` 只是「把默认值写出来」，语义是
/// 「我要的就是默认的强加密档，不要生物识别」。
///
/// ## iOS 选项
///
/// [KeychainAccessibility.first_unlock]：设备重启后**首次解锁后**即可读取。
/// 不用 `unlocked`（每次读都要当前已解锁，后台刷新会失败），
/// 也不用 `passcode`（没有密码的机器上会直接写失败）。
final class FlutterSecureKeyValueStore implements SecureKeyValueStore {
  FlutterSecureKeyValueStore({FlutterSecureStorage? storage})
      : _storage = storage ??
            const FlutterSecureStorage(
              aOptions: AndroidOptions(),
              iOptions: IOSOptions(accessibility: KeychainAccessibility.first_unlock),
            );

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) => _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);
}
