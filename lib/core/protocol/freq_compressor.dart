import '../ble/ble_constants.dart';

/// 波形频率的双向换算。
///
/// 人体对频率的细微变化不敏感，因此协议把「波形频率（ms）」压缩成 10–240 的编码值，
/// 既压缩了数据长度，也避免了无意义的精度。
///
/// 正压算法完全取自协议文档：
/// ```
/// 10..100   → 恒等
/// 101..600  → (v - 100) / 5 + 100
/// 601..1000 → (v - 600) / 10 + 200
/// 其他      → 10
/// ```
abstract final class FreqCompressor {
  /// 人读波形频率（10–1000 ms）→ 设备编码值（10–240）。
  ///
  /// 这是一个**非单射**映射：`compress(100) == compress(101) == 100`。
  static int compress(int humanFreq) {
    if (humanFreq >= WaveFreqRange.humanMin && humanFreq <= 100) {
      return humanFreq;
    }
    if (humanFreq >= 101 && humanFreq <= 600) {
      return (humanFreq - 100) ~/ 5 + 100;
    }
    if (humanFreq >= 601 && humanFreq <= WaveFreqRange.humanMax) {
      return (humanFreq - 600) ~/ 10 + 200;
    }
    // 协议规定的兜底值
    return WaveFreqRange.min;
  }

  /// 设备编码值（10–240）→ 近似的波形频率，单位毫秒。
  ///
  /// 仅用于 UI 展示，不参与任何编码路径。
  static double periodMs(int deviceFreq) {
    if (deviceFreq >= 10 && deviceFreq <= 100) {
      return deviceFreq.toDouble();
    }
    if (deviceFreq > 100 && deviceFreq <= 200) {
      return (deviceFreq - 100) * 5 + 100;
    }
    if (deviceFreq > 200 && deviceFreq <= WaveFreqRange.max) {
      return (deviceFreq - 200) * 10 + 600;
    }
    return 10;
  }

  /// 设备编码值 → 近似的脉冲频率（Hz）。
  static double approximateHz(int deviceFreq) {
    final ms = periodMs(deviceFreq);
    if (ms <= 0) return 0;
    return 1000 / ms;
  }

  /// 用人类可读的档位描述该频率的体感特征。
  ///
  /// 刻意只给四档，因为人体对频率的细分感知本就不敏感，
  /// 给出「≈37.4Hz」这类精确数字反而会造成错误预期。
  static String label(int deviceFreq) {
    final ms = periodMs(deviceFreq);
    final band = switch (ms) {
      < 30 => '高频',
      < 150 => '中频',
      < 600 => '低频',
      _ => '极低频',
    };
    final hz = approximateHz(deviceFreq);
    final hzText = hz >= 10 ? hz.toStringAsFixed(0) : hz.toStringAsFixed(1);
    return '$band（≈${hzText}Hz）';
  }
}
