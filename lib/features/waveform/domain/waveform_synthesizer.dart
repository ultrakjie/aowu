import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../../../core/ble/ble_constants.dart';
import '../../../core/ble/safety_guard.dart';
import '../../../core/protocol/waveform_models.dart';
import '../data/builtin_waveforms.dart';
import 'wave_spec.dart';

/// 合成结果。
///
/// ## 为什么不是直接返回 `WavePattern`
///
/// 因为**「被削减过」这件事必须能被上层知道**。用户把上限设成 50，
/// AI 却要了 85 时，模型需要在自己的回复里说明「已按你的上限削到 50」——
/// 这要求合成器把「请求值」与「实际值」都带出来，而不是悄悄改小。
@immutable
class SynthesisOutcome {
  const SynthesisOutcome({
    required this.pattern,
    this.clamped = false,
    this.requestedPeak = const <ChannelId, int>{},
    this.appliedPeak = const <ChannelId, int>{},
    this.notes = const <String>[],
  });

  final WavePattern pattern;

  /// 是否因安全上限被按比例削减。
  final bool clamped;

  /// 削减前各通道的强度峰值。
  final Map<ChannelId, int> requestedPeak;

  /// 削减后各通道的强度峰值（= 实际下发值）。
  final Map<ChannelId, int> appliedPeak;

  /// 面向模型/用户的说明（例如「A 通道峰值 85 已按上限 50 削减」）。
  final List<String> notes;

  int peakOf(ChannelId id) => appliedPeak[id] ?? 0;

  @override
  String toString() => 'SynthesisOutcome(${pattern.name}, ${pattern.frameCount} 帧, clamped: $clamped)';
}

/// 波形合成器：把 [WaveSpec] / 段列表 / 内置波形统一落成 [WavePattern]。
///
/// ## 三条轨道，一个出口
///
/// 语义化 spec（模型推荐路径）、直写 raw 段、官方内置波形 —— 三者的差别只在
/// **怎么得到逐帧数据**，之后的安全处理与下发链路完全一致。因此它们共用本类，
/// 而不是各自实现一遍夹紧。
///
/// ## 确定性
///
/// 展开只用 `math.Random(seed)`，不读时钟、不读环境。**同 seed + 同 spec
/// → 逐帧完全一致**，这是「AI「给我来点像雨点一样的」可以复现」的全部依据。
abstract final class WaveformSynthesizer {
  /// 拟合原语时允许的平均绝对误差上限。
  ///
  /// 超过它就认为「这个原语表达不了」，回退到 `keyframes`。
  /// 选 5 而不是更小，是因为强度是 0–100 的整数：肉眼与体感都区分不出 5 以内的差别，
  /// 而阈值太紧会让几乎所有真实波形都退化成 keyframes（失去「可调参」的意义）。
  static const int fitTolerance = 5;

  /// 频率的关键帧拟合容差（频率是编码值，刻度更粗）。
  static const int freqFitTolerance = 4;

  /// spec 轨展开。
  static SynthesisOutcome synthesize(WaveSpec spec, {required SafetyGuard guard}) =>
      _finish(
        frames: _expandSpec(spec),
        name: spec.name,
        source: WavePatternSource.ai,
        description: spec.description,
        seed: spec.seed,
        guard: guard,
      );

  /// raw 段列表 → 波形。
  ///
  /// - 段数超 [WaveSpecLimits.maxRawSegments] 直接截断（防 token 滥用）
  /// - 每 4 段一帧，不足的通道尾部补 [WaveSegment.padding]（该通道整组作废 → 静音）
  static SynthesisOutcome fromSegments(
    String name,
    Map<ChannelId, List<WaveSegment>> segments, {
    SafetyGuard? guard,
    WavePatternSource source = WavePatternSource.manual,
    String? description,
    int? seed,
  }) {
    final trimmed = <ChannelId, List<WaveSegment>>{};
    var longest = 0;
    for (final id in ChannelId.values) {
      final raw = segments[id] ?? const <WaveSegment>[];
      final sliced = raw.length > WaveSpecLimits.maxRawSegments
          ? raw.sublist(0, WaveSpecLimits.maxRawSegments)
          : raw;
      trimmed[id] = sliced;
      if (sliced.length > longest) longest = sliced.length;
    }
    if (longest == 0) {
      return _finish(
        frames: const <WaveFrame>[],
        name: name,
        source: source,
        description: description,
        seed: seed,
        guard: guard,
      );
    }

    final frameCount = (longest / WaveSegmentsPerFrame.count).ceil();
    final frames = <WaveFrame>[];
    for (var i = 0; i < frameCount; i++) {
      final start = i * WaveSegmentsPerFrame.count;
      frames.add(
        WaveFrame(
          a: ChannelBuffer.fromSegments(_slice(trimmed[ChannelId.a]!, start)),
          b: ChannelBuffer.fromSegments(_slice(trimmed[ChannelId.b]!, start)),
        ),
      );
    }

    return _finish(
      frames: frames,
      name: name,
      source: source,
      description: description,
      seed: seed,
      guard: guard,
    );
  }

