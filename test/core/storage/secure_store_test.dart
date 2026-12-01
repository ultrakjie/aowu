import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/error/result.dart';
import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/logging/secret_redactor.dart';
import 'package:dglab/core/storage/secure_store.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_secure_key_value_store.dart';

void main() {
  late FakeSecureKeyValueStore backend;
  late AppLogger logger;
  late SecureStore store;

  setUp(() {
    backend = FakeSecureKeyValueStore();
    logger = AppLogger();
    store = SecureStore(backend: backend, logger: logger);
  });

  group('键名', () {
    test('由 providerId 推导，前缀固定', () {
      expect(SecureStore.storeKeyFor('abc'), 'llm_apikey_abc');
    });

    test('providerId 为空时拒绝写入（否则会写出一个谁都读不到的键）', () async {
      final result = await store.putApiKey('  ', 'sk-abcdefghijklmn');
      expect(result.isErr, isTrue);
      expect(backend.writeCount, 0);
    });
  });

  group('读写往返', () {
    test('写入后可读回，且去掉首尾空白与换行', () async {
      // 粘贴带换行是最常见的「密钥无效」假象，入口必须统一裁掉。
      final put = await store.putApiKey('p1', '  sk-abcdefghijklmn\n ');
      expect(put.isOk, isTrue);

      final read = await store.getApiKey('p1');
      expect(read.valueOrNull, 'sk-abcdefghijklmn');
      expect(backend.values['llm_apikey_p1'], 'sk-abcdefghijklmn');
    });

    test('未配置时是 Ok(null)，不是错误', () async {
      final read = await store.getApiKey('p1');
      expect(read.isOk, isTrue);
      expect(read.valueOrNull, isNull);
    });

    test('写入空白串等价于删除（否则会把「未配置」判成「已配置」）', () async {
      await store.putApiKey('p1', 'sk-abcdefghijklmn');
      final result = await store.putApiKey('p1', '   ');

      expect(result.isOk, isTrue);
      expect(backend.values.containsKey('llm_apikey_p1'), isFalse);
      expect((await store.getApiKey('p1')).valueOrNull, isNull);
    });

    test('删除后读不到', () async {
      await store.putApiKey('p1', 'sk-abcdefghijklmn');
      await store.deleteApiKey('p1');

      expect(backend.values, isEmpty);
      expect((await store.getApiKey('p1')).valueOrNull, isNull);
    });
  });

  group('hasApiKey 与 Result<null> 的坑', () {
    test('已配置为 true，未配置为 false', () async {
      expect((await store.hasApiKey('p1')).valueOrNull, isFalse);
      await store.putApiKey('p1', 'sk-abcdefghijklmn');
      expect((await store.hasApiKey('p1')).valueOrNull, isTrue);
    });

    test('⚠️ 读取失败时 hasApiKey 是 Err —— 不能只看 valueOrNull', () async {
      backend.failure = StateError('keystore 被重置');

      final read = await store.getApiKey('p1');
      final has = await store.hasApiKey('p1');

      // 这正是 SecureStore 文档里那句警告的实测版本：
      // 两种情况下的 valueOrNull 都是 null，靠它无法区分「没配」和「读不到」。
      expect(read.valueOrNull, isNull);
      expect(has.valueOrNull, isNull);
      expect(read.isErr, isTrue);
      expect(has.isErr, isTrue);
      // 真正的判据在这里。
      expect(read.failureOrNull, isA<StorageFailure>());
    });

    test('读取失败的提示语指向「重新保存一次密钥」而不是「去申请密钥」', () async {
      backend.failure = StateError('keystore 被重置');
      final result = await store.getApiKey('p1');

      expect(result.failureOrNull!.message, contains('重新保存'));
    });
  });

  group('缓存', () {
    test('命中的密钥不再读后端（Keystore 读取是跨进程调用）', () async {
      await store.putApiKey('p1', 'sk-abcdefghijklmn');
      expect(backend.readCount, 0, reason: '写入时已同步进缓存');

      // 模拟「缓存是空的、但库里已有这把密钥」。
      store.invalidateCache();
      expect((await store.getApiKey('p1')).valueOrNull, 'sk-abcdefghijklmn');
      expect(backend.readCount, 1);

      await store.getApiKey('p1');
      await store.getApiKey('p1');
      expect(backend.readCount, 1, reason: '第二次起应命中内存缓存');
    });

    test('⚠️ 未命中**不**缓存 —— 否则刚存完密钥也会被读成「未配置」', () async {
      expect(await store.getApiKey('p1'), const Result<String?>.ok(null));
      expect(backend.readCount, 1);

      // 另一个入口（例如恢复备份）直接写后端。
      backend.values['llm_apikey_p1'] = 'sk-abcdefghijklmn';

      expect((await store.getApiKey('p1')).valueOrNull, 'sk-abcdefghijklmn');
      expect(backend.readCount, 2);
    });

    test('删除会一并清掉缓存', () async {
      await store.putApiKey('p1', 'sk-abcdefghijklmn');
      await store.deleteApiKey('p1');
      expect(store.cachedCount, 0);
      expect(backend.readCount, 0);
    });

    test('invalidateCache 可在应用外改动密钥后强制重读', () async {
      await store.getApiKey('p1');
      expect(store.cachedCount, 0, reason: '未命中不缓存');

      await store.putApiKey('p1', 'sk-abcdefghijklmn');
      expect(store.cachedCount, 1);

      store.invalidateCache();
      expect(store.cachedCount, 0);
    });
  });

  group('日志', () {
    test('保存密钥时日志里只有掩码，没有明文', () async {
      await store.putApiKey('p1', 'sk-abcdefghijklmnopqrst');

      final text = logger.recent
          .map((entry) => '${entry.tag}|${entry.message}|${entry.detail}')
          .join('\n');
      expect(text, contains(SecureStore.tag));
      expect(text, contains('sk-a****qrst'));
      expect(text, isNot(contains('sk-abcdefghijklmnopqrst')));
      expect(SecretRedactor.containsSecret(text), isFalse);
    });
  });

  group('maskKey', () {
    test('保留前 4 后 4，便于用户确认「粘的是不是这把」', () {
      expect(SecureStore.maskKey('sk-abcdefghijklmnop'), 'sk-a****mnop');
    });

    test('短密钥不留首尾 —— 留了等于没打码', () {
      expect(SecureStore.maskKey('short'), '****');
      expect(SecureStore.maskKey('123456789012'), '****');
    });

    test('空串返回空串', () {
      expect(SecureStore.maskKey(''), '');
      expect(SecureStore.maskKey('   '), '');
    });
  });
}
