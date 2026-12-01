import 'dart:typed_data';

import 'package:dglab/core/utils/hex.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('toHex', () {
    test('紧凑大写、逐字节两位', () {
      expect(HexUtil.toHex(const [0xB0, 0x00, 0x0A, 0x65]), 'B0000A65');
    });

    test('单字节补齐前导零', () {
      expect(HexUtil.toHex(const [0x00]), '00');
      expect(HexUtil.toHex(const [0x05]), '05');
    });

    test('空列表返回空串', () {
      expect(HexUtil.toHex(const []), '');
    });
  });

  group('toSpacedHex', () {
    test('空格分隔便于人眼比对', () {
      expect(HexUtil.toSpacedHex(const [0xB0, 0x00, 0x0A]), 'B0 00 0A');
    });

    test('可切换为小写', () {
      expect(HexUtil.toSpacedHex(const [0xB0, 0xFF], uppercase: false), 'b0 ff');
    });
  });

  group('fromHex', () {
    test('解析紧凑十六进制', () {
      expect(HexUtil.fromHex('B0000A65'), Uint8List.fromList([0xB0, 0x00, 0x0A, 0x65]));
    });

    test('容忍空格、冒号、短横线、逗号分隔', () {
      const expected = [0xB0, 0x00, 0x0A, 0x65];
      for (final input in const ['B0 00 0A 65', 'B0:00:0A:65', 'B0-00-0A-65', 'B0,00,0A,65']) {
        expect(HexUtil.fromHex(input), Uint8List.fromList(expected), reason: input);
      }
    });

    test('容忍 0x 前缀', () {
      expect(HexUtil.fromHex('0xB0000A65'), Uint8List.fromList([0xB0, 0x00, 0x0A, 0x65]));
      expect(HexUtil.fromHex('0XB0000A65'), Uint8List.fromList([0xB0, 0x00, 0x0A, 0x65]));
    });

    test('接受小写输入', () {
      expect(HexUtil.fromHex('b0000a65'), Uint8List.fromList([0xB0, 0x00, 0x0A, 0x65]));
    });

    test('长度为奇数时抛 FormatException', () {
      expect(() => HexUtil.fromHex('B00'), throwsA(isA<FormatException>()));
    });

    test('含非法字符时抛 FormatException', () {
      expect(() => HexUtil.fromHex('B0ZZ'), throwsA(isA<FormatException>()));
    });
  });

  group('往返一致', () {
    test('十六进制字符串 → 字节 → 十六进制字符串', () {
      const hex = 'B00000000A0A0A0A000A141E0000000000000065';
      expect(HexUtil.toHex(HexUtil.fromHex(hex)), hex);
    });

    test('对全部 256 个字节值都成立', () {
      final all = List<int>.generate(256, (i) => i);
      expect(HexUtil.fromHex(HexUtil.toHex(all)), Uint8List.fromList(all));
    });
  });
}
