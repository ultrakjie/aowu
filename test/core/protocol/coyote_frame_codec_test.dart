import 'dart:typed_data';

import 'package:dglab/core/ble/ble_constants.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/strength_parse_mode.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/core/utils/hex.dart';
import 'package:flutter_test/flutter_test.dart';

/// 以协议文档给出的 HEX 样例作为唯一事实来源。
///
/// 这些断言的价值在于：只要有人改动编码器的字节偏移或越界策略，
/// 测试会立刻失败并指出差异。协议帧错一位，设备就整组作废，而且不会报错。
void main() {
  group('encodeB0 — 协议文档 golden 样例', () {
    test('样例 1：不修改强度，A 通道连续输出波形（B 通道静音）', () {
      final payload = B0Payload(
        wave: WaveFrame(
          a: ChannelBuffer.envelope(freq: 10, strengths: const [0, 10, 20, 30]),
          b: ChannelBuffer.muted,
        ),
      );

      expect(
        HexUtil.toHex(CoyoteFrameCodec.encodeB0(payload)),
        'B00000000A0A0A0A000A141E0000000000000065',
      );
    });

    test('样例 2：A 通道强度相对 +5，序列号为 0', () {
      final payload = B0Payload(
        modeA: StrengthParseMode.increase,
        strengthSettingA: 5,
        wave: WaveFrame(
          a: ChannelBuffer.envelope(freq: 10, strengths: const [0, 10, 20, 30]),
          b: ChannelBuffer.muted,
        ),
      );

      expect(
        HexUtil.toHex(CoyoteFrameCodec.encodeB0(payload)),
        'B00405000A0A0A0A000A141E0000000000000065',
      );
    });

    test('样例 3：A 通道强度相对 +10，序列号为 1', () {
      final payload = B0Payload(
        sequence: 1,
        modeA: StrengthParseMode.increase,
        strengthSettingA: 10,
        wave: const WaveFrame(
          a: ChannelBuffer([
            WaveSegment(freq: 40, strength: 100),
            WaveSegment(freq: 60, strength: 90),
            WaveSegment(freq: 80, strength: 90),
            WaveSegment(freq: 100, strength: 90),
          ]),
          b: ChannelBuffer.muted,
        ),
      );

      expect(
        HexUtil.toHex(CoyoteFrameCodec.encodeB0(payload)),
        'B0140A00283C5064645A5A5A0000000000000065',
      );
    });

    test('样例 4：AB 双通道同时输出，B 通道为 0 强度但仍合法', () {
      final payload = B0Payload(
        wave: WaveFrame(
          a: ChannelBuffer.envelope(freq: 10, strengths: const [0, 10, 20, 30]),
          b: ChannelBuffer.uniform(freq: 10, strength: 0),
        ),
      );

      expect(
        HexUtil.toHex(CoyoteFrameCodec.encodeB0(payload)),
        'B00000000A0A0A0A000A141E0A0A0A0A00000000',
      );
    });

    test('样例 5：A 通道高强度推进，B 通道末段强度 10', () {
      final payload = B0Payload(
        wave: WaveFrame(
          a: ChannelBuffer.envelope(freq: 30, strengths: const [80, 90, 100, 100]),
          b: ChannelBuffer.envelope(freq: 10, strengths: const [0, 0, 0, 10]),
        ),
      );

      expect(
        HexUtil.toHex(CoyoteFrameCodec.encodeB0(payload)),
        'B00000001E1E1E1E505A64640A0A0A0A0000000A',
      );
    });

    test('样例 6：A 通道频率 40→100 递增、强度回落，B 通道末段强度 10', () {
      final payload = B0Payload(
        wave: const WaveFrame(
          a: ChannelBuffer([
            WaveSegment(freq: 40, strength: 0),
            WaveSegment(freq: 60, strength: 90),
            WaveSegment(freq: 80, strength: 90),
            WaveSegment(freq: 100, strength: 90),
          ]),
          b: ChannelBuffer([
            WaveSegment(freq: 10, strength: 0),
            WaveSegment(freq: 10, strength: 0),
            WaveSegment(freq: 10, strength: 0),
            WaveSegment(freq: 10, strength: 10),
          ]),
        ),
      );

      expect(
        HexUtil.toHex(CoyoteFrameCodec.encodeB0(payload)),
        'B0000000283C5064005A5A5A0A0A0A0A0000000A',
      );
    });
  });

  group('encodeB0 — 结构与越界策略', () {
    test('帧长恒为 20 字节且首字节为 0xB0', () {
      final frame = CoyoteFrameCodec.encodeB0(const B0Payload());
      expect(frame.length, CoyoteFrameLength.b0);
      expect(frame[0], CoyoteCommand.b0);
    });

    test('byte[1] 高 4 位是序列号、低 4 位是两通道解读方式', () {
      final frame = CoyoteFrameCodec.encodeB0(
        const B0Payload(sequence: 0x0D, modeA: StrengthParseMode.absolute, modeB: StrengthParseMode.decrease),
      );
      // seq(0xD) << 4 | (A: 0b11 << 2 | B: 0b10) = 0xDE
      expect(frame[1], 0xDE);
    });

    test('通道强度越界按 0 处理（协议规定，不是「不修改」）', () {
      expect(CoyoteFrameCodec.normalizeChannelStrength(201), 0);
      expect(CoyoteFrameCodec.normalizeChannelStrength(-1), 0);
      expect(CoyoteFrameCodec.normalizeChannelStrength(200), 200);
      expect(CoyoteFrameCodec.normalizeChannelStrength(0), 0);
    });

    test('波形频率越界写 0，从而作废整个通道', () {
      expect(CoyoteFrameCodec.normalizeFreq(9), 0);
      expect(CoyoteFrameCodec.normalizeFreq(241), 0);
      expect(CoyoteFrameCodec.normalizeFreq(0), 0);
      expect(CoyoteFrameCodec.normalizeFreq(10), 10);
      expect(CoyoteFrameCodec.normalizeFreq(240), 240);
    });

    test('波形强度越界写 101，从而作废整个通道', () {
      expect(CoyoteFrameCodec.normalizeWaveStrength(101), 101);
      expect(CoyoteFrameCodec.normalizeWaveStrength(1000), 101);
      expect(CoyoteFrameCodec.normalizeWaveStrength(-5), 101);
      expect(CoyoteFrameCodec.normalizeWaveStrength(0), 0);
      expect(CoyoteFrameCodec.normalizeWaveStrength(100), 100);
    });

    test('单个越界段即作废该通道的其余 3 段（协议行为）', () {
      final payload = B0Payload(
        wave: const WaveFrame(
          a: ChannelBuffer([
            WaveSegment(freq: 10, strength: 50),
            WaveSegment(freq: 10, strength: 50),
            WaveSegment(freq: 10, strength: 50),
            WaveSegment(freq: 10, strength: 101),
          ]),
          b: ChannelBuffer([
            WaveSegment(freq: 10, strength: 50),
            WaveSegment(freq: 10, strength: 50),
            WaveSegment(freq: 10, strength: 50),
            WaveSegment(freq: 10, strength: 50),
          ]),
        ),
      );

      final frame = CoyoteFrameCodec.encodeB0(payload);
      expect(frame[11], 101, reason: 'A 通道第 4 段强度越界');
      expect(frame[16], 50, reason: 'B 通道应完全不受影响');
      expect(CoyoteFrameCodec.decodeChannelBuffer(frame, ChannelId.a).isSilenced, isTrue);
      expect(CoyoteFrameCodec.decodeChannelBuffer(frame, ChannelId.b).isSilenced, isFalse);
    });

    test('双通道强制归零帧：mode 为 0b1111 且设定值全 0', () {
      final frame = CoyoteFrameCodec.encodeB0(B0Payload.zeroStrength);
      expect(frame[1], 0x0F);
      expect(frame[2], 0);
      expect(frame[3], 0);
      expect(B0Payload.zeroStrength.modifiesStrength, isTrue);
    });

    test('默认 B0Payload 是「不改强度 + 双通道静音」的安全空帧', () {
      final frame = CoyoteFrameCodec.encodeB0(const B0Payload());
      expect(frame[1], 0, reason: '不修改强度');
      expect(HexUtil.toHex(frame), 'B000000000000000000000650000000000000065');
      expect(CoyoteFrameCodec.decodeChannelBuffer(frame, ChannelId.a).isSilenced, isTrue);
      expect(CoyoteFrameCodec.decodeChannelBuffer(frame, ChannelId.b).isSilenced, isTrue);
    });
  });

  group('encodeBF', () {
    test('帧长恒为 7 字节且首字节为 0xBF', () {
      final frame = CoyoteFrameCodec.encodeBF(const BFConfig());
      expect(frame.length, CoyoteFrameLength.bf);
      expect(frame[0], CoyoteCommand.bf);
    });

    test('默认配置把两通道软上限设为用户上限（默认 50 = 0x32）', () {
      final frame = CoyoteFrameCodec.encodeBF(const BFConfig());
      expect(HexUtil.toHex(frame), 'BF323200000000');
    });

    test('字段顺序为 A 软上限、B 软上限、A 频率平衡、B 频率平衡、A 强度平衡、B 强度平衡', () {
      final frame = CoyoteFrameCodec.encodeBF(
        const BFConfig(
          softLimitA: 150,
          softLimitB: 30,
          freqBalanceA: 200,
          freqBalanceB: 100,
          strengthBalanceA: 255,
          strengthBalanceB: 1,
        ),
      );
      expect(HexUtil.toHex(frame), 'BF961EC864FF01');
    });

    test('软上限越界时写哨兵值，设备将保留既有软上限（而非清零）', () {
      final frame = CoyoteFrameCodec.encodeBF(const BFConfig(softLimitA: 201, softLimitB: -1));
      expect(frame[1], BFConfig.keepSoftLimitUnchanged);
      expect(frame[2], BFConfig.keepSoftLimitUnchanged);
    });

    test('fromUserCap 让两通道软上限与用户配置上限同源', () {
      final frame = CoyoteFrameCodec.encodeBF(BFConfig.fromUserCap(120));
      expect(frame[1], 120);
      expect(frame[2], 120);
    });
  });

  group('decodeB1', () {
    test('解析序列号与两通道实际强度', () {
      expect(CoyoteFrameCodec.decodeB1(HexUtil.fromHex('B1010A00')), const B1Message(sequence: 1, strengthA: 10, strengthB: 0));
    });

    test('拨动滚轮引起的强度变化：序列号为 0', () {
      expect(CoyoteFrameCodec.decodeB1(HexUtil.fromHex('B1000B0C')), const B1Message(sequence: 0, strengthA: 11, strengthB: 12));
    });

    test('非 B1 头返回 null', () {
      expect(CoyoteFrameCodec.decodeB1(HexUtil.fromHex('B00000000A0A0A0A')), isNull);
    });

    test('长度不足 4 字节返回 null', () {
      expect(CoyoteFrameCodec.decodeB1(Uint8List.fromList([0xB1, 0x01, 0x0A])), isNull);
    });

    test('长度超出 4 字节时仍读取前 4 字节（设备可能追加填充）', () {
      expect(CoyoteFrameCodec.decodeB1(HexUtil.fromHex('B1010A000000')), const B1Message(sequence: 1, strengthA: 10, strengthB: 0));
    });
  });

  group('decodeBattery', () {
    test('单字节电量', () {
      expect(CoyoteFrameCodec.decodeBattery(Uint8List.fromList([86])), 86);
    });

    test('空数据返回 null', () {
      expect(CoyoteFrameCodec.decodeBattery(Uint8List(0)), isNull);
    });
  });

  group('decodeChannelBuffer — 编码解码往返一致', () {
    test('往返后波形数据不变', () {
      final wave = WaveFrame(
        a: ChannelBuffer.envelope(freq: 37, strengths: const [0, 25, 50, 75]),
        b: ChannelBuffer.envelope(freq: 100, strengths: const [100, 80, 60, 40]),
      );
      final frame = CoyoteFrameCodec.encodeB0(B0Payload(wave: wave));

      expect(CoyoteFrameCodec.decodeChannelBuffer(frame, ChannelId.a), wave.a);
      expect(CoyoteFrameCodec.decodeChannelBuffer(frame, ChannelId.b), wave.b);
    });

    test('帧长不足时抛 ArgumentError', () {
      expect(() => CoyoteFrameCodec.decodeChannelBuffer(Uint8List(19), ChannelId.a), throwsA(isA<ArgumentError>()));
    });
  });

  group('StrengthParseMode 位运算', () {
    test('打包与解包互为逆运算', () {
      const pairs = [
        (StrengthParseMode.none, StrengthParseMode.none),
        (StrengthParseMode.increase, StrengthParseMode.none),
        (StrengthParseMode.none, StrengthParseMode.decrease),
        (StrengthParseMode.absolute, StrengthParseMode.absolute),
        (StrengthParseMode.decrease, StrengthParseMode.increase),
      ];
      for (final (a, b) in pairs) {
        expect(StrengthParseMode.unpack(StrengthParseMode.pack(a, b)), (a, b));
      }
    });

    test('文档示例的 0b1101（13）解出 A 绝对设置、B 相对增加', () {
      final (a, b) = StrengthParseMode.unpack(13);
      expect(a, StrengthParseMode.absolute);
      expect(b, StrengthParseMode.increase);
    });

    test('越界的打包值抛 ArgumentError', () {
      expect(() => StrengthParseMode.unpack(0x10), throwsA(isA<ArgumentError>()));
      expect(() => StrengthParseMode.fromBits(4), throwsA(isA<ArgumentError>()));
    });
  });

  group('值对象相等性（Riverpod 3.x 的 == 通知过滤依赖它）', () {
    test('B0Payload：默认构造与「显式 no-op」相等', () {
      // 合成器刻意让「no-op 强度指令」和「完全不提供强度指令」产出同一个载荷，
      // 这样 no-op 才能被安全地丢弃。这个等价关系必须由 == 保证。
      const explicitNoop = B0Payload(sequence: 0, modeA: StrengthParseMode.none, modeB: StrengthParseMode.none);
      expect(explicitNoop, const B0Payload());
      expect(explicitNoop.hashCode, const B0Payload().hashCode);
    });

    test('B0Payload：任一字段不同即不等', () {
      const base = B0Payload();
      expect(base, isNot(const B0Payload(sequence: 1)), reason: '序列号参与相等性');
      expect(base, isNot(const B0Payload(modeA: StrengthParseMode.increase)));
      expect(base, isNot(const B0Payload(strengthSettingA: 1)));
      expect(base, isNot(B0Payload(wave: WaveFrame(a: ChannelBuffer.uniform(freq: 10, strength: 1), b: ChannelBuffer.muted))));
    });

    test('B0Payload：相同内容的两个实例相等（可做同帧去重）', () {
      final wave = WaveFrame(a: ChannelBuffer.uniform(freq: 20, strength: 30), b: ChannelBuffer.muted);
      expect(B0Payload(wave: wave), B0Payload(wave: wave));
      expect(B0Payload(wave: wave).hashCode, B0Payload(wave: wave).hashCode);
    });

    test('BFConfig：默认配置与 fromUserCap(默认上限) 相等', () {
      expect(BFConfig.fromUserCap(ChannelStrengthRange.defaultUserCap), const BFConfig());
    });

    test('BFConfig：任一字段不同即不等', () {
      expect(const BFConfig(), isNot(const BFConfig(softLimitA: 51)));
      expect(const BFConfig(), isNot(const BFConfig(freqBalanceA: 1)));
      expect(const BFConfig(), isNot(const BFConfig(strengthBalanceB: 1)));
    });
  });
}
