import 'package:dglab/core/storage/prefs_store.dart';

/// 内存版普通键值存储。
///
/// 为什么不用官方的 `SharedPreferences.setMockInitialValues`：
/// ① 它会改**全局**静态状态，用例之间会互相污染，跑单个用例与跑全量结果不同；
/// ② 它不给「写入被平台拒绝」「读取抛异常」这两个分支留**注入点** ——
///    而 `CrudLocalRepository` 里最要紧的一条不变量恰恰是
///    「写失败时缓存不能被污染」，那条路径必须能真跑。
final class FakePrefsKeyValueStore implements PrefsKeyValueStore {
  FakePrefsKeyValueStore([Map<String, Object>? seed])
      : _values = <String, Object>{...?seed};

  final Map<String, Object> _values;

  /// 当前存的内容（只读快照，用于断言「到底写进去了什么」）。
  Map<String, Object> get values => Map<String, Object>.unmodifiable(_values);

  int readCount = 0;
  int writeCount = 0;
  int deleteCount = 0;

  /// 打开后所有读都抛异常（模拟平台侧故障）。
  bool failReads = false;

  /// 打开后所有写都抛异常。
  bool failWrites = false;

  /// 打开后所有删除都抛异常。
  bool failDeletes = false;

  /// 打开后 `keys()` 抛异常。
  bool failKeys = false;

  /// 只让**指定键**的写失败，用于验证「失败那条不落盘、其余照常」。
  final Set<String> failWriteKeys = <String>{};

  void seed(String key, Object value) => _values[key] = value;

  @override
  Future<Object?> read(String key) async {
    readCount++;
    if (failReads) throw StateError('模拟平台读取失败：$key');
    return _values[key];
  }

  @override
  Future<void> write(String key, Object value) async {
    writeCount++;
    if (failWrites || failWriteKeys.contains(key)) {
      throw StateError('模拟平台写入失败：$key');
    }
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    deleteCount++;
    if (failDeletes) throw StateError('模拟平台删除失败：$key');
    _values.remove(key);
  }

  @override
  Future<Set<String>> keys() async {
    if (failKeys) throw StateError('模拟平台列举键失败');
    return _values.keys.toSet();
  }
}
