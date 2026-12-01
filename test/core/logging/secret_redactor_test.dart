import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/logging/log_entry.dart';
import 'package:dglab/core/logging/secret_redactor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SecretRedactor', () {
    test('抹掉 sk- 家族的密钥', () {
      expect(
        SecretRedactor.redact('用这把密钥：sk-proj-abcdefghijklmnopqrstuvwxyz0123'),
        '用这把密钥：${SecretRedactor.mask}',
      );
      expect(SecretRedactor.redact('sk-123456'), SecretRedactor.mask);
    });

    test('sk- 后面的短串不算密钥（避免误伤普通文本）', () {
      expect(SecretRedactor.redact('sk-abc'), 'sk-abc');
    });

    test('抹掉百度千帆的 bce-v3/ALTAK 形态', () {
      expect(
        SecretRedactor.redact('bce-v3/ALTAK-abcdefghijkl/0123456789abcdef'),
        SecretRedactor.mask,
      );
    });

    test('Bearer 令牌只抹值，保留 Bearer 字样', () {
      expect(
        SecretRedactor.redact('Authorization: Bearer eyJhbGciOiJIUzI1NiJ9.abc'),
        'Authorization: Bearer ${SecretRedactor.mask}',
      );
    });

    test('带标签的值被抹掉，但标签与分隔符保留', () {
      final redacted = SecretRedactor.redact(
        'api_key=abcdefgh1234, "token":"zzzzzzzzzzzz", password: hunter2hunter2',
      );
      expect(redacted, contains('api_key='));
      expect(redacted, contains('"token":'));
      expect(redacted, contains('password: '));
      expect(redacted, isNot(contains('abcdefgh1234')));
      expect(redacted, isNot(contains('zzzzzzzzzzzz')));
      expect(redacted, isNot(contains('hunter2hunter2')));
    });

    test('⚠️ 蓝牙十六进制帧必须原样保留', () {
      // 20 字节的 B0 帧 = 40 个 hex 字符。若脱敏规则做成「长串即密钥」，
      // 整个蓝牙调试能力会被废掉 —— 这条用例就是那道防线。
      const frame = '0A0A0A0A14141414181818181C1C1C1C20202020AAAAAAAA';
      expect(SecretRedactor.redact('发送 B0 帧 $frame'), '发送 B0 帧 $frame');
      expect(SecretRedactor.redact('B0 20B: $frame'), 'B0 20B: $frame');
      expect(SecretRedactor.redact('BBFFFFFF0405000000000000'), 'BBFFFFFF0405000000000000');
    });

    test('不含密钥的常规日志不被动过', () {
      const text = '第 3/3 次重试（等待 4000ms）· type=badResponse status=500';
      expect(SecretRedactor.redact(text), text);
    });

    test('脱敏是幂等的', () {
      final once = SecretRedactor.redact('sk-abcdefghijklmn Bearer zzzzzzzzzzzz');
      expect(SecretRedactor.redact(once), once);
      expect(SecretRedactor.redact(once), isNot(contains('abcdefghijklmn')));
    });

    test('空串与 null 安全', () {
      expect(SecretRedactor.redact(null), '');
      expect(SecretRedactor.redact(''), '');
      expect(SecretRedactor.redact('abc'), 'abc');
    });

    test('containsSecret 能识别出泄漏', () {
      expect(SecretRedactor.containsSecret('sk-abcdefghijklmn'), isTrue);
      expect(SecretRedactor.containsSecret('Authorization: Bearer aaaaaaaa'), isTrue);
      expect(SecretRedactor.containsSecret('B0 20B: 0A0A0A0A14141414'), isFalse);
      expect(SecretRedactor.containsSecret(null), isFalse);
    });

    test('redactDetail 只处理字符串', () {
      expect(SecretRedactor.redactDetail('sk-abcdefghijklmn'), SecretRedactor.mask);
      expect(SecretRedactor.redactDetail(42), 42);
      expect(SecretRedactor.redactDetail(null), isNull);
      // 不深挖集合：既不可控（循环引用）又不是泄漏热点。
      final map = <String, Object?>{'key': 'sk-abcdefghijklmn'};
      expect(SecretRedactor.redactDetail(map), same(map));
    });
  });

  group('AppLogger 脱敏兜底', () {
    test('message 与 detail 里的密钥都不会进缓冲', () {
      final logger = AppLogger();
      logger.info('LlmAuth', '注入头：Bearer sk-abcdefghijklmnop', detail: 'api_key=zzzzzzzzzzzz');

      final entry = logger.recent.first;
      expect(entry.message, isNot(contains('sk-abcdefghijklmnop')));
      expect(entry.message, contains(SecretRedactor.mask));
      expect(entry.detail, isNot(contains('zzzzzzzzzzzz')));
    });

    test('redactSecrets=false 时保留原文（仅用于排查脱敏规则本身）', () {
      final logger = AppLogger(redactSecrets: false);
      logger.info('t', 'Bearer sk-abcdefghijklmnop');
      expect(logger.recent.first.message, contains('sk-abcdefghijklmnop'));
    });

    test('帧日志不受影响 —— 脱敏不能把调试能力一起抹掉', () {
      final logger = AppLogger();
      logger.debug('BLE', 'B0 帧已发送', detail: '0A0A0A0A1414141418181818');
      final entry = logger.recent.first;
      expect(entry.message, 'B0 帧已发送');
      expect(entry.detail, '0A0A0A0A1414141418181818');
    });

    test('脱敏后的 entry 仍然正常进流与缓冲', () async {
      final logger = AppLogger();
      final seen = <LogEntry>[];
      final sub = logger.entries.listen(seen.add);
      logger.warn('LLM', '✗ 401 · sk-abcdefghijklmn');

      expect(seen, hasLength(1));
      expect(seen.single.message, isNot(contains('abcdefghijklmn')));
      expect(logger.length, 1);
      await sub.cancel();
    });
  });
}