  static List<WaveSegment> _slice(List<WaveSegment> segments, int start) {
    if (start >= segments.length) return const <WaveSegment>[];
    final end = math.min(start + WaveSegmentsPerFrame.count, segments.length);
    return segments.sublist(start, end);
  }

  /// 官方内置波形 → 波形（另一通道静音）。
  static SynthesisOutcome fromBuiltin(
    BuiltinWaveform waveform, {
    ChannelId channel = ChannelId.a,
    int loopCount = 1,
    SafetyGuard? guard,
  }) {
    final loops = loopCount < 1 ? 1 : loopCount;
    final frames = <WaveFrame>[];
    for (var loop = 0; loop < loops; loop++) {
      for (var i = 0; i < waveform.frameCount; i++) {
        frames.add(WaveFrame.muted.withChannel(channel, waveform.bufferAt(i)));
      }
    }
    return _finish(
      frames: frames,
      name: waveform.displayName,
      source: WavePatternSource.builtin,
      description: waveform.description,
      seed: null,
      guard: guard,
    );
  }

  /// 反向推断：从一条已有波形拟合出 spec（「另存为变体」用）。
  ///
  /// ## 策略
  ///
  /// 逐帧取峰强度与频率下界，依次尝试 `plateau` → `ramp` → `sine`，
  /// 取平均绝对误差最小且落在 [fitTolerance] 内的那个；都不满足则用 `keyframes`。
  ///
  /// **`keyframes` 兜底不是妥协，而是必然**：原语集合表达不了任意形状，
  /// 而「另存为变体」需要的是**忠实**，不是漂亮。误差为零的兜底
  /// 远好于一个看起来参数优雅、实际走形的拟合。
  static WaveSpec inferSpec(
    WavePattern pattern, {
    String? name,
    int? seed,
    ChannelId channel = ChannelId.a,
  }) {
    final frames = pattern.frames;
    final channels = <ChannelId, ChannelSpec>{};

    for (final id in ChannelId.values) {
      if (frames.isEmpty || frames.every((f) => f.channel(id).isSilenced)) {
        channels[id] = ChannelSpec.silentChannel;
        continue;
      }
      final strengths = <int>[
        for (final frame in frames)
          frame.channel(id).isSilenced
              ? WaveStrengthRange.min
              : frame.channel(id).peakStrength.clamp(WaveStrengthRange.min, WaveStrengthRange.max),
      ];
      final freqs = <int>[
        for (final frame in frames)
          frame.channel(id).isSilenced
              ? WaveFreqRange.min
              : frame.channel(id).minFreq.clamp(WaveFreqRange.min, WaveFreqRange.max),
      ];

      channels[id] = ChannelSpec(
        strength: _fitCurve(
          strengths,
          lower: WaveStrengthRange.min,
          upper: WaveStrengthRange.max,
          tolerance: fitTolerance,
        ),
        freq: _fitCurve(
          freqs,
          lower: WaveFreqRange.min,
          upper: WaveFreqRange.max,
          tolerance: freqFitTolerance,
          allowSine: false,
        ),
      );
    }

    return WaveSpec(
      kind: WaveSpecKind.spec,
      name: name ?? pattern.name,
      seed: seed ?? pattern.seed ?? 0,
      durationMs: math.max(
        WaveSpecLimits.minDurationMs,
        frames.length * WaveSpecLimits.frameMs,
      ),
      channels: channels,
      description: pattern.description,
    );
  }

