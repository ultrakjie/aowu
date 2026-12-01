import 'package:dglab/core/ble/ble_constants.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/core/utils/hex.dart';
import 'package:dglab/features/waveform/data/builtin_waveforms.dart';
import 'package:flutter_test/flutter_test.dart';

/// 内置波形的**逐字节基准**。
///
/// 这些断言是整个波形模块里最不该被改动的一组：内置波形是用户在真机上
/// 与官方 App 对比体感的基准，数据一旦漂移，所有「体感不对」的排查都会失去参照。
/// 要动这里的期望值，先回去核对 `docs/02` §7.4 的逐行数据。
void main() {
  group('呼吸', () {
    test('12 帧、频率恒 10、强度按文档逐行一致', () {
      final frames = BuiltinWaveform.breathe.frames;

      // ⚠️ docs/02 正文标注「14 帧 = 1.4s」，但逐行列出的是
      // 0,20,40,60,80,100,100,100 加 4 个 0 —— 共 12 帧。以逐行数据为准。
      expect(frames.length, 12);
      expect(BuiltinWaveform.breathe.durationMs, 1200);
      expect(frames.map((f) => f.freq).toSet(), <int>{10});
      expect(
        frames.map((f) => f.strength).toList(),
        <int>[0, 20, 40, 60, 80, 100, 100, 100, 0, 0, 0, 0],
      );
    });

    test('编码后的通道字节与文档 HEX 一致', () {
      // 强度 20 那一帧，文档给的是 0A0A0A0A14141414
      final buffer = BuiltinWaveform.breathe.bufferAt(1);
      final bytes = CoyoteFrameCodec.encodeB0(
        B0Payload(wave: WaveFrame(a: buffer, b: ChannelBuffer.muted)),
      );

      expect(HexUtil.toHex(bytes.sublist(4, 12)), '0A0A0A0A14141414');
    });

    test('每帧 4 段同值', () {
      for (var i = 0; i < BuiltinWaveform.breathe.frameCount; i++) {
        final buffer = BuiltinWaveform.breathe.bufferAt(i);
        expect(buffer.segments.toSet().length, 1, reason: '第 $i 帧应当 4 段同值');
      }
    });
  });

  group('潮汐', () {
    test('23 帧，关键帧与文档一致', () {
      final frames = BuiltinWaveform.tide.frames;

      expect(frames.length, 23);
      expect(BuiltinWaveform.tide.durationMs, 2300);
      expect(frames[0], const WaveSegment(freq: 10, strength: 0));
      expect(frames[6], const WaveSegment(freq: 19, strength: 100));
      // ⚠️ `docs/05` §P3 的表写作「第 21 帧 freq=42/str=68」，是笔误：
      // `docs/02` §7.4 的逐行数据里 42/68 在第 22 行（下标 21）。
      expect(frames[21], const WaveSegment(freq: 42, strength: 68));
      expect(
        frames.last,
        const WaveSegment(freq: 10, strength: 0),
        reason: '首尾相同 —— 循环播放的接缝才是连续的',
      );
    });

    test('频率单调推进（最后一个收尾帧除外）', () {
      final freqs = BuiltinWaveform.tide.frames.map((f) => f.freq).toList();
      for (var i = 1; i < freqs.length - 1; i++) {
        expect(freqs[i], greaterThanOrEqualTo(freqs[i - 1]), reason: '第 $i 帧频率回退');
      }
    });

    test('强度不会超过 100（安全下限）', () {
      for (final frame in BuiltinWaveform.tide.frames) {
        expect(frame.strength, inInclusiveRange(WaveStrengthRange.min, WaveStrengthRange.max));
        expect(frame.freq, inInclusiveRange(WaveFreqRange.min, WaveFreqRange.max));
      }
    });
  });

  group('参数化变体', () {
    test('呼吸的变体默认参数与 raw 表等价', () {
      final spec = BuiltinWaveform.breathe.specVariant();
      final envelope = spec.channelSpec(ChannelId.a).strength!;

      expect(envelope.values, BuiltinWaveform.breathe.frames.map((f) => f.strength).toList());
      expect(spec.durationMs, BuiltinWaveform.breathe.durationMs);
    });

    test('调大 holdFrames 会拉长时长与关键帧数量', () {
      final spec = BuiltinWaveform.breathe.specVariant(holdFrames: 6);
      expect(spec.durationMs, (6 + 6 + 4) * 100);
    });

    test('峰值可调，且不会越界', () {
      final spec = BuiltinWaveform.breathe.specVariant(peak: 40);
      final envelope = spec.channelSpec(ChannelId.a).strength!;
      expect(envelope.values.reduce((a, b) => a > b ? a : b), 40);

      final clamped = BuiltinWaveform.breathe.specVariant(peak: 500);
      expect(clamped.channelSpec(ChannelId.a).strength!.values.reduce((a, b) => a > b ? a : b), 100);
    });

    test('潮汐的变体是「语义等价」：freq 为 ramp、strength 为 sine', () {
      final spec = BuiltinWaveform.tide.specVariant();
      final channel = spec.channelSpec(ChannelId.a);

      expect(channel.freq!.type.name, 'ramp');
      expect(channel.freq!.from, 10);
      expect(channel.freq!.to, 42);
      expect(channel.strength!.type.name, 'sine');
      expect(spec.issues(), isEmpty, reason: '变体必须自身合法，否则「另存为」会立刻失败');
    });

    test('按名字查波形', () {
      expect(BuiltinWaveform.byName('呼吸'), BuiltinWaveform.breathe);
      expect(BuiltinWaveform.byName('tide'), BuiltinWaveform.tide);
      expect(BuiltinWaveform.byName('不存在的波形'), isNull);
    });
  });

  group('清单快照', () {
    test('时长由数据推导，与常见工具描述一致', () {
      expect(BuiltinWaveformInfo.of(BuiltinWaveform.breathe).durationMs, 1200);
      expect(BuiltinWaveformInfo.of(BuiltinWaveform.tide).style, contains('频率'));
    });
  });
}
