import 'dart:typed_data';

/// 字节序列与十六进制字符串互转。
///
/// 复用点：协议日志面板、golden 测试断言、波形详情页的「原始字节」展示、
/// 调试页粘贴帧回读。
abstract final class HexUtil {
  static const String _upper = '0123456789ABCDEF';

  /// 紧凑大写十六进制，无分隔符。例：`B00000000A0A0A0A000A141E0000000000000065`
  static String toHex(List<int> bytes) {
    final buffer = StringBuffer();
    for (final byte in bytes) {
      buffer.write(_upper[(byte >> 4) & 0x0F]);
      buffer.write(_upper[byte & 0x0F]);
    }
    return buffer.toString();
  }

  /// 空格分隔的十六进制，便于人眼逐字节比对。例：`B0 00 00 00 0A 0A 0A 0A`
  static String toSpacedHex(List<int> bytes, {bool uppercase = true}) {
    final parts = <String>[];
    for (final byte in bytes) {
      final hi = uppercase ? _upper[(byte >> 4) & 0x0F] : _upper[(byte >> 4) & 0x0F].toLowerCase();
      final lo = uppercase ? _upper[byte & 0x0F] : _upper[byte & 0x0F].toLowerCase();
      parts.add('$hi$lo');
    }
    return parts.join(' ');
  }

  /// 解析十六进制字符串。容忍空格、冒号、逗号、短横线分隔符，以及 `0x` 前缀。
  ///
  /// 长度为奇数或含非法字符时抛 [FormatException]。
  static Uint8List fromHex(String hex) {
    var cleaned = hex.replaceAll(RegExp(r'[\s:,\-_]'), '');
    if (cleaned.startsWith('0x') || cleaned.startsWith('0X')) {
      cleaned = cleaned.substring(2);
    }
    if (cleaned.length.isOdd) {
      throw FormatException('十六进制字符串长度必须为偶数', hex);
    }
    final result = Uint8List(cleaned.length ~/ 2);
    for (var i = 0; i < result.length; i++) {
      final byte = int.tryParse(cleaned.substring(i * 2, i * 2 + 2), radix: 16);
      if (byte == null) {
        throw FormatException('非法的十六进制字符', hex, i * 2);
      }
      result[i] = byte;
    }
    return result;
  }
}