  /// 在几种原语里挑拟合误差最小的；都不达标就用 `keyframes`。
  static CurveSpec _fitCurve(
    List<int> values, {
    required int lower,
    required int upper,
    required int tolerance,
    bool allowSine = true,
  }) {
    if (values.isEmpty) return CurveSpec.keyframes(const <int>[]);

    final first = values.first;
    if (values.every((v) => v == first)) return CurveSpec.plateau(first);

    CurveSpec? best;
    var bestError = double.infinity;

    void consider(CurveSpec candidate, double error) {
      if (error < bestError) {
        bestError = error;
        best = candidate;
      }
    }

    // 线性拟合（最小二乘）
    final n = values.length;
    final meanX = (n - 1) / 2;
    final meanY = values.reduce((a, b) => a + b) / n;
    var numerator = 0.0;
    var denominator = 0.0;
    for (var i = 0; i < n; i++) {
      numerator += (i - meanX) * (values[i] - meanY);
      denominator += (i - meanX) * (i - meanX);
    }
    if (denominator > 0) {
      final slope = numerator / denominator;
      final intercept = meanY - slope * meanX;
      var error = 0.0;
      for (var i = 0; i < n; i++) {
        error += ((intercept + slope * i) - values[i]).abs();
      }
      error /= n;
      consider(
        CurveSpec.ramp(
          from: intercept.round().clamp(lower, upper),
          to: (intercept + slope * (n - 1)).round().clamp(lower, upper),
        ),
        error,
      );
    }

    if (allowSine) {
      final minValue = values.reduce(math.min);
      final maxValue = values.reduce(math.max);
      final center = ((minValue + maxValue) / 2).round();
      final amplitude = ((maxValue - minValue) / 2).round();
      // 周期候选：由「极值间距」推出（一个完整周期 ≈ 2 倍相邻极值间距）
      final extrema = <int>[];
      for (var i = 1; i < n - 1; i++) {
        final previous = values[i - 1];
        final current = values[i];
        final next = values[i + 1];
        if ((current - previous) * (next - current) < 0) extrema.add(i);
      }
      final candidates = <int>{};
      if (extrema.length >= 2) {
        for (var i = 1; i < extrema.length; i++) {
          candidates.add((extrema[i] - extrema[i - 1]) * 2);
        }
      }
      candidates.add(n);
      for (final periodFrames in candidates) {
        final periodMs = periodFrames * WaveSpecLimits.frameMs;
        if (periodMs < 200) continue;
        var error = 0.0;
        for (var i = 0; i < n; i++) {
          final sampled = center +
              (amplitude * math.sin(2 * math.pi * (i * WaveSpecLimits.frameMs) / periodMs)).round();
          error += (sampled - values[i]).abs();
        }
        error /= n;
        consider(
          CurveSpec.sine(center: center, amplitude: amplitude, periodMs: periodMs),
          error,
        );
      }
    }

    if (best != null && bestError <= tolerance) return best!;
    return CurveSpec.keyframes(values);
  }

  // ------------------------------------------------------------------ 内部

  static List<WaveFrame> _expandSpec(WaveSpec spec) {
    final frameCount = spec.frameCount;
    final totalMs = frameCount * WaveSpecLimits.frameMs;
    final frames = <WaveFrame>[];

    // A / B 各一个独立 PRNG：同 seed 下两通道互不干扰，也不会因为
    // 「A 消耗的随机数个数随参数变化」而让 B 的序列漂移。
    final samplers = <ChannelId, _ChannelSampler>{
      for (final id in ChannelId.values)
        id: _ChannelSampler(
          spec: id == ChannelId.a ? spec.channelSpec(ChannelId.a) : spec.channelSpec(ChannelId.b),
          seed: spec.seed + id.index,
          totalMs: totalMs,
        ),
    };

    final segmentMs = WaveSegmentsPerFrame.segmentDuration.inMilliseconds;
    for (var frameIndex = 0; frameIndex < frameCount; frameIndex++) {
      final buffers = <ChannelId, ChannelBuffer>{};
      for (final id in ChannelId.values) {
        final sampler = samplers[id]!;
        if (sampler.isSilent) {
          buffers[id] = ChannelBuffer.muted;
          continue;
        }
        final segments = <WaveSegment>[];
        for (var s = 0; s < WaveSegmentsPerFrame.count; s++) {
          final atMs = frameIndex * WaveSpecLimits.frameMs + s * segmentMs;
          segments.add(
            WaveSegment(
              freq: sampler.freqAt(atMs),
              strength: sampler.strengthAt(atMs),
            ),
          );
        }
        buffers[id] = ChannelBuffer(segments);
      }
      frames.add(WaveFrame(a: buffers[ChannelId.a]!, b: buffers[ChannelId.b]!));
    }
    return frames;
  }

