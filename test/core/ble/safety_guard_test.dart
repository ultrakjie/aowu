import 'package:dglab/core/ble/safety_config.dart';
import 'package:dglab/core/ble/safety_guard.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/strength_parse_mode.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('有效上限 effectiveCap', () {
    test('设备软上限未知时只用用户配置', () {
      final guard = SafetyGuard(config: const SafetyConfig(hardMaxStrengthA: 40));

      expect(guard.isSoftLimitKnown, isFalse);
      expect(guard.effectiveCap(ChannelId.a), 40);
    });

    test('已知时取「用户配置」与「设备软上限」中更严的一个', () {
      final guard = SafetyGuard(config: const SafetyConfig(hardMaxStrengthA: 80, hardMaxStrengthB: 80));
      guard.recordSoftLimitWritten(a: 30, b: 200);

      expect(guard.effectiveCap(ChannelId.a), 30);
      expect(guard.effectiveCap(ChannelId.b), 80);
    });

    test('断线清空后回到用户配置', () {
      final guard = SafetyGuard(config: const SafetyConfig(hardMaxStrengthA: 80));
      guard.recordSoftLimitWritten(a: 30, b: 30);
      guard.clearSoftLimit();

      expect(guard.isSoftLimitKnown, isFalse);
      expect(guard.effectiveCap(ChannelId.a), 80);
    });
  });

  group('数值夹紧', () {
    test('超过上限被夹紧并记录事件（含原始值与实际值）', () {
      final guard = SafetyGuard(config: const SafetyConfig());

      expect(guard.clampTarget(ChannelId.a, 120), 50);
      expect(guard.clampCount, 1);

      final event = guard.recentEvents.first;
      expect(event.kind, SafetyEventKind.clamped);
      expect(event.channel, ChannelId.a);
      expect(event.requested, 120);
      expect(event.applied, 50);
      expect(event.isAdjusted, isTrue);
    });

    test('负数夹到 0，合法值原样返回且不记录', () {
      final guard = SafetyGuard(config: const SafetyConfig());

      expect(guard.clampTarget(ChannelId.a, -5), 0);
      expect(guard.clampTarget(ChannelId.a, 25), 25);
      expect(guard.clampCount, 1);
    });
  });

  group('速率限制 rampStep', () {
    test('差量在上限内时一步到位', () {
      final guard = SafetyGuard(config: const SafetyConfig());

      expect(guard.rampStep(ChannelId.a, current: 10, target: 20), 20);
      expect(guard.rampStep(ChannelId.a, current: 10, target: 10), 10);
    });

    test('差量超过 10/100ms 时本帧只走 10（双向）', () {
      final guard = SafetyGuard(config: const SafetyConfig());

      expect(guard.rampStep(ChannelId.a, current: 0, target: 50), 10);
      expect(guard.rampStep(ChannelId.a, current: 50, target: 0), 40);
      expect(guard.rampStep(ChannelId.a, current: 30, target: 0), 20);
    });

    test('先夹紧再限速：current 45 → target 200 时到 50 而非 55', () {
      final guard = SafetyGuard(config: const SafetyConfig());

      expect(guard.rampStep(ChannelId.a, current: 45, target: 200), 50);
    });

    test('current 本身越界（高于上限）时一帧收到上限，不逐帧下坡', () {
      final guard = SafetyGuard(config: const SafetyConfig());

      // 设备可能因为软上限被别的方式改动而停在 90，此时必须往 50 收。
      // 收到 50 而不是 80：上限是硬约束，中间值不允许高于上限 ——
      // 否则 guardFrame 的绝对模式夹紧会把它打回 50，「逐帧下坡」根本不会发生。
      // 方向是往下，突变不构成风险；限速要防的是突然变强。
      expect(guard.rampStep(ChannelId.a, current: 90, target: 50), 50);
    });
  });

  group('波形净化 sanitizeWave', () {
    test('全段合法时原样返回，且是同一个实例', () {
      final guard = SafetyGuard();
      final frame = WaveFrame(
        a: ChannelBuffer.uniform(freq: 20, strength: 50),
        b: ChannelBuffer.uniform(freq: 120, strength: 100),
      );

      expect(identical(guard.sanitizeWave(frame), frame), isTrue);
      expect(guard.sanitizeCount, 0);
    });

    test('本来就是静音的通道原样通过（单通道驱动的空通道不是异常）', () {
      final guard = SafetyGuard();
      const muted = WaveFrame.muted;

      expect(identical(guard.sanitizeWave(muted), muted), isTrue);
      expect(guard.recentEvents, isEmpty);
    });

    test('部分段越界 → 整通道规范成静音并记录事件（设备会静默丢整组，必须让人看见）', () {
      final guard = SafetyGuard();
      final a = ChannelBuffer([
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 20, strength: 20),
        const WaveSegment(freq: 20, strength: 30),
        const WaveSegment(freq: 20, strength: 101),
      ]);
      final frame = WaveFrame(a: a, b: ChannelBuffer.uniform(freq: 20, strength: 10));

      final out = guard.sanitizeWave(frame);

      expect(out.a, ChannelBuffer.muted);
      expect(identical(out.b, frame.b), isTrue);
      expect(guard.sanitizeCount, 1);
      expect(guard.recentEvents.first.kind, SafetyEventKind.waveSanitized);
      expect(guard.recentEvents.first.channel, ChannelId.a);
    });

    test('全段作废 → 规范成标准静音字节（行为不变，但字节确定）', () {
      final guard = SafetyGuard();
      final allPadding = ChannelBuffer(List<WaveSegment>.filled(4, WaveSegment.padding));
      final frame = WaveFrame(a: allPadding, b: ChannelBuffer.muted);

      expect(guard.sanitizeWave(frame).a, ChannelBuffer.muted);
      expect(guard.sanitizeCount, 0, reason: '全段作废是合法的「不出力」，不该刷事件');
    });

    test('频率越界同样导致整通道作废', () {
      final guard = SafetyGuard();
      final a = ChannelBuffer([
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 300, strength: 10),
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 20, strength: 10),
      ]);

      expect(guard.sanitizeWave(WaveFrame(a: a, b: ChannelBuffer.muted)).a, ChannelBuffer.muted);
    });
  });

  group('整帧裁决 guardFrame', () {
    test('mode 为 none 时设定值被清零（协议规定其无效，留着只会让日志难读）', () {
      final guard = SafetyGuard();

      final out = guard.guardFrame(const B0Payload(strengthSettingA: 77, strengthSettingB: 88));

      expect(out.strengthSettingA, 0);
      expect(out.strengthSettingB, 0);
      expect(out.modifiesStrength, isFalse);
    });

    test('绝对模式超过上限被夹紧', () {
      final guard = SafetyGuard(config: const SafetyConfig());

      final out = guard.guardFrame(
        const B0Payload(modeA: StrengthParseMode.absolute, strengthSettingA: 200),
      );

      expect(out.strengthSettingA, 50);
      expect(out.modeA, StrengthParseMode.absolute);
    });

    test('相对模式的单帧变化量被限速（协议支持但本应用不用，仍须兜住）', () {
      final guard = SafetyGuard(config: const SafetyConfig());

      final out = guard.guardFrame(
        const B0Payload(modeA: StrengthParseMode.increase, strengthSettingA: 60),
      );

      expect(out.strengthSettingA, 10);
    });

    test('波形越界时在整帧层面被净化', () {
      final guard = SafetyGuard();
      final bad = ChannelBuffer([
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 999, strength: 10),
      ]);

      final out = guard.guardFrame(B0Payload(wave: WaveFrame(a: bad, b: ChannelBuffer.muted)));

      expect(out.wave.a, ChannelBuffer.muted);
    });

    test('无改动时返回原实例（保住同帧去重与 == 过滤）', () {
      final guard = SafetyGuard();
      const payload = B0Payload();

      expect(identical(guard.guardFrame(payload), payload), isTrue);
    });

    test('有改动时不修改入参', () {
      final guard = SafetyGuard(config: const SafetyConfig());
      const payload = B0Payload(modeA: StrengthParseMode.absolute, strengthSettingA: 200);

      final out = guard.guardFrame(payload);

      expect(payload.strengthSettingA, 200);
      expect(out.strengthSettingA, 50);
    });

    test('急停期间无条件返回双通道归零帧 —— 单点保证，不依赖合成器是否正确处理覆盖', () {
      final guard = SafetyGuard(config: const SafetyConfig());
      guard.emergencyStop();

      final legit = guard.guardFrame(
        const B0Payload(
          sequence: 7,
          modeA: StrengthParseMode.absolute,
          modeB: StrengthParseMode.absolute,
          strengthSettingA: 50,
          strengthSettingB: 50,
          wave: WaveFrame(a: ChannelBuffer.muted, b: ChannelBuffer.muted),
        ),
      );

      expect(legit, B0Payload.zeroStrength);
      expect(legit.sequence, 0);
      expect(guard.allowsOutput, isFalse);
    });
  });

  group('AI 强度策略', () {
    test('出厂默认 auto：即使目标 200 也直接放行，不逐次确认', () {
      final guard = SafetyGuard();

      expect(guard.decideStrength(target: 200), StrengthDecision.allow);
      expect(guard.config.aiPolicy, AiStrengthPolicy.auto);
    });

    test('confirmOver 仅当目标超过阈值时要求确认', () {
      final guard = SafetyGuard(
        config: const SafetyConfig(aiPolicy: AiStrengthPolicy.confirmOver, confirmThreshold: 30),
      );

      expect(guard.decideStrength(target: 30), StrengthDecision.allow);
      expect(guard.decideStrength(target: 31), StrengthDecision.requireConfirmation);
    });

    test('confirmAll 每次都要求确认', () {
      final guard = SafetyGuard(config: const SafetyConfig(aiPolicy: AiStrengthPolicy.confirmAll));

      expect(guard.decideStrength(target: 1), StrengthDecision.requireConfirmation);
    });

    test('角色级 inherit 落到全局策略', () {
      final guard = SafetyGuard(config: const SafetyConfig(aiPolicy: AiStrengthPolicy.confirmAll));

      expect(
        guard.decideStrength(target: 1, policyOverride: AiStrengthPolicy.inherit),
        StrengthDecision.requireConfirmation,
      );
    });

    test('急停期间一律拒绝', () {
      final guard = SafetyGuard();
      guard.emergencyStop();

      expect(guard.decideStrength(target: 1), StrengthDecision.deny);
    });

    test('AI 无权修改设备软上限', () {
      expect(SafetyGuard().aiMayModifySoftLimit, isFalse);
      expect(
        SafetyGuard(config: const SafetyConfig(allowAiModifySoftLimit: true)).aiMayModifySoftLimit,
        isTrue,
      );
    });
  });

  group('会话超时', () {
    test('超过上限自动急停并结束会话', () {
      var now = DateTime(2026, 9, 23, 12);
      final guard = SafetyGuard(
        config: const SafetyConfig(maxSessionDuration: Duration(seconds: 5)),
        clock: () => now,
      );

      guard.beginSession();
      expect(guard.isSessionActive, isTrue);

      now = now.add(const Duration(seconds: 4));
      expect(guard.tickSession(now), isFalse);
      expect(guard.isEmergencyStopped, isFalse);

      now = now.add(const Duration(seconds: 1));
      expect(guard.tickSession(now), isTrue);
      expect(guard.isEmergencyStopped, isTrue);
      expect(guard.isSessionActive, isFalse);
      expect(guard.recentEvents.any((e) => e.kind == SafetyEventKind.sessionExpired), isTrue);
    });

    test('未开始会话时不会触发', () {
      var now = DateTime(2026, 9, 23, 12);
      final guard = SafetyGuard(clock: () => now);

      now = now.add(const Duration(minutes: 5));
      expect(guard.tickSession(now), isFalse);
      expect(guard.isEmergencyStopped, isFalse);
    });

    test('endSession 后不再计时', () {
      var now = DateTime(2026, 9, 23, 12);
      final guard = SafetyGuard(
        config: const SafetyConfig(maxSessionDuration: Duration(seconds: 5)),
        clock: () => now,
      );

      guard.beginSession();
      guard.endSession();
      now = now.add(const Duration(minutes: 5));

      expect(guard.tickSession(now), isFalse);
    });

    test('sessionElapsed 反映已过时间', () {
      var now = DateTime(2026, 9, 23, 12);
      final guard = SafetyGuard(clock: () => now);
      guard.beginSession();

      now = now.add(const Duration(seconds: 3));

      expect(guard.sessionElapsed, const Duration(seconds: 3));
    });
  });

  // 2026-11 长时输出：会话从「绝对 30s 闸门」改为「可续期租约 + 总时长天花板」。
  // 这一组是那次改动的安全回归 —— 放松的只是「单次授权」，不是「会不会停」。
  group('会话租约（长时输出）', () {
    test('beginSession(holdFor) 按申请授予，并在总上限内不压缩', () {
      final now = DateTime(2026, 11, 27, 12);
      final guard = SafetyGuard(
        config: const SafetyConfig(
          maxSessionDuration: Duration(seconds: 30),
          maxSessionTotalDuration: Duration(minutes: 10),
        ),
        clock: () => now,
      );

      final grant = guard.beginSession(holdFor: const Duration(minutes: 5));

      expect(grant.isOk, isTrue);
      expect(grant.granted, const Duration(minutes: 5));
      expect(grant.capped, isFalse);
      expect(guard.sessionExpiresAt, now.add(const Duration(minutes: 5)));
      expect(guard.sessionRemaining, const Duration(minutes: 5));
    });

    test('申请超过总时长天花板时被压缩，并标记 capped', () {
      final now = DateTime(2026, 11, 27, 12);
      final guard = SafetyGuard(
        config: const SafetyConfig(maxSessionTotalDuration: Duration(minutes: 10)),
        clock: () => now,
      );

      final grant = guard.beginSession(holdFor: const Duration(minutes: 30));

      expect(grant.granted, const Duration(minutes: 10), reason: '天花板是硬约束');
      expect(grant.capped, isTrue);
    });

    test('续期把到期时刻往后推，到期之后才急停', () {
      var now = DateTime(2026, 11, 27, 12);
      final guard = SafetyGuard(
        config: const SafetyConfig(
          maxSessionDuration: Duration(seconds: 5),
          maxSessionTotalDuration: Duration(minutes: 10),
        ),
        clock: () => now,
      );

      guard.beginSession(); // 默认租约 5s
      now = now.add(const Duration(seconds: 4));
      final renewed = guard.renewSession(request: const Duration(seconds: 5));

      expect(renewed.isOk, isTrue);
      expect(renewed.granted, const Duration(seconds: 5));
      expect(renewed.expiresAt, now.add(const Duration(seconds: 5)), reason: '从当前时刻重新买，不是叠加');

      now = now.add(const Duration(milliseconds: 4900));
      expect(guard.tickSession(now), isFalse, reason: '续期后尚未到期');

      now = now.add(const Duration(milliseconds: 200));
      expect(guard.tickSession(now), isTrue, reason: '新租约到期仍会急停');
      expect(guard.isEmergencyStopped, isTrue);
    });

    test('总时长用尽后拒绝续期，但到点仍然急停', () {
      var now = DateTime(2026, 11, 27, 12);
      // ⚠️ 天花板下限是 1 分钟（[SafetyConfig.minSessionTotalDuration]），
      // 传更小的值会被 sanitized 回落成默认 60 分钟 —— 想测秒级必须用 1 分钟。
      final guard = SafetyGuard(
        config: const SafetyConfig(
          maxSessionDuration: Duration(seconds: 10),
          maxSessionTotalDuration: Duration(minutes: 1),
        ),
        clock: () => now,
      );

      guard.beginSession(); // 租约 10s
      now = now.add(const Duration(seconds: 30));
      expect(guard.renewSession(request: const Duration(seconds: 20)).isOk, isTrue);

      now = now.add(const Duration(seconds: 25)); // 已用 55s，余量 5s
      final capped = guard.renewSession(request: const Duration(seconds: 20));

      expect(capped.granted, const Duration(seconds: 5), reason: '只批剩余额度');
      expect(capped.capped, isTrue);

      now = now.add(const Duration(seconds: 5)); // 正好 60s
      expect(guard.tickSession(now), isTrue, reason: '天花板到点必须归零');
      expect(guard.isEmergencyStopped, isTrue);
    });

    test('已达天花板时 renewSession 返回拒绝原因', () {
      var now = DateTime(2026, 11, 27, 12);
      final guard = SafetyGuard(
        config: const SafetyConfig(
          maxSessionDuration: Duration(seconds: 5),
          maxSessionTotalDuration: Duration(minutes: 1),
        ),
        clock: () => now,
      );

      guard.beginSession();
      now = now.add(const Duration(seconds: 61));

      final denied = guard.renewSession();

      expect(denied.isOk, isFalse);
      expect(denied.reason, contains('上限'));
    });

    test('换波形（再次 beginSession）不重置总时长起点，无法绕过天花板', () {
      var now = DateTime(2026, 11, 27, 12);
      final guard = SafetyGuard(
        config: const SafetyConfig(
          maxSessionDuration: Duration(seconds: 10),
          maxSessionTotalDuration: Duration(minutes: 1),
        ),
        clock: () => now,
      );

      guard.beginSession(); // started = t0
      now = now.add(const Duration(seconds: 40));
      final second = guard.beginSession(holdFor: const Duration(seconds: 30));

      expect(second.granted, const Duration(seconds: 20), reason: '只剩 20s 余量，不能因为换波形就重置');
      expect(second.capped, isTrue);

      now = now.add(const Duration(seconds: 20));
      expect(guard.tickSession(now), isTrue, reason: '总计 60s 到点，与换了几条波形无关');
    });

    test('没有会话时续期被拒（不能凭空开启输出）', () {
      final guard = SafetyGuard();
      final denied = guard.renewSession();
      expect(denied.isOk, isFalse);
      expect(denied.reason, contains('没有进行中'));
      expect(guard.isSessionActive, isFalse);
    });

    test('急停清空租约：解除后不会残留「仍有授权」的假象', () {
      final now = DateTime(2026, 11, 27, 12);
      final guard = SafetyGuard(clock: () => now);
      guard.beginSession(holdFor: const Duration(minutes: 5));

      guard.emergencyStop();

      expect(guard.isSessionActive, isFalse);
      expect(guard.sessionRemaining, Duration.zero);
      expect(guard.sessionCapacity, guard.sessionTotalLimit, reason: '急停后额度归零重算');
    });

    test('sessionCapacity 随消耗递减', () {
      var now = DateTime(2026, 11, 27, 12);
      final guard = SafetyGuard(
        config: const SafetyConfig(maxSessionTotalDuration: Duration(minutes: 10)),
        clock: () => now,
      );

      guard.beginSession(holdFor: const Duration(minutes: 2));
      now = now.add(const Duration(minutes: 3));

      expect(guard.sessionCapacity, const Duration(minutes: 7));
    });
  });

  group('紧急停止', () {
    test('置位与解除都会通知状态监听者（UI 靠它刷新）', () {
      final guard = SafetyGuard();
      var count = 0;
      void listener() => count++;

      guard.addStateListener(listener);

      guard.emergencyStop();
      expect(count, 1, reason: '置位要通知');

      guard.clearEmergencyStop();
      expect(count, 2, reason: '解除也要通知 —— 否则界面会一直停在「已急停」');

      guard.removeStateListener(listener);
      guard.emergencyStop();
      expect(count, 2, reason: '移除后不再通知');
    });

    test('解除急停记录 emergencyCleared 事件（可审计）', () {
      final guard = SafetyGuard();
      guard.emergencyStop(reason: '测试');
      guard.clearEmergencyStop();

      expect(
        guard.recentEvents.map((e) => e.kind),
        contains(SafetyEventKind.emergencyCleared),
      );
    });

    test('幂等：重复调用只记录一次、只通知一次', () {
      final guard = SafetyGuard();
      final notified = <SafetyEvent>[];
      guard.addEmergencyListener(notified.add);

      guard.emergencyStop(reason: '第一次');
      guard.emergencyStop(reason: '第二次');

      expect(notified.length, 1);
      expect(guard.recentEvents.where((e) => e.kind == SafetyEventKind.emergencyStop).length, 1);
      expect(guard.emergencyCount, 1);
      expect(guard.allowsOutput, isFalse);
    });

    test('监听者收到事件后可以移除', () {
      final guard = SafetyGuard();
      final notified = <SafetyEvent>[];
      void listener(SafetyEvent event) => notified.add(event);

      guard.addEmergencyListener(listener);
      guard.addEmergencyListener(listener); // 重复添加只生效一次
      guard.emergencyStop();
      expect(notified.length, 1);

      guard.removeEmergencyListener(listener);
      guard.clearEmergencyStop();
      guard.emergencyStop();
      expect(notified.length, 1, reason: '移除后不再收到');
    });

    test('clearEmergencyStop 恢复放行且不回到急停前的强度（由调用方负责归零）', () {
      final guard = SafetyGuard();
      guard.emergencyStop();
      guard.clearEmergencyStop();

      expect(guard.allowsOutput, isTrue);
      expect(guard.isEmergencyStopped, isFalse);
      expect(guard.guardFrame(const B0Payload()).modifiesStrength, isFalse);
    });

    test('未处于急停时 clearEmergencyStop 是空操作', () {
      final guard = SafetyGuard();
      guard.clearEmergencyStop();

      expect(guard.isEmergencyStopped, isFalse);
    });
  });

  group('事件节流', () {
    test('同类同通道事件在窗口内只记录一条', () {
      var now = DateTime(2026, 9, 23, 12);
      final guard = SafetyGuard(clock: () => now);

      guard.clampTarget(ChannelId.a, 100);
      expect(guard.recentEvents.length, 1);

      now = now.add(const Duration(milliseconds: 300));
      guard.clampTarget(ChannelId.a, 100);
      expect(guard.recentEvents.length, 1, reason: '300ms 内被节流');

      now = now.add(const Duration(milliseconds: 800));
      guard.clampTarget(ChannelId.a, 100);
      expect(guard.recentEvents.length, 2);
    });

    test('不同通道各自独立节流', () {
      final guard = SafetyGuard();

      guard.clampTarget(ChannelId.a, 100);
      guard.clampTarget(ChannelId.b, 100);

      expect(guard.recentEvents.length, 2);
    });

    test('不同种类的事件互不影响节流', () {
      final guard = SafetyGuard();
      final bad = ChannelBuffer([
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 999, strength: 10),
      ]);

      guard.clampTarget(ChannelId.a, 100);
      guard.sanitizeWave(WaveFrame(a: bad, b: ChannelBuffer.muted));

      expect(guard.recentEvents.length, 2);
    });

    test('事件环形缓冲不超过容量', () {
      final guard = SafetyGuard(maxEvents: 3);
      for (final channel in [ChannelId.a, ChannelId.b]) {
        for (var i = 0; i < 5; i++) {
          guard.reportDeviceOverride(channel: channel, commanded: 50, reported: 10 + i);
        }
      }
      // 会被节流压缩，这里只验证上限本身。
      expect(guard.recentEvents.length, lessThanOrEqualTo(3));
    });
  });

  group('配置更新', () {
    test('传入脏配置会被净化后生效', () {
      final guard = SafetyGuard();
      guard.updateConfig(const SafetyConfig(hardMaxStrengthA: 999, maxSessionDuration: Duration.zero));

      expect(guard.config.hardMaxStrengthA, 50);
      expect(guard.config.maxSessionDuration, SafetyConfig.defaultMaxSessionDuration);
    });

    test('调低上限后 effectiveCap 立即收紧', () {
      final guard = SafetyGuard(config: const SafetyConfig(hardMaxStrengthA: 100));
      expect(guard.effectiveCap(ChannelId.a), 100);

      guard.updateConfig(const SafetyConfig(hardMaxStrengthA: 30));

      expect(guard.effectiveCap(ChannelId.a), 30);
      expect(guard.clampTarget(ChannelId.a, 100), 30);
    });

    test('相同配置不重复触发更新', () {
      final guard = SafetyGuard();
      final before = guard.config;
      guard.updateConfig(const SafetyConfig());

      expect(identical(guard.config, before), isTrue);
    });
  });

  test('resetCounters 归零统计', () {
    final guard = SafetyGuard();
    guard.clampTarget(ChannelId.a, 100);
    guard.emergencyStop();

    guard.resetCounters();

    expect(guard.clampCount, 0);
    expect(guard.sanitizeCount, 0);
    expect(guard.emergencyCount, 0);
  });
}
