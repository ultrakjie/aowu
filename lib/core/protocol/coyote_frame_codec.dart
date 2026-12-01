import 'dart:typed_data';

import 'package:meta/meta.dart';

import '../ble/ble_constants.dart';
import 'strength_parse_mode.dart';
import 'waveform_models.dart';

/// B0 帧的语义描述。编码器据此产出 20 字节。
///
/// 默认构造出的就是「什么都不改、双通道静音」的空帧 —— 这是最安全的默认值。
///
/// **值相等是必需的，不是装饰**：[B0FrameComposer] 依赖「no-op 强度指令」与
/// 「完全不提供强度指令」产生同一个 `B0Payload`；UI 侧的同帧去重、
/// 「下一帧预览」的变更检测也都靠 `==`。
/// 另外 Riverpod 3.x 起**所有 provider 都改用 `==` 过滤通知**，
/// 没有值相等的值对象会让每 100ms 一次的状态推送都触发重建。
@immutable
class B0Payload {
  const B0Payload({
    this.sequence = 0,
    this.modeA = StrengthParseMode.none,
    this.modeB = StrengthParseMode.none,
    this.strengthSettingA = 0,
    this.strengthSettingB = 0,
    this.wave = WaveFrame.muted,
  });

  /// 序列号 0–15。为 0 时设备不回报 B1；非 0 时须等到同序列号的 B1 才能再次改强度。
  final int sequence;

  final StrengthParseMode modeA;
  final StrengthParseMode modeB;

  /// A 通道强度设定值。语义由 [modeA] 决定（绝对目标值 / 相对变化量 / 无效）。
  final int strengthSettingA;

  /// B 通道强度设定值。语义由 [modeB] 决定。
  final int strengthSettingB;

  final WaveFrame wave;

  /// 打包后的 byte[1] 低 4 位。
  int get packedMode => StrengthParseMode.pack(modeA, modeB);

  /// 本帧是否会修改通道强度。
  bool get modifiesStrength => modeA != StrengthParseMode.none || modeB != StrengthParseMode.none;

  /// 双通道强制归零帧（急停 / 重连后的初始状态）。
  static const B0Payload zeroStrength = B0Payload(
    modeA: StrengthParseMode.absolute,
    modeB: StrengthParseMode.absolute,
    strengthSettingA: 0,
    strengthSettingB: 0,
  );

  B0Payload copyWith({
    int? sequence,
    StrengthParseMode? modeA,
    StrengthParseMode? modeB,
    int? strengthSettingA,
    int? strengthSettingB,
    WaveFrame? wave,
  }) =>
      B0Payload(
        sequence: sequence ?? this.sequence,
        modeA: modeA ?? this.modeA,
        modeB: modeB ?? this.modeB,
        strengthSettingA: strengthSettingA ?? this.strengthSettingA,
        strengthSettingB: strengthSettingB ?? this.strengthSettingB,
        wave: wave ?? this.wave,
      );

  @override
  bool operator ==(Object other) =>
      other is B0Payload &&
      other.sequence == sequence &&
      other.modeA == modeA &&
      other.modeB == modeB &&
      other.strengthSettingA == strengthSettingA &&
      other.strengthSettingB == strengthSettingB &&
      other.wave == wave;

  @override
  int get hashCode => Object.hash(sequence, modeA, modeB, strengthSettingA, strengthSettingB, wave);

  @override
  String toString() =>
      'B0Payload(seq: $sequence, mode: ${modeA.name}/${modeB.name}, '
      'set: $strengthSettingA/$strengthSettingB, wave: $wave)';
}

/// BF 帧描述：通道强度软上限 + 两个平衡参数。共 7 字节。
///
/// ⚠️ 写入后立即生效且**无返回值**，设备也不向 App 回报当前值，
/// 因此每次重连都必须重新写入一次（见 `BleConnectionManager` 的连接后固定动作序列）。
///
/// 实现值相等是为了支持「配置没变就不重写 BF」的短路判断 ——
/// BF 每次写入设备都会闪一下指示灯，无谓重写不是无代价的。
@immutable
class BFConfig {
  const BFConfig({
    this.softLimitA = ChannelStrengthRange.defaultUserCap,
    this.softLimitB = ChannelStrengthRange.defaultUserCap,
    this.freqBalanceA = 0,
    this.freqBalanceB = 0,
    this.strengthBalanceA = 0,
    this.strengthBalanceB = 0,
  });

