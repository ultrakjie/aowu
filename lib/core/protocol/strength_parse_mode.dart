/// B0 指令 byte[1] 低 4 位的「强度值解读方式」。
///
/// A 通道取高 2 位，B 通道取低 2 位，两通道共用同一个序列号。
/// 这意味着**一个 tick 内 A、B 只能使用同一种 mode** —— 若 A 要增、B 要减，
/// 必须拆到两个 tick 完成。这是协议约束，不能按通道各发一帧。
///
/// 注：Dart 没有二进制字面量，因此枚举值写成十进制，注释里标注对应的二进制形态。
enum StrengthParseMode {
  /// `0b00` —— 对应通道强度不做任何改变，强度设定值无效。
  none(0),

  /// `0b01` —— 相对增加：强度 += 设定值。
  increase(1),

  /// `0b10` —— 相对减少：强度 −= 设定值。
  decrease(2),

  /// `0b11` —— 绝对设置：强度 = 设定值。
  absolute(3);

  const StrengthParseMode(this.bits);

  /// 2 位编码
  final int bits;

  static StrengthParseMode fromBits(int bits) {
    for (final mode in StrengthParseMode.values) {
      if (mode.bits == bits) return mode;
    }
    throw ArgumentError.value(bits, 'bits', '强度解读方式只能是 0b00–0b11');
  }

  /// 打包成 byte[1] 的低 4 位。
  static int pack(StrengthParseMode a, StrengthParseMode b) => (a.bits << 2) | b.bits;

  /// 从 byte[1] 的低 4 位解出两通道的解读方式。
  static (StrengthParseMode a, StrengthParseMode b) unpack(int packed) {
    if (packed < 0 || packed > 0x0F) {
      throw ArgumentError.value(packed, 'packed', '解读方式必须是 4 位');
    }
    return (fromBits((packed >> 2) & 0x03), fromBits(packed & 0x03));
  }
}