  /// 统一收尾：按安全上限削减 + 打包成 [WavePattern]。
  static SynthesisOutcome _finish({
    required List<WaveFrame> frames,
    required String name,
    required WavePatternSource source,
    required SafetyGuard? guard,
    String? description,
    int? seed,
  }) {
    final requested = <ChannelId, int>{};
    final applied = <ChannelId, int>{};
    final notes = <String>[];
    var clamped = false;
    var output = frames;

    for (final id in ChannelId.values) {
      final requestedPeak = _peakOf(frames, id);
      requested[id] = requestedPeak;
      // 波形强度（0–100）与通道强度共用同一个上限来源：用户设定的天花板。
      // 两者尺度不同，取更严的那个（min 到 100）只会更安全。
      final cap = guard == null
          ? WaveStrengthRange.max
          : math.min(guard.effectiveCap(id), WaveStrengthRange.max);

      if (requestedPeak > cap && requestedPeak > 0) {
        clamped = true;
        final factor = cap / requestedPeak;
        output = output.map((frame) => frame.withChannel(id, _scale(frame.channel(id), factor))).toList();
        notes.add(
          '${id.label}波形强度峰值 $requestedPeak 已按上限 $cap 等比例削减',
        );
        applied[id] = _peakOf(output, id);
      } else {
        applied[id] = requestedPeak;
      }
    }

    return SynthesisOutcome(
      pattern: WavePattern(
        id: _contentId(name, seed, output),
        name: name,
        source: source,
        frames: List<WaveFrame>.unmodifiable(output),
        description: description,
        seed: seed,
      ),
      clamped: clamped,
      requestedPeak: requested,
      appliedPeak: applied,
      notes: List<String>.unmodifiable(notes),
    );
  }

  /// 由**内容**推导 id（FNV-1a 32 位）。
  ///
  /// ## 为什么不是随机 id
  ///
  /// 「同 seed + 同 spec 两次合成 → 完全同一条波形」是本模块对外的承诺。
  /// 若 id 随机，这句话就只在「帧数据」层面成立、在「对象」层面不成立：
  /// 波形库会堆出两条内容一模一样、只有 id 不同的重复项。
  /// 内容哈希把 id 一并纳入可复现的范围，顺带让
  /// [WaveformLibraryController.add] 的「按 id 去重」自动合并重复保存。
  ///
  /// 用的是**帧字节**而不是 spec 文本：spec 不同但展开结果相同（例如
  /// `plateau(85)` 被上限削到 50 与 `plateau(50)`）应当被视为同一条波形。
  static String _contentId(String name, int? seed, List<WaveFrame> frames) {
    var hash = 0x811c9dc5;
    void mix(int byte) {
      hash = ((hash ^ (byte & 0xff)) * 0x01000193) & 0xffffffff;
    }

    for (final unit in name.codeUnits) {
      mix(unit);
      mix(unit >> 8);
    }
    final seedValue = seed ?? 0;
    mix(seedValue);
    mix(seedValue >> 8);
    mix(frames.length);
    mix(frames.length >> 8);
    for (final frame in frames) {
      for (final buffer in <ChannelBuffer>[frame.a, frame.b]) {
        for (var i = 0; i < WaveSegmentsPerFrame.count; i++) {
          final segment = buffer.segmentAt(i);
          mix(segment.freq);
          mix(segment.strength);
        }
      }
    }
    return 'wave_${hash.toRadixString(16).padLeft(8, '0')}';
  }

  static int _peakOf(List<WaveFrame> frames, ChannelId id) {
    if (frames.isEmpty) return 0;
    return frames.map((f) => f.channel(id).peakStrength).reduce(math.max);
  }

  /// 等比例缩放通道强度。
  ///
  /// **缩放而不是逐值截断**：`0→85` 的渐变被截到 50 会变成「升到 50 后卡住」，
  /// 形状被破坏；等比例缩放得到 `0→50`，节奏与手感都还在。
  /// 削减是用户自己设的上限造成的，不该顺手把波形也削变形。
  static ChannelBuffer _scale(ChannelBuffer buffer, double factor) =>
      buffer.mapSegments(
        (_, segment) => WaveSegment(
          freq: segment.freq,
          strength: (segment.strength * factor).round().clamp(
                WaveStrengthRange.min,
                WaveStrengthRange.max,
              ),
        ),
      );
}

