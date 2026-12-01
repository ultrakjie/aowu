import 'package:dglab/core/ble/ble_constants.dart';
import 'package:dglab/core/ble/safety_config.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('出厂默认值', () {
    test('上限 50 / 限速 10 / 会话 30s / AI 直接执行 / AI 不可改软上限', () {
      const config = SafetyConfig();

      expect(config.hardMaxStrengthA, ChannelStrengthRange.defaultUserCap);
      expect(config.hardMaxStrengthB, ChannelStrengthRange.defaultUserCap);
      expect(config.hardMaxStrengthA, 50);
      expect(config.maxRampPer100ms, SafetyConfig.defaultMaxRampPer100ms);
      expect(config.maxSessionDuration, const Duration(seconds: 30));
      expect(config.aiPolicy, AiStrengthPolicy.auto);
      expect(config.confirmThreshold, SafetyConfig.defaultConfirmThreshold);
      expect(config.allowAiModifySoftLimit, isFalse);
      expect(config.strictestMax, 50);
    });
  });

  group('净化：越界回落到默认值，而不是夹到边界', () {
    test('上限 500 回落成 50（而不是物理上限 200）', () {
      // 合法来源只有设置页的 1–200，读到 500 只能是数据损坏或手工改过。
      // 夹到 200 等于把错误放大成设备最大出力，回落到默认才是保守解读。
      expect(SafetyConfig.sanitizeCap(500), ChannelStrengthRange.defaultUserCap);
      expect(SafetyConfig.sanitizeCap(0), ChannelStrengthRange.defaultUserCap);
      expect(SafetyConfig.sanitizeCap(-10), ChannelStrengthRange.defaultUserCap);
    });

    test('边界值 1 与 200 被保留', () {
      expect(SafetyConfig.sanitizeCap(ChannelStrengthRange.userCapMin), 1);
      expect(SafetyConfig.sanitizeCap(ChannelStrengthRange.userCapMax), 200);
    });

    test('限速非正回落；会话时长越界回落', () {
      expect(SafetyConfig.sanitizeRamp(0), SafetyConfig.defaultMaxRampPer100ms);
      expect(SafetyConfig.sanitizeRamp(-1), SafetyConfig.defaultMaxRampPer100ms);
      expect(SafetyConfig.sanitizeRamp(300), SafetyConfig.defaultMaxRampPer100ms);
      expect(SafetyConfig.sanitizeSessionDuration(Duration.zero), SafetyConfig.defaultMaxSessionDuration);
      expect(SafetyConfig.sanitizeSessionDuration(const Duration(hours: 9)), SafetyConfig.defaultMaxSessionDuration);
    });

    test('sanitized() 一次性净化全部字段', () {
      const dirty = SafetyConfig(
        hardMaxStrengthA: 999,
        hardMaxStrengthB: 0,
        maxRampPer100ms: -1,
        maxSessionDuration: Duration(hours: 9),
        confirmThreshold: 9999,
      );

      final clean = dirty.sanitized();

      expect(clean.hardMaxStrengthA, 50);
      expect(clean.hardMaxStrengthB, 50);
      expect(clean.maxRampPer100ms, SafetyConfig.defaultMaxRampPer100ms);
      expect(clean.maxSessionDuration, SafetyConfig.defaultMaxSessionDuration);
      // 确认阈值只是「阈值」，不是安全上限，越界夹紧到边界即可。
      expect(clean.confirmThreshold, ChannelStrengthRange.max);
    });
  });

  group('JSON 往返与容错', () {
    test('往返保持相等', () {
      const original = SafetyConfig(
        hardMaxStrengthA: 30,
        hardMaxStrengthB: 80,
        maxRampPer100ms: 5,
        maxSessionDuration: Duration(seconds: 45),
        aiPolicy: AiStrengthPolicy.confirmOver,
        confirmThreshold: 60,
      );

      expect(SafetyConfig.fromJson(original.toJson()), original);
    });

    test('字段全缺 → 全部默认值', () {
      expect(SafetyConfig.fromJson(const <String, dynamic>{}), const SafetyConfig());
    });

    test('类型不对 → 该字段回落默认，不影响其它字段', () {
      final config = SafetyConfig.fromJson(const <String, dynamic>{
        'hardMaxStrengthA': 'abc',
        'hardMaxStrengthB': 120,
        'maxRampPer100ms': null,
      });

      expect(config.hardMaxStrengthA, 50);
      expect(config.hardMaxStrengthB, 120);
      expect(config.maxRampPer100ms, SafetyConfig.defaultMaxRampPer100ms);
    });

    test('被改坏的 prefs 读不出「比默认更宽松」的配置', () {
      final config = SafetyConfig.fromJson(const <String, dynamic>{
        'hardMaxStrengthA': 200,
        'hardMaxStrengthB': 500,
      });

      // 200 本身合法，保留；500 越界 → 回落 50。
      expect(config.hardMaxStrengthA, 200);
      expect(config.hardMaxStrengthB, 50);
    });

    test('未知策略名回落 auto，而不是 confirmAll', () {
      // 回落到 confirmAll 会让升级后的 AI 突然全部弹窗，属于功能性回归。
      expect(SafetyConfig.fromJson(const <String, dynamic>{'aiPolicy': 'someFuturePolicy'}).aiPolicy,
          AiStrengthPolicy.auto);
    });

    test('会话时长按毫秒整数往返', () {
      final config = SafetyConfig.fromJson(const <String, dynamic>{'maxSessionDurationMs': 12000});
      expect(config.maxSessionDuration, const Duration(seconds: 12));
    });
  });

  group('AiStrengthPolicy', () {
    test('inherit 落到 fallback', () {
      expect(AiStrengthPolicy.inherit.resolve(AiStrengthPolicy.auto), AiStrengthPolicy.auto);
      expect(AiStrengthPolicy.inherit.resolve(AiStrengthPolicy.confirmAll), AiStrengthPolicy.confirmAll);
    });

    test('非 inherit 保持自身', () {
      expect(AiStrengthPolicy.confirmOver.resolve(AiStrengthPolicy.auto), AiStrengthPolicy.confirmOver);
    });

    test('requiresConfirmation 只对两档确认策略为真', () {
      expect(AiStrengthPolicy.auto.requiresConfirmation, isFalse);
      expect(AiStrengthPolicy.confirmOver.requiresConfirmation, isTrue);
      expect(AiStrengthPolicy.confirmAll.requiresConfirmation, isTrue);
    });

    test('fromName 未知返回 null', () {
      expect(AiStrengthPolicy.fromName('confirmAll'), AiStrengthPolicy.confirmAll);
      expect(AiStrengthPolicy.fromName('nope'), isNull);
    });
  });

  group('单通道上限读写', () {
    test('maxFor 按通道取值', () {
      const config = SafetyConfig(hardMaxStrengthA: 20, hardMaxStrengthB: 70);
      expect(config.maxFor(ChannelId.a), 20);
      expect(config.maxFor(ChannelId.b), 70);
      expect(config.strictestMax, 20);
    });

    test('withMaxFor 设值同样经过净化', () {
      expect(const SafetyConfig().withMaxFor(ChannelId.a, 999).hardMaxStrengthA, 50);
      expect(const SafetyConfig().withMaxFor(ChannelId.b, 33).hardMaxStrengthB, 33);
    });
  });

  test('相等性与 hashCode（Riverpod 3.x 依赖它过滤通知）', () {
    const a = SafetyConfig(hardMaxStrengthA: 30);
    const b = SafetyConfig(hardMaxStrengthA: 30);

    expect(a, b);
    expect(a.hashCode, b.hashCode);
    expect(a == const SafetyConfig(hardMaxStrengthA: 31), isFalse);
  });

  // 2026-11 长时输出：新增「单次最长输出」天花板，与「单次授权租约」相互约束。
  group('单次最长输出（maxSessionTotalDuration）', () {
    test('默认 60 分钟，租约仍是 30 秒', () {
      const config = SafetyConfig();
      expect(config.maxSessionTotalDuration, const Duration(minutes: 60));
      expect(config.maxSessionDuration, const Duration(seconds: 30));
    });

    test('越界（0 秒 / 2 小时）回落默认，而不是夹到边界', () {
      expect(
        const SafetyConfig(maxSessionTotalDuration: Duration.zero).sanitized().maxSessionTotalDuration,
        SafetyConfig.defaultMaxSessionTotalDuration,
      );
      expect(
        const SafetyConfig(maxSessionTotalDuration: Duration(hours: 2))
            .sanitized()
            .maxSessionTotalDuration,
        SafetyConfig.defaultMaxSessionTotalDuration,
      );
    });

    test('天花板低于租约时抬到租约，避免「批了 5 分钟却 1 分钟就断」', () {
      final config = const SafetyConfig(
        maxSessionDuration: Duration(minutes: 30),
        maxSessionTotalDuration: Duration(minutes: 5),
      ).sanitized();

      expect(config.maxSessionTotalDuration, const Duration(minutes: 30));
      expect(config.maxSessionDuration, const Duration(minutes: 30));
    });

    test('JSON 往返保持天花板', () {
      const config = SafetyConfig(maxSessionTotalDuration: Duration(minutes: 30));
      final restored = SafetyConfig.fromJson(config.toJson());
      expect(restored.maxSessionTotalDuration, const Duration(minutes: 30));
      expect(restored, config);
    });

    test('旧版 prefs 缺该字段时默认 60 分钟（升级后长输出立即可用）', () {
      final restored = SafetyConfig.fromJson(<String, dynamic>{
        'hardMaxStrengthA': 40,
        'maxSessionDurationMs': 30000,
      });
      expect(restored.maxSessionTotalDuration, const Duration(minutes: 60));
      expect(restored.hardMaxStrengthA, 40, reason: '缺字段不应影响其它字段');
    });
  });
}
