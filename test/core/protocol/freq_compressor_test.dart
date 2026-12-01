import 'package:dglab/core/protocol/freq_compressor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('compress — 协议文档 e.g.2 的十组数据必须逐一命中', () {
    // 波形文档 e.g.2：线性变化的波形频率 → 实际输入值
    const cases = <int, int>{
      100: 100,
      200: 120,
      300: 140,
      400: 160,
      500: 180,
      600: 200,
      700: 210,
      800: 220,
      900: 230,
      1000: 240,
    };

    cases.forEach((input, expected) {
      test('$input ms → $expected', () => expect(FreqCompressor.compress(input), expected));
    });
  });

  group('compress — 分段边界', () {
    test('第一段 10..100 为恒等映射', () {
      for (var v = 10; v <= 100; v++) {
        expect(FreqCompressor.compress(v), v, reason: '$v 应恒等');
      }
    });

    test('分段交界点的取值', () {
      expect(FreqCompressor.compress(10), 10);
      expect(FreqCompressor.compress(100), 100);
      expect(FreqCompressor.compress(101), 100, reason: '101 与 100 压缩到同一设备值');
      expect(FreqCompressor.compress(600), 200);
      expect(FreqCompressor.compress(601), 200);
      expect(FreqCompressor.compress(1000), 240);
    });

    test('110ms → 102（协议表格给出的锚点）', () {
      expect(FreqCompressor.compress(110), 102);
    });

    test('150ms → 110（协议表格给出的锚点）', () {
      expect(FreqCompressor.compress(150), 110);
    });

    test('输出恒落在 10..240', () {
      for (var v = -100; v <= 1200; v += 7) {
        final out = FreqCompressor.compress(v);
        expect(out, inInclusiveRange(10, 240), reason: '输入 $v 的输出 $out 越界');
      }
    });
  });

  group('compress — 越界兜底为 10（协议规定）', () {
    test('小于 10', () => expect(FreqCompressor.compress(9), 10));
    test('大于 1000', () => expect(FreqCompressor.compress(1001), 10));
    test('负数', () => expect(FreqCompressor.compress(-1), 10));
  });

  group('periodMs / approximateHz — 反解仅用于展示', () {
    test('压缩与反解在段内一致', () {
      for (final deviceFreq in const [10, 20, 50, 100, 101, 102, 110, 150, 200, 201, 215, 240]) {
        final ms = FreqCompressor.periodMs(deviceFreq);
        expect(
          FreqCompressor.compress(ms.round()),
          deviceFreq,
          reason: '设备值 $deviceFreq → ${ms}ms → 应回到 $deviceFreq',
        );
      }
    });

    test('协议表格的脉冲频率锚点', () {
      expect(FreqCompressor.approximateHz(10), closeTo(100, 0.01));
      expect(FreqCompressor.approximateHz(20), closeTo(50, 0.01));
      expect(FreqCompressor.approximateHz(50), closeTo(20, 0.01));
      expect(FreqCompressor.approximateHz(100), closeTo(10, 0.01));
      expect(FreqCompressor.approximateHz(102), closeTo(9.09, 0.02));
      expect(FreqCompressor.approximateHz(110), closeTo(6.67, 0.02));
      expect(FreqCompressor.approximateHz(215), closeTo(1.33, 0.01));
    });
  });

  group('label — 只给档位，不给伪精确数字', () {
    test('档位划分', () {
      expect(FreqCompressor.label(10), startsWith('高频'));
      expect(FreqCompressor.label(20), startsWith('高频'));
      expect(FreqCompressor.label(50), startsWith('中频'));
      expect(FreqCompressor.label(100), startsWith('中频'));
      expect(FreqCompressor.label(110), startsWith('低频'));
      expect(FreqCompressor.label(240), startsWith('极低频'));
    });

    test('始终包含估算的脉冲频率', () {
      expect(FreqCompressor.label(10), contains('100Hz'));
      expect(FreqCompressor.label(100), contains('10Hz'));
    });
  });
}
