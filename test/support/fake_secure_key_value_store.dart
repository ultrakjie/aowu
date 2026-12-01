import 'package:dglab/core/storage/secure_key_value_store.dart';

/// 内存版加密存储，供单元测试使用。
///
/// 刻意实现的是 [SecureKeyValueStore] 这个**最小接口**而不是去 mock
/// `FlutterSecureStorage`：后者是 final 类 + 静态 MethodChannel，
/// mock 起来又脆又长，而真正值得测的语义（缓存、空串、读失败要能被区分）
/// 全在 [SecureStore] 里。
class FakeSecureKeyValueStore implements SecureKeyValueStore {
  final Map<String, String> values = <String, String>{};

  /// 读取次数。用来断言「缓存确实避免了重复读 Keystore」。
  int readCount = 0;

  int writeCount = 0;

  /// 非 null 时，所有操作都抛这个异常（模拟 Keystore 被重置 / 无锁屏密码）。
  Object? failure;

  @override
  Future<String?> read(String key) async {
    readCount += 1;
    if (failure != null) throw failure!;
    return values[key];
  }

  @override
  Future<void> write(String key, String value) async {
    writeCount += 1;
    if (failure != null) throw failure!;
    values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    if (failure != null) throw failure!;
    values.remove(key);
  }
}
