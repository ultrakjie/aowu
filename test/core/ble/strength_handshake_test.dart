import 'package:dglab/core/ble/safety_config.dart';
import 'package:dglab/core/ble/safety_guard.dart';
import 'package:dglab/core/ble/strength_handshake.dart';
import 'package:dglab/core/protocol/b0_frame_composer.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/strength_parse_mode.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// 走一个 tick：合成器取意图，并且该意图**真的被写进帧**（触发 `onFrameSent`）。
B0Intent? runTick(StrengthHandshake handshake, int index, DateTime at) {
  final intent = handshake.contribute(index, at);
  if (intent != null) handshake.onFrameSent(index);
  return intent;
}

void main() {
  final epoch = DateTime(2026, 9, 23, 12);
  var now = epoch;

  late SafetyGuard safety;
  late StrengthHandshake handshake;

  setUp(() {
    now = epoch;
    safety = SafetyGuard(clock: () => now);
    handshake = StrengthHandshake(safety: safety);
  });

  group('初始状态', () {
    test('目标与实际都是 0，门控空闲', () {
      expect(handshake.desired(ChannelId.a), 0);
      expect(handshake.desired(ChannelId.b), 0);
      expect(handshake.actual(ChannelId.a), 0);
      expect(handshake.isGateOpen, isTrue);
      expect(handshake.ackCount, 0);
    });

    test('目标与实际一致时不产生任何意图（避免空闲刷强度指令）', () {
      expect(runTick(handshake, 1, epoch), isNull);
    });
  });

  group('目标设定', () {
    test('setTarget 夹紧到用户上限', () {
      handshake.setTarget(ChannelId.a, 999);
      expect(handshake.desired(ChannelId.a), 50);
    });

    test('setTarget 返回是否真的发生变化', () {
      expect(handshake.setTarget(ChannelId.a, 10), isTrue);
      expect(handshake.setTarget(ChannelId.a, 10), isFalse);
    });

    test('连点三次 +5 的目标是 +15 —— 不丢点击', () {
      handshake.nudge(ChannelId.a, 5);
      handshake.nudge(ChannelId.a, 5);
      handshake.nudge(ChannelId.a, 5);

      expect(handshake.desired(ChannelId.a), 15);
    });

    test('nudge 不会越过上限', () {
      handshake.setTarget(ChannelId.a, 48);
      handshake.nudge(ChannelId.a, 5);

      expect(handshake.desired(ChannelId.a), 50);
    });
  });

  group('序列号门控', () {
    test('首次下发用序列号 1 与绝对模式', () {
      handshake.setTarget(ChannelId.a, 10);

      final intent = runTick(handshake, 1, epoch);
      final directive = intent!.strength!;

      expect(directive.sequence, 1);
      expect(directive.modeA, StrengthParseMode.absolute);
      expect(directive.settingA, 10);
      expect(directive.modeB, StrengthParseMode.none);
      expect(handshake.isGateOpen, isFalse);
      expect(handshake.pendingSequence, 1);
    });

    test('未收到确认前门控保持关闭，不再产生新意图', () {
      handshake.setTarget(ChannelId.a, 50);
      runTick(handshake, 1, epoch);

      now = epoch.add(const Duration(milliseconds: 100));
      expect(runTick(handshake, 2, now), isNull);
      now = now.add(const Duration(milliseconds: 100));
      expect(runTick(handshake, 3, now), isNull);
    });

    test('收到同序列号 B1 后解除门控', () {
      handshake.setTarget(ChannelId.a, 10);
      final directive = runTick(handshake, 1, epoch)!.strength!;

      handshake.onB1(B1Message(sequence: directive.sequence, strengthA: 10, strengthB: 0));

      expect(handshake.isGateOpen, isTrue);
      expect(handshake.ackCount, 1);
      expect(handshake.actual(ChannelId.a), 10);
    });

    test('序列号 0（滚轮等非 B0 来源）不解除门控', () {
      handshake.setTarget(ChannelId.a, 10);
      runTick(handshake, 1, epoch);

      handshake.onB1(const B1Message(sequence: 0, strengthA: 3, strengthB: 0));

      expect(handshake.isGateOpen, isFalse);
      expect(handshake.ackCount, 0);
      expect(handshake.actual(ChannelId.a), 3);
    });

    test('序列号在 1–15 之间循环，永远跳过 0', () {
      final sequences = <int>[];
      var applied = 0;

      for (var i = 1; i <= 16; i++) {
        handshake.setTarget(ChannelId.a, applied == 0 ? 10 : 0);
        final directive = runTick(handshake, i, now)!.strength!;
        sequences.add(directive.sequence);
        handshake.onB1(
          B1Message(sequence: directive.sequence, strengthA: directive.settingA, strengthB: 0),
        );
        applied = directive.settingA;
        now = now.add(const Duration(milliseconds: 100));
      }

      expect(sequences, [1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 1]);
      expect(sequences.contains(0), isFalse);
    });
  });

  group('渐进爬升（绝对模式 + 每帧限速）', () {
    test('0 → 50 需要 5 次确认，每次 +10，绝不一帧跳到上限', () {
      handshake.setTarget(ChannelId.a, 50);

      final steps = <int>[];
      for (var i = 1; i <= 5; i++) {
        final directive = runTick(handshake, i, now)!.strength!;
        steps.add(directive.settingA);
        handshake.onB1(
          B1Message(sequence: directive.sequence, strengthA: directive.settingA, strengthB: 0),
        );
        now = now.add(const Duration(milliseconds: 100));
      }

      expect(steps, [10, 20, 30, 40, 50]);
      expect(handshake.actual(ChannelId.a), 50);
      expect(handshake.desired(ChannelId.a), 50);
    });

    test('到达目标后不再产生意图', () {
      handshake.setTarget(ChannelId.a, 10);
      final directive = runTick(handshake, 1, now)!.strength!;
      handshake.onB1(B1Message(sequence: directive.sequence, strengthA: 10, strengthB: 0));

      now = now.add(const Duration(milliseconds: 100));
      expect(runTick(handshake, 2, now), isNull);
    });

    test('双向：50 → 0 同样每帧最多降 10', () {
      handshake.setTarget(ChannelId.a, 50);
      for (var i = 1; i <= 5; i++) {
        final d = runTick(handshake, i, now)!.strength!;
        handshake.onB1(B1Message(sequence: d.sequence, strengthA: d.settingA, strengthB: 0));
        now = now.add(const Duration(milliseconds: 100));
      }

      handshake.setTarget(ChannelId.a, 0);
      final downSteps = <int>[];
      for (var i = 6; i <= 10; i++) {
        final d = runTick(handshake, i, now)!.strength!;
        downSteps.add(d.settingA);
        handshake.onB1(B1Message(sequence: d.sequence, strengthA: d.settingA, strengthB: 0));
        now = now.add(const Duration(milliseconds: 100));
      }

      expect(downSteps, [40, 30, 20, 10, 0]);
    });

    test('双通道在同一帧内一起下发（协议要求 A/B 共用序列号与 mode）', () {
      handshake.setTarget(ChannelId.a, 10);
      handshake.setTarget(ChannelId.b, 5);

      final directive = runTick(handshake, 1, epoch)!.strength!;

      expect(directive.modeA, StrengthParseMode.absolute);
      expect(directive.modeB, StrengthParseMode.absolute);
      expect(directive.settingA, 10);
      expect(directive.settingB, 5);
      expect(directive.sequence, 1, reason: '一次确认即可同时释放两个通道');
    });

    test('一次确认同时确认两个通道', () {
      handshake.setTarget(ChannelId.a, 10);
      handshake.setTarget(ChannelId.b, 5);
      final directive = runTick(handshake, 1, epoch)!.strength!;

      handshake.onB1(B1Message(sequence: directive.sequence, strengthA: 10, strengthB: 5));

      expect(handshake.actual(ChannelId.a), 10);
      expect(handshake.actual(ChannelId.b), 5);
      expect(handshake.isGateOpen, isTrue);
      expect(handshake.ackCount, 1);
    });
  });

  group('超时兜底：重发同一个绝对值，绝不前进档位', () {
    test('500ms 未确认 → 换新序列号重发同样的设定值', () {
      handshake.setTarget(ChannelId.a, 50);
      runTick(handshake, 1, epoch);

      now = epoch.add(const Duration(milliseconds: 500));
      final resend = runTick(handshake, 2, now)!.strength!;

      expect(resend.settingA, 10, reason: '仍是第一步的绝对值，没有前进');
      expect(resend.sequence, 2, reason: '换新序列号，避免设备按序列号去重导致永远收不到确认');
      expect(handshake.resendTotal, 1);
      expect(handshake.actual(ChannelId.a), 0, reason: '未确认就不能认为已应用');
    });

    test('连续 4 次重发后进入停摆并停止下发', () {
      handshake.setTarget(ChannelId.a, 50);
      runTick(handshake, 1, epoch);

      var index = 2;
      for (var i = 0; i < 4; i++) {
        now = now.add(const Duration(milliseconds: 500));
        expect(runTick(handshake, index++, now), isNotNull);
      }
      expect(handshake.resendTotal, 4);
      expect(handshake.isStalled, isFalse);

      now = now.add(const Duration(milliseconds: 500));
      expect(runTick(handshake, index++, now), isNull);
      expect(handshake.isStalled, isTrue);
      expect(handshake.stallCount, 1);

      // 停摆后即使再等下去也不再下发
      now = now.add(const Duration(seconds: 5));
      expect(runTick(handshake, index, now), isNull);
    });

    test('超时重发后收到确认即可继续爬升', () {
      handshake.setTarget(ChannelId.a, 20);
      runTick(handshake, 1, epoch);

      now = epoch.add(const Duration(milliseconds: 500));
      final resend = runTick(handshake, 2, now)!.strength!;
      handshake.onB1(B1Message(sequence: resend.sequence, strengthA: resend.settingA, strengthB: 0));

      expect(handshake.isGateOpen, isTrue);
      now = now.add(const Duration(milliseconds: 100));
      final next = runTick(handshake, 3, now)!.strength!;
      expect(next.settingA, 20);
    });

    test('resync 放弃未完成指令并对齐设备实际值', () {
      handshake.setTarget(ChannelId.a, 50);
      runTick(handshake, 1, epoch);
      handshake.onB1(const B1Message(sequence: 0, strengthA: 7, strengthB: 0));
      for (var i = 0; i < 5; i++) {
        now = now.add(const Duration(milliseconds: 500));
        runTick(handshake, i + 2, now);
      }
      expect(handshake.isStalled, isTrue);

      handshake.resync();

      expect(handshake.isStalled, isFalse);
      expect(handshake.desired(ChannelId.a), 7);
      expect(handshake.actual(ChannelId.a), 7);
      expect(runTick(handshake, 20, now), isNull);
    });
  });

  group('B1 对账', () {
    test('设备把指令截断时目标收敛到设备值，而不是继续对抗', () {
      handshake.setTarget(ChannelId.a, 50);
      final directive = runTick(handshake, 1, epoch)!.strength!;
      expect(directive.settingA, 10);

      // 设备软上限只有 4，实际停在 4
      handshake.onB1(B1Message(sequence: directive.sequence, strengthA: 4, strengthB: 0));

      expect(handshake.actual(ChannelId.a), 4);
      expect(handshake.desired(ChannelId.a), 4);
      expect(
        safety.recentEvents.any((e) => e.kind == SafetyEventKind.clamped && e.applied == 4),
        isTrue,
        reason: '设备反向截断必须留下记录，否则用户只会看到「强度不听话」',
      );
    });

    test('设备回报与指令一致时不改动目标', () {
      handshake.setTarget(ChannelId.a, 50);
      final directive = runTick(handshake, 1, epoch)!.strength!;

      handshake.onB1(B1Message(sequence: directive.sequence, strengthA: 10, strengthB: 0));

      expect(handshake.desired(ChannelId.a), 50, reason: '连点累积的意图不能被自己的指令覆盖');
    });

    test('滚轮（seq=0）接管目标：用户的手优先于存储的意图', () {
      handshake.setTarget(ChannelId.a, 20);

      handshake.onB1(const B1Message(sequence: 0, strengthA: 33, strengthB: 0));

      expect(handshake.actual(ChannelId.a), 33);
      expect(handshake.desired(ChannelId.a), 33);
      expect(handshake.isGateOpen, isTrue);
    });

    test('有未完成指令时收到 seq=0 只更新实际值，不抢目标', () {
      handshake.setTarget(ChannelId.a, 20);
      runTick(handshake, 1, epoch);

      handshake.onB1(const B1Message(sequence: 0, strengthA: 5, strengthB: 0));

      expect(handshake.actual(ChannelId.a), 5);
      expect(handshake.desired(ChannelId.a), 20);
      expect(handshake.isGateOpen, isFalse);
    });

    test('实际值被夹到合法区间', () {
      handshake.onB1(const B1Message(sequence: 0, strengthA: 250, strengthB: 0));

      expect(handshake.actual(ChannelId.a), 200);
    });
  });

  group('急停与复位', () {
    test('急停期间不产生强度意图，且清空未完成指令', () {
      handshake.setTarget(ChannelId.a, 50);
      runTick(handshake, 1, epoch);
      expect(handshake.isGateOpen, isFalse);

      safety.emergencyStop(reason: '测试急停');

      expect(runTick(handshake, 2, epoch.add(const Duration(milliseconds: 100))), isNull);
      expect(handshake.isGateOpen, isTrue, reason: '解除急停后不应补发旧指令');
    });

    test('reset 清空目标、实际与门控（重连后必须从 0 开始）', () {
      handshake.setTarget(ChannelId.a, 50);
      runTick(handshake, 1, epoch);
      handshake.onB1(const B1Message(sequence: 0, strengthA: 30, strengthB: 0));

      handshake.reset();

      expect(handshake.desired(ChannelId.a), 0);
      expect(handshake.desired(ChannelId.b), 0);
      expect(handshake.actual(ChannelId.a), 0);
      expect(handshake.isGateOpen, isTrue);
      expect(handshake.isStalled, isFalse);
    });

    test('zeroTargets 只清目标值', () {
      handshake.setTarget(ChannelId.a, 30);
      handshake.zeroTargets();

      expect(handshake.desired(ChannelId.a), 0);
      expect(handshake.desired(ChannelId.b), 0);
    });
  });

  group('与合成器协作', () {
    test('被更高优先级抢占（未调用 onFrameSent）时序列号不浪费、门控不误关', () {
      handshake.setTarget(ChannelId.a, 10);

      // 合成器取了意图，但被安全覆盖抢占了这一帧 —— onFrameSent 不会被调用。
      final peeked = handshake.contribute(1, epoch);
      expect(peeked, isNotNull);
      expect(handshake.isGateOpen, isTrue, reason: '没写出去就不该关门');

      // 下一次真正写出时仍然使用序列号 1。
      final committed = runTick(handshake, 2, epoch)!;
      expect(committed.strength!.sequence, 1);
      expect(handshake.isGateOpen, isFalse);
    });

    test('优先级为 strength，低于安全覆盖与波形', () {
      expect(handshake.priority, B0IntentPriority.strength);
      expect(handshake.priority.rank, greaterThan(B0IntentPriority.wave.rank));
    });
  });

  group('配置变更即时生效', () {
    test('设置页调低上限后，目标与下一次下发在 ≤200ms 内收敛', () {
      handshake.setTarget(ChannelId.a, 50);
      for (var i = 1; i <= 5; i++) {
        final d = runTick(handshake, i, now)!.strength!;
        handshake.onB1(B1Message(sequence: d.sequence, strengthA: d.settingA, strengthB: 0));
        now = now.add(const Duration(milliseconds: 100));
      }
      expect(handshake.actual(ChannelId.a), 50);

      safety.updateConfig(const SafetyConfig(hardMaxStrengthA: 20));

      final downSteps = <int>[];
      for (var i = 6; i <= 9; i++) {
        final intent = runTick(handshake, i, now);
        if (intent == null) break;
        final d = intent.strength!;
        downSteps.add(d.settingA);
        handshake.onB1(B1Message(sequence: d.sequence, strengthA: d.settingA, strengthB: 0));
        now = now.add(const Duration(milliseconds: 100));
      }

      // 一帧收敛到新上限，而不是 40 → 30 → 20 逐帧下坡：
      // 设备当前实际值 50 已高于新上限 20，中间值不允许高于上限
      // （guardFrame 的绝对模式夹紧会把它打回去），且方向向下本就不需要限速。
      expect(downSteps, [20]);
      expect(handshake.desired(ChannelId.a), 20);
    });
  });
}