/// 单通道采样器：把包络 + 频率轨迹 + 节奏展开成逐段值。
class _ChannelSampler {
  _ChannelSampler({required ChannelSpec spec, required int seed, required int totalMs})
      : _envelope = _CurveEvaluator(
          spec: spec.strength ?? const CurveSpec(type: CurveType.plateau, value: 0),
          seed: seed,
          lower: WaveStrengthRange.min,
          upper: WaveStrengthRange.max,
          totalMs: totalMs,
        ),
        _freq = _CurveEvaluator(
          spec: spec.freq ?? const CurveSpec(type: CurveType.plateau, value: WaveFreqRange.min),
          seed: seed + 977,
          lower: WaveFreqRange.min,
          upper: WaveFreqRange.max,
          totalMs: totalMs,
        ),
        _rhythm = spec.rhythm,
        _silent = spec.silent;

  final _CurveEvaluator _envelope;
  final _CurveEvaluator _freq;
  final RhythmSpec _rhythm;
  final bool _silent;

  bool get isSilent => _silent;

  int freqAt(int atMs) => _freq.sampleAt(atMs);

  /// 静默段（节奏的 gap）强度取 0 —— 频率照常采样，因为频率不构成输出。
  int strengthAt(int atMs) {
    if (!_rhythm.isBurstingAt(atMs)) return WaveStrengthRange.min;
    return _envelope.sampleAt(atMs);
  }
}

/// 单个曲线原语的求值器。
///
/// 有状态的部分只有 `random_walk`（需要记住当前值与上次换值时刻），
/// 而它必须**按时间顺序**求值 —— 因此调用方只能顺序推进，不能随机访问。
/// 这一点与「统计/预览」类需求天然冲突，好在波形展开本来就是顺序的。
class _CurveEvaluator {
  _CurveEvaluator({
    required this.spec,
    required int seed,
    required this.lower,
    required this.upper,
    required this.totalMs,
  }) : _rng = math.Random(seed);

  final CurveSpec spec;
  final int lower;
  final int upper;
  final int totalMs;
  final math.Random _rng;

  int _walkValue = 0;
  int _lastWalkAtMs = -1;

  int sampleAt(int atMs) {
    var value = _baseAt(atMs);
    final jitter = spec.jitter;
    if (jitter > 0) {
      value += _rng.nextInt(2 * jitter + 1) - jitter;
    }
    return value.clamp(lower, upper);
  }

  int _baseAt(int atMs) {
    switch (spec.type) {
      case CurveType.plateau:
        return spec.value ?? lower;

      case CurveType.ramp:
        final segmentMs = WaveSegmentsPerFrame.segmentDuration.inMilliseconds;
        final span = math.max(1, totalMs - segmentMs);
        final progress = (atMs / span).clamp(0.0, 1.0);
        final from = spec.from ?? lower;
        final to = spec.to ?? upper;
        return from + ((to - from) * progress).round();

      case CurveType.pulse:
        final period = spec.periodMs ?? 1000;
        if (period <= 0) return spec.high ?? upper;
        final duty = spec.duty.clamp(0.0, 1.0);
        final phase = atMs % period;
        return phase < period * duty ? (spec.high ?? upper) : (spec.low ?? lower);

      case CurveType.sine:
        final period = spec.periodMs ?? 1000;
        if (period <= 0) return spec.center ?? lower;
        final center = spec.center ?? lower;
        final amplitude = spec.amplitude ?? 0;
        final radians = 2 * math.pi * atMs / period;
        return center + (amplitude * math.sin(radians)).round();

      case CurveType.randomWalk:
        final minValue = spec.min ?? lower;
        final maxValue = spec.max ?? upper;
        if (_lastWalkAtMs < 0) {
          _walkValue = (spec.from ?? ((minValue + maxValue) ~/ 2)).clamp(minValue, maxValue);
          _lastWalkAtMs = atMs;
          return _walkValue;
        }
        final hold = spec.holdMs ?? 200;
        if (atMs - _lastWalkAtMs >= hold) {
          _lastWalkAtMs = atMs;
          final step = math.max(1, spec.step);
          _walkValue =
              (_walkValue + _rng.nextInt(2 * step + 1) - step).clamp(minValue, maxValue);
        }
        return _walkValue;

      case CurveType.chaotic:
        final minValue = spec.min ?? lower;
        final maxValue = spec.max ?? upper;
        if (maxValue <= minValue) return minValue;
        return minValue + _rng.nextInt(maxValue - minValue + 1);

      case CurveType.keyframes:
        if (spec.values.isEmpty) return lower;
        final index = (atMs ~/ WaveSpecLimits.frameMs).clamp(0, spec.values.length - 1);
        return spec.values[index];
    }
  }
}
