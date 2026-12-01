import 'package:dglab/core/ble/ble_constants.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('WaveSegment', () {
    test('合法段不触发通道作废', () {
      expect(const WaveSegment(freq: 10, strength: 0).isWellFormed, isTrue);
      expect(const WaveSegment(freq: 240, strength: 100).isWellFormed, isTrue);
    });

    test('频率越界或强度越界都触发作废', () {
      expect(const WaveSegment(freq: 9, strength: 50).invalidatesChannel, isTrue);
      expect(const WaveSegment(freq: 241, strength: 50).invalidatesChannel, isTrue);
      expect(const WaveSegment(freq: 50, strength: 101).invalidatesChannel, isTrue);
      expect(const WaveSegment(freq: 50, strength: -1).invalidatesChannel, isTrue);
    });

    test('padding 段本身即为越界段（频率 0）', () {
      expect(WaveSegment.padding.isWellFormed, isFalse);
    });

    test('相等性按值比较，可直接用于 100ms 热路径的去重', () {
      expect(const WaveSegment(freq: 30, strength: 60), const WaveSegment(freq: 30, strength: 60));
      expect(const WaveSegment(freq: 30, strength: 60).hashCode, const WaveSegment(freq: 30, strength: 60).hashCode);
      expect(const WaveSegment(freq: 30, strength: 60), isNot(const WaveSegment(freq: 31, strength: 60)));
    });
  });

  group('ChannelBuffer', () {
    test('恒为 4 段', () {
      expect(ChannelBuffer.uniform(freq: 20, strength: 30).segments.length, WaveSegmentsPerFrame.count);
      expect(ChannelBuffer.muted.segments.length, WaveSegmentsPerFrame.count);
    });

    test('长度不足 4 段时用 padding 补齐', () {
      final buffer = ChannelBuffer.fromSegments(const [
        WaveSegment(freq: 20, strength: 10),
        WaveSegment(freq: 21, strength: 20),
      ]);
      expect(buffer.segments.length, 4);
      expect(buffer.segments[0], const WaveSegment(freq: 20, strength: 10));
      expect(buffer.segments[1], const WaveSegment(freq: 21, strength: 20));
      expect(buffer.segments[2], WaveSegment.padding);
      expect(buffer.segments[3], WaveSegment.padding);
    });

    test('超过 4 段时截断为前 4 段', () {
      final buffer = ChannelBuffer.fromSegments(const [
        WaveSegment(freq: 20, strength: 1),
        WaveSegment(freq: 21, strength: 2),
        WaveSegment(freq: 22, strength: 3),
        WaveSegment(freq: 23, strength: 4),
        WaveSegment(freq: 24, strength: 5),
      ]);
      expect(buffer.segments.length, 4);
      expect(buffer.segments.last, const WaveSegment(freq: 23, strength: 4));
    });

    test('muted 的字节形态与协议文档一致（频率全 0 + 末段强度 101）', () {
      expect(ChannelBuffer.muted.segments.map((s) => s.freq), [0, 0, 0, 0]);
      expect(ChannelBuffer.muted.segments.map((s) => s.strength), [0, 0, 0, 101]);
      expect(ChannelBuffer.muted.isSilenced, isTrue);
    });

    test('静音通道的统计量归零：哨兵值 101 不代表真实输出', () {
      // muted 末段字节是 101（越界哨兵），但设备会丢弃整组数据，真实输出为零。
      // 如果这里如实返回 101，SafetyGuard 与 UI 会把安全的静音帧误判成超限。
      expect(ChannelBuffer.muted.peakStrength, 0);
      expect(ChannelBuffer.muted.minFreq, 0);
      expect(ChannelBuffer.muted.maxFreq, 0);
    });

    test('envelope 用同一频率配不同强度', () {
      final buffer = ChannelBuffer.envelope(freq: 10, strengths: const [0, 25, 50, 100]);
      expect(buffer.segments.map((s) => s.freq), everyElement(10));
      expect(buffer.peakStrength, 100);
    });

    test('统计量：峰值强度与频率范围', () {
      final buffer = ChannelBuffer([
        for (var i = 0; i < 4; i++) WaveSegment(freq: 12 + i * 3, strength: 10 + i * 20),
      ]);
      expect(buffer.peakStrength, 70);
      expect(buffer.minFreq, 12);
      expect(buffer.maxFreq, 21);
    });

    test('只有一段越界即判定整通道被作废', () {
      final buffer = ChannelBuffer([
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 20, strength: 101),
      ]);
      expect(buffer.isSilenced, isTrue);
    });

    test('部分越界时整通道统计量同样归零（整组都会被丢弃）', () {
      final buffer = ChannelBuffer([
        const WaveSegment(freq: 20, strength: 10),
        const WaveSegment(freq: 30, strength: 80),
        const WaveSegment(freq: 40, strength: 50),
        const WaveSegment(freq: 20, strength: 101),
      ]);
      expect(buffer.isSilenced, isTrue);
      expect(buffer.peakStrength, 0, reason: '不能因为末段是 101 就上报 101');
      expect(buffer.minFreq, 0);
      expect(buffer.maxFreq, 0);
    });

    test('合法通道不被误判为静音（强度 0 是合法值）', () {
      final buffer = ChannelBuffer.uniform(freq: 10, strength: 0);
      expect(buffer.isSilenced, isFalse);
      expect(buffer.peakStrength, 0);
    });

    test('mapSegments 保持 4 段且可逐段改写', () {
      final buffer = ChannelBuffer.uniform(freq: 10, strength: 10).mapSegments(
        (i, segment) => WaveSegment(freq: 10 + i, strength: segment.strength + i),
      );
      expect(buffer.segments.map((s) => s.freq), [10, 11, 12, 13]);
      expect(buffer.segments.map((s) => s.strength), [10, 11, 12, 13]);
    });

    test('值相等性', () {
      expect(ChannelBuffer.uniform(freq: 30, strength: 40), ChannelBuffer.uniform(freq: 30, strength: 40));
      expect(ChannelBuffer.uniform(freq: 30, strength: 40), isNot(ChannelBuffer.uniform(freq: 30, strength: 41)));
    });
  });

  group('WaveFrame', () {
    test('muted 双通道同时静音', () {
      expect(WaveFrame.muted.isSilenced, isTrue);
      expect(WaveFrame.muted.a, ChannelBuffer.muted);
      expect(WaveFrame.muted.b, ChannelBuffer.muted);
    });

    test('按通道取值与改写', () {
      final frame = WaveFrame.muted.withChannel(ChannelId.a, ChannelBuffer.uniform(freq: 50, strength: 60));
      expect(frame.channel(ChannelId.a).peakStrength, 60);
      expect(frame.channel(ChannelId.b).isSilenced, isTrue);
      expect(frame.isSilenced, isFalse, reason: '只有 A 有输出，整体不算全静音');
    });

    test('单通道静音是「只驱动一个通道」的实现方式', () {
      final frame = WaveFrame(
        a: ChannelBuffer.uniform(freq: 20, strength: 80),
        b: ChannelBuffer.muted,
      );
      expect(frame.a.isSilenced, isFalse);
      expect(frame.b.isSilenced, isTrue);
    });
  });

  group('WavePattern', () {
    WavePattern buildPattern(int frameCount, {int strength = 50}) => WavePattern(
          id: 'wf_test',
          name: '测试波形',
          source: WavePatternSource.ai,
          frames: List.generate(
            frameCount,
            (_) => WaveFrame(
              a: ChannelBuffer.uniform(freq: 20, strength: strength),
              b: ChannelBuffer.muted,
            ),
          ),
        );

    test('时长 = 帧数 × 100ms', () {
      expect(buildPattern(1).duration, const Duration(milliseconds: 100));
      expect(buildPattern(60).duration, const Duration(seconds: 6));
      expect(buildPattern(60).duration, const Duration(seconds: 6));
    });

    test('帧数访问器', () {
      expect(buildPattern(23).frameCount, 23);
      expect(buildPattern(0).frameCount, 0);
    });

    test('按通道统计强度峰值，静音通道为 0', () {
      final pattern = buildPattern(5, strength: 70);
      expect(pattern.peakStrength(ChannelId.a), 70);
      expect(pattern.peakStrength(ChannelId.b), 0);
    });

    test('空波形取峰值返回 0 而不抛异常', () {
      expect(buildPattern(0).peakStrength(ChannelId.a), 0);
    });

    test('30 秒上限对应 300 帧', () {
      expect(buildPattern(300).duration, const Duration(seconds: 30));
    });

    test('copyWith 只改指定字段', () {
      final original = buildPattern(3);
      final renamed = original.copyWith(name: '改过名', seed: 20260923);
      expect(renamed.name, '改过名');
      expect(renamed.seed, 20260923);
      expect(renamed.frameCount, original.frameCount);
      expect(renamed.id, original.id);
    });
  });
}
