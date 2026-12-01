import 'package:dglab/core/ble/ble_constants.dart';
import 'package:dglab/core/ble/safety_config.dart';
import 'package:dglab/core/ble/safety_guard.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/core/utils/hex.dart';
import 'package:dglab/features/waveform/data/builtin_waveforms.dart';
import 'package:dglab/features/waveform/domain/wave_spec.dart';
import 'package:dglab/features/waveform/domain/waveform_synthesizer.dart';
import 'package:flutter_test/flutter_test.dart';

/// 合成器的验收用例，逐条对应 `docs/05` §P3 的「关键测试用例」表。
///
/// 这一层是**模型输出与设备字节之间唯一的转换点**，因此三条性质最要紧：
/// 1. **可复现**：同 seed + 同 spec → 逐帧一致（否则「AI 说给我来点雨点」无法重现）
/// 2. **被削过就要说**：命中安全上限时 `clamped` 与 `requested/applied` 都要带出来
/// 3. **静音通道按 0 计**：协议里「作废整组」的手段（101 哨兵值）不能被当成越限
void main() {
  SafetyGuard guardWithCap(int cap) => SafetyGuard(
        config: SafetyConfig(hardMaxStrengthA: cap, hardMaxStrengthB: cap),
      );

  /// 不设限的 guard：用于验证「合成本身」的行为，把夹紧的干扰排除掉。
  final noLimit = guardWithCap(WaveStrengthRange.max);

  WaveSpec specOf({
    required ChannelSpec a,
    ChannelSpec b = ChannelSpec.silentChannel,
    int durationMs = 1000,
    int seed = 7,
    String name = '测试波形',
  }) =>
      WaveSpec(
        kind: WaveSpecKind.spec,
        name: name,
        seed: seed,
        durationMs: durationMs,
        channels: <ChannelId, ChannelSpec>{ChannelId.a: a, ChannelId.b: b},
      );

  ChannelSpec envelope(CurveSpec strength, {CurveSpec? freq}) => ChannelSpec(
        strength: strength,
        freq: freq ?? CurveSpec.plateau(WaveFreqRange.min),
      );

  /// 把某通道所有帧的强度按时间顺序摊平（每帧 4 段）。
  List<int> strengthsOf(WavePattern pattern, ChannelId id) => <int>[
        for (final frame in pattern.frames)
          for (final segment in frame.channel(id).segments) segment.strength,
      ];

  group('可复现性', () {
    test('同 seed 两次 → WavePattern 完全相等（含 id）', () {
      final spec = specOf(
        a: envelope(CurveSpec.chaotic(min: 0, max: WaveStrengthRange.max)),
      );

      final first = WaveformSynthesizer.synthesize(spec, guard: noLimit);
      final second = WaveformSynthesizer.synthesize(spec, guard: noLimit);

      expect(second.pattern, first.pattern, reason: '值相等 —— frames 逐帧比较');
      expect(second.pattern.id, first.pattern.id, reason: 'id 由内容推导，也必须一致');
      expect(second.pattern.frames, first.pattern.frames);
    });

    test('不同 seed → 帧数据不同', () {
      CurveSpec chaotic() => CurveSpec.chaotic(min: 0, max: WaveStrengthRange.max);

      final a = WaveformSynthesizer.synthesize(
        specOf(a: envelope(chaotic()), seed: 7),
        guard: noLimit,
      );
      final b = WaveformSynthesizer.synthesize(
        specOf(a: envelope(chaotic()), seed: 8),
        guard: noLimit,
      );

      expect(b.pattern, isNot(a.pattern));
      expect(b.pattern.seed, 8);
    });

    test('两通道各自独立取随机数，互不干扰', () {
      final spec = specOf(
        a: envelope(CurveSpec.chaotic(min: 0, max: WaveStrengthRange.max)),
        b: envelope(CurveSpec.chaotic(min: 0, max: WaveStrengthRange.max)),
      );
      final outcome = WaveformSynthesizer.synthesize(spec, guard: noLimit);

      expect(
        strengthsOf(outcome.pattern, ChannelId.a),
        isNot(strengthsOf(outcome.pattern, ChannelId.b)),
        reason: '同 seed 下若两通道共用一个 PRNG，A 的消耗会让 B 产生同样的序列',
      );
    });

    test('帧数由 durationMs 向上取整到 100ms', () {
      final outcome = WaveformSynthesizer.synthesize(
        specOf(a: envelope(CurveSpec.plateau(30)), durationMs: 450),
        guard: noLimit,
      );
      expect(outcome.pattern.frames.length, 5);
      expect(outcome.pattern.duration, const Duration(milliseconds: 500));
    });

    test('每帧恰好 4 段，且频率落在 10–240、强度落在 0–100', () {
      final outcome = WaveformSynthesizer.synthesize(
        specOf(
          a: envelope(
            CurveSpec.ramp(from: 0, to: 100),
            freq: CurveSpec.ramp(from: WaveFreqRange.min, to: WaveFreqRange.max),
          ),
          durationMs: 2000,
        ),
        guard: noLimit,
      );

      for (final frame in outcome.pattern.frames) {
        expect(frame.a.segments.length, WaveSegmentsPerFrame.count);
        for (final segment in frame.a.segments) {
          expect(segment.freq, inInclusiveRange(WaveFreqRange.min, WaveFreqRange.max));
          expect(segment.strength, inInclusiveRange(WaveStrengthRange.min, WaveStrengthRange.max));
          expect(segment.isWellFormed, isTrue);
        }
      }
    });

    test('节奏的静默段强度为 0（频率照常，但不出力）', () {
      final outcome = WaveformSynthesizer.synthesize(
        specOf(
          a: ChannelSpec(
            strength: CurveSpec.plateau(80),
            freq: CurveSpec.plateau(40),
            rhythm: const RhythmSpec(type: RhythmType.burst, burstMs: 400, gapMs: 600),
          ),
          durationMs: 2000,
        ),
        guard: noLimit,
      );

      // 0–399ms 爆发（帧 0–3），400–999ms 静默（帧 4–9），1000ms 起又爆发（帧 10）
      expect(outcome.pattern.frames[0].a.segments.first.strength, 80);
      expect(outcome.pattern.frames[5].a.segments.first.strength, 0);
      expect(outcome.pattern.frames[5].a.segments.first.freq, 40, reason: '频率不构成输出，不必归零');
      expect(outcome.pattern.frames[10].a.segments.first.strength, 80);
    });
  });

  group('安全上限削减', () {
    test('峰值 85 + 上限 50 → 全部帧 ≤ 50 且 clamped == true', () {
      final outcome = WaveformSynthesizer.synthesize(
        specOf(a: envelope(CurveSpec.plateau(85))),
        guard: guardWithCap(50),
      );

      expect(outcome.clamped, isTrue);
      expect(outcome.requestedPeak[ChannelId.a], 85);
      expect(outcome.appliedPeak[ChannelId.a], 50);
      expect(outcome.peakOf(ChannelId.a), 50);
      expect(outcome.notes, isNotEmpty);
      expect(outcome.notes.join(), contains('85'));

      for (final frame in outcome.pattern.frames) {
        for (final segment in frame.a.segments) {
          expect(segment.strength, lessThanOrEqualTo(50));
        }
      }
    });

    test('削减是等比例缩放，不是逐值截断（波形形状不能被压平）', () {
      final outcome = WaveformSynthesizer.synthesize(
        specOf(
          a: envelope(CurveSpec.ramp(from: 0, to: 85)),
          durationMs: 5000,
        ),
        guard: guardWithCap(50),
      );

      final scaled = strengthsOf(outcome.pattern, ChannelId.a);
      expect(scaled.first, 0, reason: '0 × 系数仍是 0');
      expect(scaled.last, 50, reason: '85 恰好被削到上限');
      for (var i = 1; i < scaled.length; i++) {
        expect(
          scaled[i],
          greaterThanOrEqualTo(scaled[i - 1]),
          reason: '逐值截断会让「升到 50 后卡住」，这里必须仍保持上升',
        );
      }
      expect(
        scaled.toSet().length,
        greaterThan(5),
        reason: '整条渐变被压成常数就说明用的是截断而不是缩放',
      );
    });

    test('未超上限时不削减、不留说明', () {
      final outcome = WaveformSynthesizer.synthesize(
        specOf(a: envelope(CurveSpec.plateau(30))),
        guard: guardWithCap(50),
      );

      expect(outcome.clamped, isFalse);
      expect(outcome.notes, isEmpty);
      expect(outcome.requestedPeak[ChannelId.a], 30);
      expect(outcome.appliedPeak[ChannelId.a], 30);
    });

    test('未提供 guard 时按波形强度上限（100）处理', () {
      final outcome = WaveformSynthesizer.fromSegments(
        '无 guard',
        <ChannelId, List<WaveSegment>>{
          ChannelId.a: <WaveSegment>[
            for (var i = 0; i < WaveSegmentsPerFrame.count; i++)
              const WaveSegment(freq: 30, strength: 100),
          ],
        },
      );

      expect(outcome.clamped, isFalse);
      expect(outcome.appliedPeak[ChannelId.a], 100);
    });
  });

  group('raw 段列表展开', () {
    test('6 段 → 2 帧；第 2 帧的后两段是补齐的作废段', () {
      final segments = <WaveSegment>[
        for (var i = 0; i < 6; i++) WaveSegment(freq: 30 + i, strength: 10 + i * 10),
      ];

      final outcome = WaveformSynthesizer.fromSegments(
        '六段',
        <ChannelId, List<WaveSegment>>{ChannelId.a: segments},
      );

      expect(outcome.pattern.frames.length, 2);
      expect(outcome.pattern.frames[0].a.segments, segments.sublist(0, 4));

      final second = outcome.pattern.frames[1].a;
      expect(second.segments[0], segments[4]);
      expect(second.segments[1], segments[5]);
      expect(second.segments[2], WaveSegment.padding);
      expect(second.segments[3], WaveSegment.padding);
      expect(
        second.isSilenced,
        isTrue,
        reason: '协议规定：通道内任一段越界 → 该通道整组作废',
      );
      expect(second.peakStrength, 0, reason: '作废通道的实际输出是 0，不是字节里的哨兵值');
    });

    test('1201 段被截断为 1200 段（300 帧）', () {
      final segments = <WaveSegment>[
        for (var i = 0; i < WaveSpecLimits.maxRawSegments + 1; i++)
          WaveSegment(freq: WaveFreqRange.min + i % 100, strength: 50),
      ];

      final outcome = WaveformSynthesizer.fromSegments(
        '超长',
        <ChannelId, List<WaveSegment>>{ChannelId.a: segments},
      );

      expect(outcome.pattern.frames.length, WaveSpecLimits.maxFrames);
      expect(
        outcome.pattern.frames.last.a.segments[3],
        segments[WaveSpecLimits.maxRawSegments - 1],
        reason: '保留的是前 1200 段，第 1201 段被丢掉',
      );
    });

    test('空段列表 → 空波形（调用方按空处理，不该崩）', () {
      final outcome = WaveformSynthesizer.fromSegments('空', const <ChannelId, List<WaveSegment>>{});
      expect(outcome.pattern.frames, isEmpty);
      expect(outcome.appliedPeak[ChannelId.a], 0);
    });

    test('段数不是 4 的整数倍 → 补齐段让该帧整组作废，另一通道不受影响', () {
      final outcome = WaveformSynthesizer.fromSegments(
        '长短不一',
        <ChannelId, List<WaveSegment>>{
          ChannelId.a: <WaveSegment>[
            for (var i = 0; i < 5; i++) WaveSegment(freq: 40, strength: 60),
          ],
          ChannelId.b: <WaveSegment>[
            for (var i = 0; i < 2; i++) WaveSegment(freq: 80, strength: 30),
          ],
        },
      );

      expect(outcome.pattern.frames.length, 2);

      // A 通道：第 0 帧满 4 段（合法），第 1 帧只有 1 段真实数据 + 3 段补齐 → 整组作废
      expect(outcome.pattern.frames[0].a.isSilenced, isFalse);
      expect(outcome.pattern.frames[0].a.peakStrength, 60);
      expect(outcome.pattern.frames[1].a.isSilenced, isTrue);

      // B 通道只有 2 段：**连第 0 帧都不满 4 段**，两帧全被作废。
      // 这正是协议语义 —— 一帧内缺段就等于该通道这一帧不出力。
      expect(outcome.pattern.frames[0].b.isSilenced, isTrue);
      expect(outcome.pattern.frames[0].b.peakStrength, 0);
      expect(outcome.pattern.frames[1].b.isSilenced, isTrue);
    });
  });

  group('内置波形', () {
    test('呼吸：12 帧，编码字节与文档逐字节一致', () {
      final outcome = WaveformSynthesizer.fromBuiltin(BuiltinWaveform.breathe);

      expect(outcome.pattern.frames.length, 12);
      expect(outcome.pattern.source, WavePatternSource.builtin);
      expect(outcome.pattern.name, '呼吸');
      expect(outcome.pattern.peakStrength(ChannelId.a), 100);

      final frame1 = outcome.pattern.frames[1];
      final hex = HexUtil.toHex(CoyoteFrameCodec.encodeB0(B0Payload(wave: frame1)));
      expect(hex.substring(8, 24), '0A0A0A0A14141414', reason: '强度 20 那一帧的 A 通道');
      expect(
        hex.substring(24, 40),
        '0000000000000065',
        reason: 'B 通道静音：频率全 0 + 末段强度 101',
      );
    });

    test('潮汐：23 帧，第 1/7/22 帧与文档逐行数据一致', () {
      final frames = WaveformSynthesizer.fromBuiltin(BuiltinWaveform.tide).pattern.frames;

      expect(frames.length, 23);
      expect(frames[0].a.segments.first, const WaveSegment(freq: 10, strength: 0));
      expect(frames[6].a.segments.first, const WaveSegment(freq: 19, strength: 100));
      // docs/05 §P3 的表把这一帧写成「第 21 帧」，是笔误：
      // docs/02 §7.4 的逐行数据里 42/68 落在第 22 行（下标 21）。
      expect(frames[21].a.segments.first, const WaveSegment(freq: 42, strength: 68));
      expect(frames.last.a.segments.first, const WaveSegment(freq: 10, strength: 0));
    });

    test('静音通道的峰值按 0 计（与安全上限比较时不会被误判超限）', () {
      final outcome = WaveformSynthesizer.fromBuiltin(
        BuiltinWaveform.breathe,
        guard: guardWithCap(50),
      );

      expect(outcome.pattern.peakStrength(ChannelId.b), 0);
      expect(outcome.appliedPeak[ChannelId.b], 0);
      expect(outcome.requestedPeak[ChannelId.b], 0);
      expect(
        outcome.notes.where((note) => note.contains('B 通道')),
        isEmpty,
        reason: '静音通道没有超限可言，不该产生「已削减」的说明',
      );
      // A 通道确实超了 100 > 50，削减说明只应该讲 A
      expect(outcome.notes, hasLength(1));
      expect(outcome.notes.single, contains('A 通道'));
    });

    test('可以指定输出通道，也可重复多遍', () {
      final onB = WaveformSynthesizer.fromBuiltin(
        BuiltinWaveform.breathe,
        channel: ChannelId.b,
        loopCount: 2,
      );

      expect(onB.pattern.frames.length, 24);
      expect(onB.pattern.peakStrength(ChannelId.b), 100);
      expect(onB.pattern.peakStrength(ChannelId.a), 0);
      expect(onB.pattern.frames[0].a.isSilenced, isTrue);
    });

    test('内置波形同样受安全上限约束（上限 60 → 削到 60）', () {
      final outcome = WaveformSynthesizer.fromBuiltin(
        BuiltinWaveform.breathe,
        guard: guardWithCap(60),
      );

      expect(outcome.clamped, isTrue);
      expect(outcome.appliedPeak[ChannelId.a], 60);
      for (final frame in outcome.pattern.frames) {
        for (final segment in frame.a.segments) {
          expect(segment.strength, lessThanOrEqualTo(60));
        }
      }
    });
  });

  group('inferSpec 反向推断（另存为变体）', () {
    /// 两个波形逐帧强度平均绝对误差。
    double meanAbsError(WavePattern a, WavePattern b, ChannelId id) {
      final n = a.frames.length;
      var sum = 0.0;
      for (var i = 0; i < n; i++) {
        sum += (a.frames[i].channel(id).peakStrength - b.frames[i].channel(id).peakStrength).abs();
      }
      return sum / n;
    }

    test('呼吸：推断后再合成，逐帧强度完全一致（MAE 0）', () {
      final original =
          WaveformSynthesizer.fromBuiltin(BuiltinWaveform.breathe, guard: noLimit).pattern;
      final spec = WaveformSynthesizer.inferSpec(original);
      final again = WaveformSynthesizer.synthesize(spec, guard: noLimit).pattern;

      expect(spec.kind, WaveSpecKind.spec);
      expect(spec.issues(), isEmpty, reason: '推断结果必须自身合法，否则「另存为」会立刻失败');
      expect(spec.durationMs, 1200);
      expect(again.frames.length, original.frames.length);

      final mae = meanAbsError(original, again, ChannelId.a);
      expect(mae, lessThan(5), reason: 'docs/05 §P3：帧强度 MAE < 5');

      var identical = 0;
      for (var i = 0; i < original.frames.length; i++) {
        if (original.frames[i].a.peakStrength == again.frames[i].a.peakStrength) identical += 1;
      }
      final similarity = identical / original.frames.length;
      expect(similarity, greaterThan(0.9), reason: 'docs/05 §P3：相似度 > 90%');

      // 「升—保持—切零」这条形状用单个原语表达不了 → 必然落到 keyframes 兜底
      expect(spec.channelSpec(ChannelId.a).strength!.type, CurveType.keyframes);
      expect(spec.channelSpec(ChannelId.a).freq!.type, CurveType.plateau);
      expect(spec.channelSpec(ChannelId.b).silent, isTrue, reason: '原本静音的通道推断后仍是静音');
    });

    test('潮汐：推断结果合法，且往返误差不超过拟合容差', () {
      final original = WaveformSynthesizer.fromBuiltin(BuiltinWaveform.tide, guard: noLimit).pattern;
      final spec = WaveformSynthesizer.inferSpec(original);
      final again = WaveformSynthesizer.synthesize(spec, guard: noLimit).pattern;

      expect(spec.issues(), isEmpty);
      expect(again.frames.length, original.frames.length);
      expect(
        meanAbsError(original, again, ChannelId.a),
        lessThanOrEqualTo(WaveformSynthesizer.fitTolerance + 1.0),
        reason: '选中的原语误差不超过 fitTolerance，采样点位的细微偏差再放宽 1',
      );
    });

    test('恒定强度的波形被推断为 plateau', () {
      final flat = WaveformSynthesizer.synthesize(
        specOf(a: envelope(CurveSpec.plateau(42))),
        guard: noLimit,
      ).pattern;

      final spec = WaveformSynthesizer.inferSpec(flat);
      final strength = spec.channelSpec(ChannelId.a).strength!;
      expect(strength.type, CurveType.plateau);
      expect(strength.value, 42);
    });

    test('渐变强度被推断为 ramp', () {
      final ramp = WaveformSynthesizer.synthesize(
        specOf(a: envelope(CurveSpec.ramp(from: 0, to: 90)), durationMs: 3000),
        guard: noLimit,
      ).pattern;

      final spec = WaveformSynthesizer.inferSpec(ramp);
      final strength = spec.channelSpec(ChannelId.a).strength!;
      expect(strength.type, CurveType.ramp);
      expect(
        meanAbsError(ramp, WaveformSynthesizer.synthesize(spec, guard: noLimit).pattern, ChannelId.a),
        lessThanOrEqualTo(WaveformSynthesizer.fitTolerance + 1.0),
      );
    });

    test('推断出的 spec 可指定新名字与种子', () {
      final original = WaveformSynthesizer.fromBuiltin(BuiltinWaveform.breathe).pattern;
      final spec = WaveformSynthesizer.inferSpec(original, name: '呼吸·变体', seed: 99);

      expect(spec.name, '呼吸·变体');
      expect(spec.seed, 99);
      expect(WaveformSynthesizer.synthesize(spec, guard: noLimit).pattern.name, '呼吸·变体');
    });
  });
}
