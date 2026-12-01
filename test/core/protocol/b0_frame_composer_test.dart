import 'package:dglab/core/protocol/b0_frame_composer.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/strength_parse_mode.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:flutter_test/flutter_test.dart';

/// 可编程的假意图源。
class _FakeSource implements B0IntentSource {
  _FakeSource(this.priority, {this.intentBuilder});

  @override
  final B0IntentPriority priority;

  B0Intent? Function(int tickIndex, DateTime at)? intentBuilder;

  /// 记录「意图被真正写进帧」的 tick。
  final List<int> sentTicks = <int>[];

  int contributeCalls = 0;

  @override
  B0Intent? contribute(int tickIndex, DateTime at) {
    contributeCalls += 1;
    return intentBuilder?.call(tickIndex, at);
  }

  @override
  void onFrameSent(int tickIndex) => sentTicks.add(tickIndex);
}

void main() {
  final t0 = DateTime(2026, 9, 23, 12);
  DateTime at(int ms) => t0.add(Duration(milliseconds: ms));

  final waveA = WaveFrame(
    a: ChannelBuffer.uniform(freq: 20, strength: 60),
    b: ChannelBuffer.muted,
  );
  final waveB = WaveFrame(
    a: ChannelBuffer.uniform(freq: 80, strength: 30),
    b: ChannelBuffer.muted,
  );

  group('空闲与保活', () {
    test('首次合成就发出一条安全空帧（不改强度 + 双通道静音）', () {
      final composer = B0FrameComposer();
      final payload = composer.compose(0, t0);

      expect(payload, isNotNull);
      expect(payload!.wave, WaveFrame.muted);
      expect(payload.modifiesStrength, isFalse);
      expect(payload.sequence, 0);
    });

    test('空闲未超过 keepAliveAfter 时不发帧', () {
      final composer = B0FrameComposer();
      composer.compose(0, t0);

      expect(composer.compose(1, at(100)), isNull);
      expect(composer.compose(2, at(2900)), isNull);
    });

    test('空闲超过 keepAliveAfter 后发出保活帧', () {
      final composer = B0FrameComposer(keepAliveAfter: const Duration(seconds: 3));
      composer.compose(0, t0);

      final keepAlive = composer.compose(1, at(3000));
      expect(keepAlive, isNotNull);
      expect(keepAlive!.wave, WaveFrame.muted);
      expect(composer.framesSent, 2);
    });

    test('保活逻辑在最后一个意图消失后继续生效（波形放完不会断连）', () {
      final composer = B0FrameComposer(keepAliveAfter: const Duration(seconds: 1));
      final source = _FakeSource(B0IntentPriority.wave, intentBuilder: (tick, _) => tick <= 2 ? B0Intent(wave: waveA) : null);
      composer.register(source);

      expect(composer.compose(1, at(0))!.wave, waveA);
      expect(composer.compose(2, at(100))!.wave, waveA);
      expect(composer.compose(3, at(200)), isNull, reason: '意图消失且未到保活间隔');

      expect(composer.compose(4, at(1200)), isNotNull, reason: '超过保活间隔后应继续发帧');
    });
  });

  group('多意图合成', () {
    test('波形与强度来自不同来源时被合并进同一帧', () {
      final composer = B0FrameComposer();
      final waveSource = _FakeSource(B0IntentPriority.wave, intentBuilder: (_, _) => B0Intent(wave: waveA));
      final strengthSource = _FakeSource(
        B0IntentPriority.strength,
        intentBuilder: (_, _) => const B0Intent(
          strength: StrengthDirective(sequence: 3, modeA: StrengthParseMode.increase, settingA: 5),
        ),
      );
      composer.register(waveSource);
      composer.register(strengthSource);

      final payload = composer.compose(1, t0)!;

      expect(payload.wave, waveA);
      expect(payload.sequence, 3);
      expect(payload.modeA, StrengthParseMode.increase);
      expect(payload.modeB, StrengthParseMode.none);
      expect(payload.strengthSettingA, 5);
      expect(payload.strengthSettingB, 0);
      expect(composer.framesSent, 1, reason: '一个 tick 只写一条 B0');
      expect(waveSource.sentTicks, [1]);
      expect(strengthSource.sentTicks, [1]);
    });

    test('两个来源争夺同一字段时高优先级胜出', () {
      final composer = B0FrameComposer();
      final high = _FakeSource(B0IntentPriority.wave, intentBuilder: (_, _) => B0Intent(wave: waveA));
      final low = _FakeSource(B0IntentPriority.strength, intentBuilder: (_, _) => B0Intent(wave: waveB));
      composer.register(low);
      composer.register(high);

      final payload = composer.compose(1, t0)!;

      expect(payload.wave, waveA);
      expect(high.sentTicks, [1]);
      expect(low.sentTicks, isEmpty, reason: '贡献未被采用的来源不应推进自身状态');
    });

    test('仅有 no-op 强度指令且无波形时不算有效意图', () {
      final composer = B0FrameComposer();
      final source = _FakeSource(
        B0IntentPriority.strength,
        intentBuilder: (_, _) => const B0Intent(strength: StrengthDirective.none),
      );
      composer.register(source);

      composer.compose(0, t0);
      expect(composer.compose(1, at(100)), isNull, reason: '不该为空闲的 no-op 白写帧');
      expect(source.sentTicks, isEmpty);
    });

    test('有波形在放时，no-op 强度指令被过滤器丢弃（结果帧完全等价）', () {
      final composer = B0FrameComposer();
      final waveSource = _FakeSource(B0IntentPriority.wave, intentBuilder: (_, _) => B0Intent(wave: waveA));
      final strengthSource = _FakeSource(
        B0IntentPriority.strength,
        intentBuilder: (_, _) => const B0Intent(strength: StrengthDirective.none),
      );
      composer.register(waveSource);
      composer.register(strengthSource);

      final payload = composer.compose(1, t0)!;
      expect(payload.wave, waveA);
      expect(payload.modifiesStrength, isFalse);
      // no-op 指令与「不提供强度指令」的编码结果完全相同（seq=0, mode=0b0000, 设定值 0），
      // 因此它被丢弃，对应来源也就不会被通知 onFrameSent。
      expect(strengthSource.sentTicks, isEmpty);
      expect(CoyoteFrameCodec.encodeB0(payload)[1], 0);
    });

    test('只改强度不带波形时，波形字段为静音', () {
      final composer = B0FrameComposer();
      composer.register(
        _FakeSource(
          B0IntentPriority.strength,
          intentBuilder: (_, _) => const B0Intent(
            strength: StrengthDirective(sequence: 1, modeA: StrengthParseMode.absolute, settingA: 40),
          ),
        ),
      );

      final payload = composer.compose(1, t0)!;
      expect(payload.strengthSettingA, 40);
      expect(payload.wave, WaveFrame.muted, reason: '没有波形来源时不应输出波形');
    });
  });

  group('安全覆盖（紧急停止）', () {
    test('override 独占整帧并忽略所有其他意图', () {
      final composer = B0FrameComposer();
      final waveSource = _FakeSource(B0IntentPriority.wave, intentBuilder: (_, _) => B0Intent(wave: waveA));
      composer.register(waveSource);

      composer.requestOverride(B0Payload.zeroStrength, ticks: 2);

      final first = composer.compose(1, t0)!;
      expect(first.modeA, StrengthParseMode.absolute);
      expect(first.modeB, StrengthParseMode.absolute);
      expect(first.strengthSettingA, 0);
      expect(first.wave, WaveFrame.muted);
      expect(waveSource.sentTicks, isEmpty, reason: '被覆盖时波形位置绝不能前进');

      final second = composer.compose(2, at(100))!;
      expect(second.modeA, StrengthParseMode.absolute);

      final third = composer.compose(3, at(200))!;
      expect(third.modeA, StrengthParseMode.none, reason: '覆盖窗口结束后应恢复常规合成');
      expect(third.wave, waveA);
      expect(waveSource.sentTicks, [3]);
    });

    test('cancelOverride 立即撤销覆盖', () {
      final composer = B0FrameComposer();
      final waveSource = _FakeSource(B0IntentPriority.wave, intentBuilder: (_, _) => B0Intent(wave: waveA));
      composer.register(waveSource);

      composer.requestOverride(B0Payload.zeroStrength, ticks: 5);
      expect(composer.compose(1, t0)!.modeA, StrengthParseMode.absolute);

      composer.cancelOverride();
      final resumed = composer.compose(2, at(100))!;
      expect(resumed.modeA, StrengthParseMode.none, reason: '撤销后不应再强制归零');
      expect(resumed.wave, waveA, reason: '常规合成立即恢复');
    });

    test('ticks 参数小于 1 时至少覆盖一个 tick', () {
      final composer = B0FrameComposer();
      final waveSource = _FakeSource(B0IntentPriority.wave, intentBuilder: (_, _) => B0Intent(wave: waveA));
      composer.register(waveSource);

      composer.requestOverride(B0Payload.zeroStrength, ticks: 0);
      expect(composer.compose(1, t0)!.modeA, StrengthParseMode.absolute);
      expect(composer.compose(2, at(100))!.modeA, StrengthParseMode.none);
    });

    test('覆盖窗口结束后若无任何意图则不写帧（设备保持上一次的归零状态）', () {
      final composer = B0FrameComposer();
      composer.requestOverride(B0Payload.zeroStrength, ticks: 1);
      expect(composer.compose(1, t0)!.modeA, StrengthParseMode.absolute);

      // 没有任何来源 → 不是「恢复一帧」，而是干脆不写。
      // 这是安全的：设备上仍保留上一次收到的 B0（强度 0 + 静音波形）。
      // 补发一条 mode=none 的空帧对设备毫无作用，只是白白占用 BLE 带宽。
      expect(composer.compose(2, at(100)), isNull);
      expect(composer.framesSent, 1);
    });
  });

  group('状态推进与预览', () {
    test('previewCompose 不消耗状态、不推进播放位置', () {
      final composer = B0FrameComposer();
      final source = _FakeSource(B0IntentPriority.wave, intentBuilder: (_, _) => B0Intent(wave: waveA));
      composer.register(source);

      final preview = composer.previewCompose(1, t0);
      expect(preview, isNotNull);
      expect(preview!.wave, waveA);
      expect(composer.framesSent, 0);
      expect(composer.lastWriteAt, isNull);
      expect(source.sentTicks, isEmpty);

      // 真正合成时仍然拿到同一帧，且此时才推进状态
      expect(composer.compose(1, t0)!.wave, waveA);
      expect(composer.framesSent, 1);
      expect(source.sentTicks, [1]);
    });

    test('previewCompose 同样遵守覆盖优先级', () {
      final composer = B0FrameComposer();
      composer.requestOverride(B0Payload.zeroStrength, ticks: 3);
      expect(composer.previewCompose(1, t0)!.modeA, StrengthParseMode.absolute);
      expect(composer.compose(1, t0)!.modeA, StrengthParseMode.absolute, reason: '预览不应消耗覆盖次数');
    });

    test('framesSent 与 lastWriteAt 正确累计', () {
      // keepAliveAfter 置零 → 每个 tick 都会写帧，便于统计
      final composer = B0FrameComposer(keepAliveAfter: Duration.zero);
      composer.compose(1, t0);
      composer.compose(2, at(100));
      composer.compose(3, at(200));

      expect(composer.framesSent, 3);
      expect(composer.lastWriteAt, at(200));
    });

    test('reset 清空统计与覆盖状态（断线重连场景）', () {
      final composer = B0FrameComposer();
      composer.requestOverride(B0Payload.zeroStrength, ticks: 5);
      composer.compose(1, t0);

      composer.reset();

      expect(composer.framesSent, 0);
      expect(composer.lastWriteAt, isNull);
      expect(composer.compose(2, at(100))!.modeA, StrengthParseMode.none);
    });
  });

  group('来源注册管理', () {
    test('重复注册同一来源不会产生双份贡献', () {
      final composer = B0FrameComposer();
      final source = _FakeSource(B0IntentPriority.wave, intentBuilder: (_, _) => B0Intent(wave: waveA));
      composer.register(source);
      composer.register(source);

      expect(composer.sources.length, 1);
      composer.compose(1, t0);
      expect(source.contributeCalls, 1);
      expect(source.sentTicks, [1], reason: '重复注册不应导致 onFrameSent 被调用两次');
    });

    test('unregister 后不再参与合成', () {
      final composer = B0FrameComposer();
      final source = _FakeSource(B0IntentPriority.wave, intentBuilder: (_, _) => B0Intent(wave: waveA));
      composer.register(source);
      composer.compose(1, t0);

      composer.unregister(source);
      expect(composer.compose(2, at(100)), isNull);
      expect(composer.sources, isEmpty);
    });

    test('unregisterAll 清空全部来源', () {
      final composer = B0FrameComposer();
      composer.register(_FakeSource(B0IntentPriority.wave));
      composer.register(_FakeSource(B0IntentPriority.strength));
      composer.unregisterAll();
      expect(composer.sources, isEmpty);
    });
  });

  group('与编码器联通', () {
    test('合成结果可直接编码为 20 字节 B0 帧', () {
      final composer = B0FrameComposer();
      composer.register(
        _FakeSource(
          B0IntentPriority.wave,
          intentBuilder: (_, _) => B0Intent(wave: WaveFrame(a: ChannelBuffer.uniform(freq: 10, strength: 50), b: ChannelBuffer.muted)),
        ),
      );

      final frame = CoyoteFrameCodec.encodeB0(composer.compose(1, t0)!);
      expect(frame.length, 20);
      expect(frame[0], 0xB0);
      expect(CoyoteFrameCodec.decodeChannelBuffer(frame, ChannelId.a).peakStrength, 50);
      expect(CoyoteFrameCodec.decodeChannelBuffer(frame, ChannelId.b).isSilenced, isTrue);
    });
  });
}