  /// 通道强度软上限，0–200。超出此范围的输入**不会修改**设备的既有软上限。
  final int softLimitA;
  final int softLimitB;

  /// 波形频率平衡参数（「频率平衡参数 1」），0–255。越大，低频波形冲击感越强。
  final int freqBalanceA;
  final int freqBalanceB;

  /// 波形强度平衡参数（「频率平衡参数 2」），0–255。越大，低频波形刺激越强。
  final int strengthBalanceA;
  final int strengthBalanceB;

  /// 用于「本项不修改软上限」的哨兵值：远大于 200，因此设备会忽略该项。
  static const int keepSoftLimitUnchanged = 0xFF;

  /// 由用户配置的强度上限派生的默认配置：两通道软上限与用户上限一致，平衡参数保持默认。
  factory BFConfig.fromUserCap(int userCap, {int freqBalance = 0, int strengthBalance = 0}) => BFConfig(
        softLimitA: userCap,
        softLimitB: userCap,
        freqBalanceA: freqBalance,
        freqBalanceB: freqBalance,
        strengthBalanceA: strengthBalance,
        strengthBalanceB: strengthBalance,
      );

  BFConfig copyWith({
    int? softLimitA,
    int? softLimitB,
    int? freqBalanceA,
    int? freqBalanceB,
    int? strengthBalanceA,
    int? strengthBalanceB,
  }) =>
      BFConfig(
        softLimitA: softLimitA ?? this.softLimitA,
        softLimitB: softLimitB ?? this.softLimitB,
        freqBalanceA: freqBalanceA ?? this.freqBalanceA,
        freqBalanceB: freqBalanceB ?? this.freqBalanceB,
        strengthBalanceA: strengthBalanceA ?? this.strengthBalanceA,
        strengthBalanceB: strengthBalanceB ?? this.strengthBalanceB,
      );

  @override
  bool operator ==(Object other) =>
      other is BFConfig &&
      other.softLimitA == softLimitA &&
      other.softLimitB == softLimitB &&
      other.freqBalanceA == freqBalanceA &&
      other.freqBalanceB == freqBalanceB &&
      other.strengthBalanceA == strengthBalanceA &&
      other.strengthBalanceB == strengthBalanceB;

  @override
  int get hashCode => Object.hash(softLimitA, softLimitB, freqBalanceA, freqBalanceB, strengthBalanceA, strengthBalanceB);

  @override
  String toString() => 'BFConfig(soft: $softLimitA/$softLimitB, '
      'freqBal: $freqBalanceA/$freqBalanceB, strBal: $strengthBalanceA/$strengthBalanceB)';
}

/// B1 回报消息（4 字节，经 0x150B Notify）。
@immutable
class B1Message {
  const B1Message({required this.sequence, required this.strengthA, required this.strengthB});

  /// 若本次强度变化由 B0 引起，等于该 B0 的序列号；否则为 0（例如用户拨动滚轮）。
  final int sequence;

  /// A 通道**当前实际**强度。
  final int strengthA;

  /// B 通道**当前实际**强度。
  final int strengthB;

  int strengthOf(ChannelId id) => id == ChannelId.a ? strengthA : strengthB;

  @override
  bool operator ==(Object other) =>
      other is B1Message && other.sequence == sequence && other.strengthA == strengthA && other.strengthB == strengthB;

  @override
  int get hashCode => Object.hash(sequence, strengthA, strengthB);

  @override
  String toString() => 'B1Message(seq: $sequence, A: $strengthA, B: $strengthB)';
}

