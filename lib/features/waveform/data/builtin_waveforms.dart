import 'package:meta/meta.dart';

import '../../../core/ble/ble_constants.dart';
import '../../../core/protocol/waveform_models.dart';
import '../domain/wave_spec.dart';

/// 官方内置波形（数据源：`docs/02-蓝牙协议与波形引擎规格.md` §7.4，源自协议文档附带示例）。
///
/// ## 为什么把逐帧数据写成常量表而不是「公式生成」
///
/// 内置波形是**体感基准**：用户在真机上用它和官方 App 对比，任何一点偏差都会被听/感觉到。
/// 公式生成意味着「数据 = 代码意图」，一旦公式或取整规则被改动，基准就悄悄漂移了；
/// 常量表则可以被逐字节断言钉死（见 `test/features/waveform/builtin_waveforms_test.dart`）。
///
/// 想调参派生变体，用 [specVariant]（它才是公式），两者职责分开。
///
/// ## 数据说明
///
/// `docs/02` 给的是**单通道**数据，因此 [frames] 里每帧只描述一个通道；
/// 另一通道由 `WaveformSynthesizer.fromBuiltin` 补成静音。
/// 每帧内 4 段（25ms × 4）恒为同值 —— 这是官方数据的形态。
///
/// ⚠️ **文档原注「呼吸 14 帧」与逐行数据不符**：逐行列出的是
/// `0,20,40,60,80,100,100,100` + `0 ×4` = **12 帧**。
/// 本表以**逐行数据为准**（它是可逐字节核对的那一份），
/// 因此 `durationMs` 是 1200ms 而不是 1400ms。发现体感不对时先核对这里。
enum BuiltinWaveform {
  /// 呼吸：频率恒为最低档，强度 0 → 100 缓升、保持、再归零。
  breathe(
    '呼吸',
    '强度 0→100 缓慢升降，频率恒定最低档，柔和绵长',
    <WaveSegment>[
      WaveSegment(freq: 10, strength: 0),
      WaveSegment(freq: 10, strength: 20),
      WaveSegment(freq: 10, strength: 40),
      WaveSegment(freq: 10, strength: 60),
      WaveSegment(freq: 10, strength: 80),
      WaveSegment(freq: 10, strength: 100),
      WaveSegment(freq: 10, strength: 100),
      WaveSegment(freq: 10, strength: 100),
      WaveSegment(freq: 10, strength: 0),
      WaveSegment(freq: 10, strength: 0),
      WaveSegment(freq: 10, strength: 0),
      WaveSegment(freq: 10, strength: 0),
    ],
  ),

  /// 潮汐：频率 10→42 推进，强度呈锯齿状的「涌起—回落」。
  tide(
    '潮汐',
    '频率在 10-42 由高到低推进，强度呈正弦起伏，层层推进',
    <WaveSegment>[
      WaveSegment(freq: 10, strength: 0),
      WaveSegment(freq: 11, strength: 16),
      WaveSegment(freq: 13, strength: 33),
      WaveSegment(freq: 14, strength: 50),
      WaveSegment(freq: 16, strength: 66),
      WaveSegment(freq: 18, strength: 83),
      WaveSegment(freq: 19, strength: 100),
      WaveSegment(freq: 21, strength: 92),
      WaveSegment(freq: 22, strength: 84),
      WaveSegment(freq: 24, strength: 76),
      WaveSegment(freq: 26, strength: 68),
      WaveSegment(freq: 26, strength: 0),
      WaveSegment(freq: 27, strength: 16),
      WaveSegment(freq: 29, strength: 33),
      WaveSegment(freq: 30, strength: 50),
      WaveSegment(freq: 32, strength: 66),
      WaveSegment(freq: 34, strength: 83),
      WaveSegment(freq: 35, strength: 100),
      WaveSegment(freq: 37, strength: 92),
      WaveSegment(freq: 38, strength: 84),
      WaveSegment(freq: 40, strength: 76),
      WaveSegment(freq: 42, strength: 68),
      WaveSegment(freq: 10, strength: 0),
    ],
  );