/// B0 / BF 编码与 B1 / 电量解码。
///
/// 纯函数、无状态、不依赖 Flutter。六个来自协议文档的 HEX 样例已作为 golden 断言固化在
/// `test/core/protocol/coyote_frame_codec_test.dart` 中。
abstract final class CoyoteFrameCodec {
  /// 编码 B0 帧（20 字节）。
  ///
  /// 越界值的处理**刻意不同**，这是安全静音的实现基础：
  /// - 通道强度越界 → 写 0（协议规定「输入范围外的值均以 0 处理」）
  /// - 波形频率越界 → 写 0（0 不在 10–240 内，触发该通道整组作废）
  /// - 波形强度越界 → 写 101（不在 0–100 内，同样触发整组作废）
  static Uint8List encodeB0(B0Payload payload) {
    final bytes = Uint8List(CoyoteFrameLength.b0);
    bytes[0] = CoyoteCommand.b0;
    bytes[1] = ((payload.sequence & 0x0F) << 4) | (payload.packedMode & 0x0F);
    bytes[2] = normalizeChannelStrength(payload.strengthSettingA);
    bytes[3] = normalizeChannelStrength(payload.strengthSettingB);

    final a = payload.wave.a;
    final b = payload.wave.b;
    for (var i = 0; i < WaveSegmentsPerFrame.count; i++) {
      bytes[4 + i] = normalizeFreq(a.segmentAt(i).freq);
      bytes[8 + i] = normalizeWaveStrength(a.segmentAt(i).strength);
      bytes[12 + i] = normalizeFreq(b.segmentAt(i).freq);
      bytes[16 + i] = normalizeWaveStrength(b.segmentAt(i).strength);
    }
    return bytes;
  }

  /// 编码 BF 帧（7 字节）。
  static Uint8List encodeBF(BFConfig config) {
    final bytes = Uint8List(CoyoteFrameLength.bf);
    bytes[0] = CoyoteCommand.bf;
    bytes[1] = _normalizeSoftLimit(config.softLimitA);
    bytes[2] = _normalizeSoftLimit(config.softLimitB);
    bytes[3] = _normalizeBalance(config.freqBalanceA);
    bytes[4] = _normalizeBalance(config.freqBalanceB);
    bytes[5] = _normalizeBalance(config.strengthBalanceA);
    bytes[6] = _normalizeBalance(config.strengthBalanceB);
    return bytes;
  }

  /// 解码 B1。非 B1 头或长度不足 4 字节时返回 null。
  static B1Message? decodeB1(Uint8List data) {
    if (data.length < CoyoteFrameLength.b1) return null;
    if (data[0] != CoyoteCommand.b1) return null;
    return B1Message(sequence: data[1], strengthA: data[2], strengthB: data[3]);
  }

  /// 解码电量。返回原始字节值；电量语义由上层决定。
  static int? decodeBattery(Uint8List data) {
    if (data.length < CoyoteFrameLength.battery) return null;
    return data[0];
  }

  /// 从一帧 B0 中回读某通道的波形数据。用于测试断言、回放与「查看原始数据」。
  ///
  /// 回读时越界值保持原样（不做规范化），以便测试能观察到「该通道已被作废」。
  static ChannelBuffer decodeChannelBuffer(Uint8List frame, ChannelId channel) {
    if (frame.length < CoyoteFrameLength.b0) {
      throw ArgumentError.value(frame.length, 'frame.length', 'B0 帧长度必须为 ${CoyoteFrameLength.b0} 字节');
    }
    final freqOffset = channel == ChannelId.a ? 4 : 12;
    final strengthOffset = channel == ChannelId.a ? 8 : 16;
    return ChannelBuffer([
      for (var i = 0; i < WaveSegmentsPerFrame.count; i++)
        WaveSegment(freq: frame[freqOffset + i], strength: frame[strengthOffset + i]),
    ]);
  }

  /// 协议规定：通道强度输入范围外的值均以 0 处理。
  static int normalizeChannelStrength(int value) =>
      (value >= ChannelStrengthRange.min && value <= ChannelStrengthRange.max) ? value : 0;

  /// 波形频率越界时写 0（0 本身越界，因此会让整个通道作废）。
  static int normalizeFreq(int value) =>
      (value >= WaveFreqRange.min && value <= WaveFreqRange.max) ? value : 0;

  /// 波形强度越界时写 101（101 越界，因此会让整个通道作废）。
  static int normalizeWaveStrength(int value) =>
      (value >= WaveStrengthRange.min && value <= WaveStrengthRange.max) ? value : 101;

  /// 软上限越界时写哨兵值，设备会忽略该项从而保留既有软上限。
  static int _normalizeSoftLimit(int value) =>
      (value >= ChannelStrengthRange.min && value <= ChannelStrengthRange.max) ? value : BFConfig.keepSoftLimitUnchanged;

  /// 平衡参数本身的值域就是整个字节，任何 0–255 输入都合法（越界取 0）。
  static int _normalizeBalance(int value) => (value >= BalanceRange.min && value <= BalanceRange.max) ? value : 0;
}