  const BuiltinWaveform(this.displayName, this.description, this.frames);

  final String displayName;
  final String description;

  /// 单通道逐帧数据（每帧 4 段同值）。
  final List<WaveSegment> frames;

  int get frameCount => frames.length;

  /// 时长按帧数推导，**不写死**：写死的那一刻就与数据不一致了。
  int get durationMs => frames.length * WaveSpecLimits.frameMs;

  /// 单通道逐帧的等值缓冲。
  ChannelBuffer bufferAt(int frameIndex) {
    final segment = frames[frameIndex.clamp(0, frames.length - 1)];
    return ChannelBuffer.uniform(freq: segment.freq, strength: segment.strength);
  }

  /// 参数化的「语义等价」版本 —— 用于「另存为变体」。
  ///
  /// ⚠️ **它不是逐字节等价的替代品**，只是把原数据的意图写成可调参数：
  /// - 呼吸：逐帧关键值（`keyframes`），因为「升—保持—切零」这条形状
  ///   无法用单个原语表达；调参后可改变上升步数、保持帧数与峰值。
  /// - 潮汐：按文档的语义描述写成 `freq: ramp 10→42` + `strength: sine(50, 50, 900ms)`。
  ///   正弦相位从 0 起（首帧为 50），与原数据的相位差 1/4 周期 ——
  ///   这正是它只能算「语义等价」的原因。
  WaveSpec specVariant({
    int seed = 0,
    int? peak,
    int riseSteps = 6,
    int holdFrames = 2,
    int tailFrames = 4,
  }) {
    switch (this) {
      case BuiltinWaveform.breathe:
        final top = (peak ?? WaveStrengthRange.max).clamp(WaveStrengthRange.min, WaveStrengthRange.max);
        final values = <int>[];
        for (var i = 0; i < riseSteps; i++) {
          values.add(riseSteps <= 1 ? top : (top * i / (riseSteps - 1)).round());
        }
        values.addAll(List<int>.filled(holdFrames, top));
        values.addAll(List<int>.filled(tailFrames, WaveStrengthRange.min));
        return WaveSpec(
          kind: WaveSpecKind.spec,
          name: displayName,
          seed: seed,
          durationMs: values.length * WaveSpecLimits.frameMs,
          channels: <ChannelId, ChannelSpec>{
            ChannelId.a: ChannelSpec(
              strength: CurveSpec.keyframes(values),
              freq: CurveSpec.plateau(WaveFreqRange.min),
            ),
            ChannelId.b: ChannelSpec.silentChannel,
          },
          description: description,
        );

      case BuiltinWaveform.tide:
        return WaveSpec(
          kind: WaveSpecKind.spec,
          name: displayName,
          seed: seed,
          durationMs: durationMs,
          channels: <ChannelId, ChannelSpec>{
            ChannelId.a: ChannelSpec(
              strength: const CurveSpec(
                type: CurveType.sine,
                center: 50,
                amplitude: 50,
                periodMs: 900,
              ),
              freq: const CurveSpec(type: CurveType.ramp, from: 10, to: 42),
            ),
            ChannelId.b: ChannelSpec.silentChannel,
          },
          description: description,
        );
    }
  }

  static BuiltinWaveform? byName(String name) {
    for (final waveform in values) {
      if (waveform.displayName == name || waveform.name == name) return waveform;
    }
    return null;
  }
}

/// 内置波形清单的快照，供「波形库」与 `list_builtin_waveforms` 工具共用。
@immutable
class BuiltinWaveformInfo {
  const BuiltinWaveformInfo({
    required this.waveform,
    required this.name,
    required this.durationMs,
    required this.style,
  });

  factory BuiltinWaveformInfo.of(BuiltinWaveform waveform) => BuiltinWaveformInfo(
        waveform: waveform,
        name: waveform.displayName,
        durationMs: waveform.durationMs,
        style: waveform.description,
      );

  final BuiltinWaveform waveform;
  final String name;
  final int durationMs;
  final String style;

  @override
  String toString() => 'BuiltinWaveformInfo($name, ${durationMs}ms)';
}
