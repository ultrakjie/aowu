import 'package:meta/meta.dart';

import '../../../core/ble/ble_constants.dart';
import '../../../core/error/app_failure.dart';
import '../../../core/error/result.dart';
import '../../../core/protocol/waveform_models.dart';
import '../../../core/utils/json_coerce.dart';

/// 波形参数的上限/下限。**集中在此**，避免「校验用一套、夹紧用另一套」。
abstract final class WaveSpecLimits {
  static const int minDurationMs = 100;
  static const int maxDurationMs = 30000;

  /// 一帧 100ms，因此时长必须是 100 的整数倍（不足向上取整）。
  static const int frameMs = 100;

  /// raw 轨段数上限（1200 段 = 300 帧 = 30 秒）。
  ///
  /// 这个上限不只是「防 token 滥用」：它同时是 `WavePattern` 的时长约束，
  /// 超过之后循环播放会与安全层的会话超时打架。
  static const int maxRawSegments = 1200;

  static const int maxFrames = maxRawSegments ~/ WaveSegmentsPerFrame.count;

  /// keyframes 原语的关键帧数量上限（与帧数上限一致）。
  static const int maxKeyframes = maxFrames;
}

/// 曲线原语类型。波形强度包络与频率轨迹**共用同一套原语**，
/// 区别只在取值域（强度 0–100，频率 `FreqMode.raw` 下 10–240）。
enum CurveType {
  /// 恒定值
  plateau('plateau'),

  /// 线性渐变
  ramp('ramp'),

  /// 周期性跳变
  pulse('pulse'),

  /// 正弦调制
  sine('sine'),

  /// 有界随机游走（每 `hold_ms` 换一次值）
  randomWalk('random_walk'),

  /// 每 25ms 独立均匀随机 —— 最「混沌」
  chaotic('chaotic'),

  /// 逐帧关键值（帧粒度，帧内 4 段保持同值）。
  ///
  /// 这一档不是给模型手写的，而是 [WaveformSynthesizer.inferSpec] 的兜底：
  /// 当波形无法被上面的原语拟合时，关键帧是**唯一能如实表达**的形式
  /// （「另存为变体」正需要它）。
  keyframes('keyframes');

  const CurveType(this.wireName);

  /// JSON 中的字面量。刻意与 `name` 分离：Dart 侧用 camelCase，
  /// 线上协议用 snake_case，两者各自符合各自的惯例。
  final String wireName;

  static CurveType? fromWire(Object? value) {
    final text = JsonCoerce.asString(value);
    if (text == null) return null;
    for (final type in values) {
      if (type.wireName == text) return type;
    }
    // LLM 常见同义词兜底：type 是无法识别的枚举值会让 CurveSpec 整个为 null，
    // 进而把「一根曲线写错」放大成「整份 spec 被拒」。宽容别名让模型能自纠。
    final key = text.trim().toLowerCase().replaceAll(RegExp(r'[\s_\-]'), '');
    const aliases = <String, CurveType>{
      'constant': CurveType.plateau,
      'const': CurveType.plateau,
      'flat': CurveType.plateau,
      'hold': CurveType.plateau,
      'steady': CurveType.plateau,
      'linear': CurveType.ramp,
      'line': CurveType.ramp,
      'fade': CurveType.ramp,
      'gradient': CurveType.ramp,
      'rampup': CurveType.ramp,
      'rampdown': CurveType.ramp,
      'square': CurveType.pulse,
      'squarewave': CurveType.pulse,
      'pulsewave': CurveType.pulse,
      'pulsetrain': CurveType.pulse,
      'train': CurveType.pulse,
      'sin': CurveType.sine,
      'sinus': CurveType.sine,
      'sinusoidal': CurveType.sine,
      'sinewave': CurveType.sine,
      'wave': CurveType.sine,
      'random': CurveType.randomWalk,
      'randomwalk': CurveType.randomWalk,
      'walk': CurveType.randomWalk,
      'noise': CurveType.chaotic,
      'chaos': CurveType.chaotic,
      'static': CurveType.chaotic,
      'keyframe': CurveType.keyframes,
      'frames': CurveType.keyframes,
    };
    return aliases[key];
  }
}

/// 一条曲线（包络或频率轨迹）的参数化描述。
///
/// 刻意用**一个类 + 可选参数**而不是六个子类：
/// 参数表直接对应 JSON Schema 的 `properties`，`fromJson` 只需一处，
/// 新增原语时不会漏掉某个子类的解析分支。
@immutable
class CurveSpec {
  const CurveSpec({
    required this.type,
    this.value,
    this.from,
    this.to,
    this.jitter = 0,
    this.low,
    this.high,
    this.periodMs,
    this.duty = 0.5,
    this.center,
    this.amplitude,
    this.min,
    this.max,
    this.step = 4,
    this.holdMs,
    this.values = const <int>[],
  });

  final CurveType type;

  /// `plateau` 的恒定值。
  final int? value;

  /// `ramp` 的起止值。
  final int? from;
  final int? to;

  /// 叠加在采样值上的 ± 随机扰动（0 表示无扰动）。
  final int jitter;

  /// `pulse` 的低/高电平。
  final int? low;
  final int? high;

  /// `pulse` 周期与占空比，`sine` 周期。
  final int? periodMs;
  final double duty;

  /// `sine` 的中心与振幅。
  final int? center;
  final int? amplitude;

  /// `random_walk` / `chaotic` 的有界区间。
  final int? min;
  final int? max;

  /// `random_walk` 单步最大变化量与换值间隔。
  final int step;
  final int? holdMs;

  /// `keyframes` 的逐帧值。
  final List<int> values;

  factory CurveSpec.plateau(int value) => CurveSpec(type: CurveType.plateau, value: value);

  factory CurveSpec.ramp({required int from, required int to, int jitter = 0}) =>
      CurveSpec(type: CurveType.ramp, from: from, to: to, jitter: jitter);

  factory CurveSpec.sine({required int center, required int amplitude, required int periodMs}) =>
      CurveSpec(type: CurveType.sine, center: center, amplitude: amplitude, periodMs: periodMs);

  factory CurveSpec.pulse({
    required int low,
    required int high,
    required int periodMs,
    double duty = 0.5,
  }) =>
      CurveSpec(type: CurveType.pulse, low: low, high: high, periodMs: periodMs, duty: duty);

  factory CurveSpec.randomWalk({
    required int min,
    required int max,
    int step = 4,
    int holdMs = 200,
  }) =>
      CurveSpec(type: CurveType.randomWalk, min: min, max: max, step: step, holdMs: holdMs);

  factory CurveSpec.chaotic({required int min, required int max}) =>
      CurveSpec(type: CurveType.chaotic, min: min, max: max);

  factory CurveSpec.keyframes(List<int> values) =>
      CurveSpec(type: CurveType.keyframes, values: List<int>.unmodifiable(values));

  /// 解析失败返回 `null`（由调用方决定是拒绝整份 spec 还是回落默认）。
  static CurveSpec? fromJson(Object? source) {
    final json = JsonCoerce.asMap(source);
    if (json == null) return null;
    final type = CurveType.fromWire(json['type']);
    if (type == null) return null;

    return CurveSpec(
      type: type,
      value: JsonCoerce.asInt(json['value']),
      from: JsonCoerce.asInt(json['from']),
      to: JsonCoerce.asInt(json['to']),
      jitter: JsonCoerce.asIntOr(json['jitter'], 0),
      low: JsonCoerce.asInt(json['low']),
      high: JsonCoerce.asInt(json['high']),
      periodMs: JsonCoerce.asInt(json['period_ms']),
      duty: JsonCoerce.asDoubleOr(json['duty'], 0.5),
      center: JsonCoerce.asInt(json['center']),
      amplitude: JsonCoerce.asInt(json['amplitude']),
      min: JsonCoerce.asInt(json['min']),
      max: JsonCoerce.asInt(json['max']),
      step: JsonCoerce.asIntOr(json['step'], 4),
      holdMs: JsonCoerce.asInt(json['hold_ms']),
      values: _intList(json['values']),
    );
  }

  static List<int> _intList(Object? source) {
    if (source is! List) return const <int>[];
    final out = <int>[];
    for (final element in source) {
      final parsed = JsonCoerce.asInt(element);
      if (parsed != null) out.add(parsed);
    }
    return List<int>.unmodifiable(out);
  }

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{'type': type.wireName};
    void put(String key, Object? v) {
      if (v != null) json[key] = v;
    }

    put('value', value);
    put('from', from);
    put('to', to);
    if (jitter != 0) json['jitter'] = jitter;
    put('low', low);
    put('high', high);
    put('period_ms', periodMs);
    if (duty != 0.5) json['duty'] = duty;
    put('center', center);
    put('amplitude', amplitude);
    put('min', min);
    put('max', max);
    if (type == CurveType.randomWalk) {
      json['step'] = step;
      put('hold_ms', holdMs);
    }
    if (values.isNotEmpty) json['values'] = values;
    return json;
  }

  /// 面向模型的自然语言描述（工具回填与「另存为变体」都用它）。
  String describe() {
    switch (type) {
      case CurveType.plateau:
        return '恒定 ${value ?? 0}';
      case CurveType.ramp:
        return '${from ?? 0} → ${to ?? 0}${jitter > 0 ? '（±$jitter）' : ''}';
      case CurveType.pulse:
        return '在 ${low ?? 0} / ${high ?? 0} 之间跳变，周期 ${periodMs ?? 0}ms，占空比 ${(duty * 100).round()}%';
      case CurveType.sine:
        return '正弦：中心 ${center ?? 0}，振幅 ${amplitude ?? 0}，周期 ${periodMs ?? 0}ms';
      case CurveType.randomWalk:
        return '在 ${min ?? 0}~${max ?? 0} 间游走，每步 ≤$step，每 ${holdMs ?? 0}ms 换值';
      case CurveType.chaotic:
        return '在 ${min ?? 0}~${max ?? 0} 间逐段随机';
      case CurveType.keyframes:
        return '逐帧关键值（${values.length} 帧）';
    }
  }

  /// 校验自身与 [lower]/[upper] 取值域是否自洽。返回面向用户的错误说明（空表示合法）。
  List<String> issues({required int lower, required int upper}) {
    final out = <String>[];
    void checkValue(String field, int? v) {
      if (v != null && (v < lower || v > upper)) {
        out.add('$field=$v 超出允许区间 $lower~$upper');
      }
    }

    switch (type) {
      case CurveType.plateau:
        if (value == null) out.add('plateau 缺少 value');
        checkValue('value', value);
      case CurveType.ramp:
        if (from == null || to == null) out.add('ramp 需要 from 与 to');
        checkValue('from', from);
        checkValue('to', to);
      case CurveType.pulse:
        if (low == null || high == null) out.add('pulse 需要 low 与 high');
        checkValue('low', low);
        checkValue('high', high);
        if ((periodMs ?? 0) < 100) out.add('pulse 的 period_ms 至少为 100');
        if (duty <= 0 || duty >= 1) out.add('pulse 的 duty 必须落在 0~1 开区间');
      case CurveType.sine:
        if (center == null || amplitude == null) out.add('sine 需要 center 与 amplitude');
        checkValue('center', center);
        if ((periodMs ?? 0) < 100) out.add('sine 的 period_ms 至少为 100');
        // 中心 ± 振幅越界**不算错误**：合成器会把采样结果夹到取值域。
        // 这里只拦「振幅为负」这种无意义输入。
        if ((amplitude ?? 0) < 0) out.add('sine 的 amplitude 不能为负');
      case CurveType.randomWalk:
      case CurveType.chaotic:
        // 实例字段不会被提升，必须先落到局部变量再判断 ——
        // `min != null && min > max` 在 Dart 里编译不过（字段不做 null 提升）。
        final lo = min;
        final hi = max;
        if (lo == null || hi == null) out.add('${type.wireName} 需要 min 与 max');
        checkValue('min', lo);
        checkValue('max', hi);
        if (lo != null && hi != null && lo > hi) out.add('min 不能大于 max');
        if (step < 1) out.add('step 至少为 1');
      case CurveType.keyframes:
        if (values.isEmpty) out.add('keyframes 需要非空 values');
        if (values.length > WaveSpecLimits.maxKeyframes) {
          out.add('keyframes 帧数 ${values.length} 超过上限 ${WaveSpecLimits.maxKeyframes}');
        }
        for (final v in values) {
          if (v < lower || v > upper) {
            out.add('keyframes 含越界值 $v（允许 $lower~$upper）');
            break;
          }
        }
    }
    if (jitter < 0) out.add('jitter 不能为负');
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is CurveSpec &&
      other.type == type &&
      other.value == value &&
      other.from == from &&
      other.to == to &&
      other.jitter == jitter &&
      other.low == low &&
      other.high == high &&
      other.periodMs == periodMs &&
      other.duty == duty &&
      other.center == center &&
      other.amplitude == amplitude &&
      other.min == min &&
      other.max == max &&
      other.step == step &&
      other.holdMs == holdMs &&
      _sameValues(other.values);

  bool _sameValues(List<int> other) {
    if (other.length != values.length) return false;
    for (var i = 0; i < values.length; i++) {
      if (values[i] != other[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        type,
        value,
        from,
        to,
        jitter,
        low,
        high,
        periodMs,
        duty,
        center,
        amplitude,
        min,
        max,
        step,
        holdMs,
        Object.hashAll(values),
      );

  @override
  String toString() => 'CurveSpec(${type.wireName}: ${describe()})';
}

/// 波形强度包络（取值域 0–100）。
typedef EnvelopeSpec = CurveSpec;

/// 频率轨迹（`FreqMode.raw` 下取值域 10–240）。
typedef FreqTrackSpec = CurveSpec;

/// 节奏：把整条包络切成「爆发 / 静默」交替。
enum RhythmType {
  /// 全程输出
  continuous('continuous'),

  /// 爆发 [burstMs] 后静默 [gapMs]，循环
  burst('burst'),

  /// 全程静默（等价于 `silent: true`，但保留在节奏里更好读）
  silence('silence');

  const RhythmType(this.wireName);

  final String wireName;

  static RhythmType? fromWire(Object? value) {
    final text = JsonCoerce.asString(value);
    if (text == null) return null;
    for (final type in values) {
      if (type.wireName == text) return type;
    }
    return null;
  }
}

@immutable
class RhythmSpec {
  const RhythmSpec({
    this.type = RhythmType.continuous,
    this.burstMs = 400,
    this.gapMs = 600,
  });

  static const RhythmSpec continuous = RhythmSpec();

  final RhythmType type;
  final int burstMs;
  final int gapMs;

  static RhythmSpec fromJson(Object? source) {
    final json = JsonCoerce.asMap(source);
    if (json == null) return continuous;
    return RhythmSpec(
      type: RhythmType.fromWire(json['type']) ?? RhythmType.continuous,
      burstMs: JsonCoerce.asIntOr(json['burst_ms'], 400),
      gapMs: JsonCoerce.asIntOr(json['gap_ms'], 600),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'type': type.wireName,
        if (type == RhythmType.burst) 'burst_ms': burstMs,
        if (type == RhythmType.burst) 'gap_ms': gapMs,
      };

  /// 给定距离开播的毫秒数，判断这一刻是否处于爆发段。
  bool isBurstingAt(int elapsedMs) {
    switch (type) {
      case RhythmType.continuous:
        return true;
      case RhythmType.silence:
        return false;
      case RhythmType.burst:
        final period = burstMs + gapMs;
        if (period <= 0) return true;
        return elapsedMs % period < burstMs;
    }
  }

  List<String> issues() {
    final out = <String>[];
    if (type == RhythmType.burst) {
      if (burstMs < 100) out.add('burst_ms 至少为 100');
      if (gapMs < 100) out.add('gap_ms 至少为 100');
    }
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is RhythmSpec && other.type == type && other.burstMs == burstMs && other.gapMs == gapMs;

  @override
  int get hashCode => Object.hash(type, burstMs, gapMs);

  @override
  String toString() => 'RhythmSpec(${type.wireName})';
}

/// 单通道的 spec 轨描述。
@immutable
class ChannelSpec {
  const ChannelSpec({
    this.silent = false,
    this.strength,
    this.freq,
    this.rhythm = RhythmSpec.continuous,
  });

  static const ChannelSpec silentChannel = ChannelSpec(silent: true);

  final bool silent;
  final EnvelopeSpec? strength;
  final FreqTrackSpec? freq;
  final RhythmSpec rhythm;

  static ChannelSpec fromJson(Object? source) {
    final json = JsonCoerce.asMap(source);
    if (json == null) return silentChannel;
    final silent = JsonCoerce.asBoolOr(json['silent'], false);
    if (silent) return silentChannel;
    return ChannelSpec(
      strength: CurveSpec.fromJson(json['strength']),
      freq: CurveSpec.fromJson(json['freq']),
      rhythm: RhythmSpec.fromJson(json['rhythm']),
    );
  }

  Map<String, dynamic> toJson() {
    final json = <String, dynamic>{};
    if (silent) {
      json['silent'] = true;
      return json;
    }
    json['silent'] = false;
    if (strength != null) json['strength'] = strength!.toJson();
    if (freq != null) json['freq'] = freq!.toJson();
    if (rhythm.type != RhythmType.continuous) json['rhythm'] = rhythm.toJson();
    return json;
  }

  List<String> issues() {
    if (silent) return const <String>[];
    final out = <String>[];
    if (strength == null) {
      out.add('通道未静音，但缺少 strength 包络');
    } else {
      out.addAll(
        strength!.issues(lower: WaveStrengthRange.min, upper: WaveStrengthRange.max)
            .map((e) => 'strength：$e'),
      );
    }
    if (freq == null) {
      out.add('通道未静音，但缺少 freq 轨迹');
    } else {
      out.addAll(
        freq!.issues(lower: WaveFreqRange.min, upper: WaveFreqRange.max).map((e) => 'freq：$e'),
      );
    }
    out.addAll(rhythm.issues());
    return out;
  }

  @override
  bool operator ==(Object other) =>
      other is ChannelSpec &&
      other.silent == silent &&
      other.strength == strength &&
      other.freq == freq &&
      other.rhythm == rhythm;

  @override
  int get hashCode => Object.hash(silent, strength, freq, rhythm);

  @override
  String toString() => silent
      ? 'ChannelSpec(silent)'
      : 'ChannelSpec(strength: ${strength?.describe()}, freq: ${freq?.describe()})';
}

/// 波形生成的来源轨道。
enum WaveSpecKind {
  /// 语义化 spec：本地用固定种子 PRNG 展开（推荐，token 消耗小、可复现）。
  spec('spec'),

  /// 直写逐段数据（「不可名状的怪异波形」）。
  raw('raw');

  const WaveSpecKind(this.wireName);

  final String wireName;

  static WaveSpecKind? fromWire(Object? value) {
    final text = JsonCoerce.asString(value);
    if (text == null) return null;
    for (final kind in values) {
      if (kind.wireName == text) return kind;
    }
    return null;
  }
}

/// 一条完整的波形生成指令（模型输出 → 本地展开）。
///
/// **不变量**：`kind == spec` 时用 [channels]，`kind == raw` 时用 [rawSegments]。
@immutable
class WaveSpec {
  const WaveSpec({
    required this.kind,
    required this.name,
    this.seed = 0,
    this.durationMs = 2000,
    this.channels = const <ChannelId, ChannelSpec>{},
    this.rawSegments = const <ChannelId, List<WaveSegment>>{},
    this.description,
  });

  final WaveSpecKind kind;
  final String name;

  /// 随机种子。**同 seed + 同 spec → 逐帧完全一致**，这是可复现性的全部依据。
  final int seed;

  final int durationMs;
  final Map<ChannelId, ChannelSpec> channels;
  final Map<ChannelId, List<WaveSegment>> rawSegments;
  final String? description;

  /// 目标帧数（向上取整到 100ms，并夹到上限）。
  int get frameCount {
    final frames = (durationMs / WaveSpecLimits.frameMs).ceil();
    return frames.clamp(1, WaveSpecLimits.maxFrames);
  }

  Duration get duration => Duration(milliseconds: frameCount * WaveSpecLimits.frameMs);

  ChannelSpec channelSpec(ChannelId id) => channels[id] ?? ChannelSpec.silentChannel;

  List<WaveSegment> rawOf(ChannelId id) => rawSegments[id] ?? const <WaveSegment>[];

  /// 解析模型输出。
  ///
  /// 返回 `Result` 而不是抛异常：调用点（工具层）需要把失败**回填给模型**，
  /// 让它自己改参数重试，而不是把整条对话打断。
  static Result<WaveSpec> parse(Object? source) {
    var json = JsonCoerce.asMap(source);
    if (json == null) {
      // 容忍「模型把 JSON 当字符串塞进来」——这在实测里很常见。
      final inner = JsonCoerce.decode(source);
      json = JsonCoerce.asMap(inner);
    }
    if (json == null) {
      return const Result.err(
        LlmFailure('waveform 参数不是合法的 JSON 对象', kind: LlmFailureKind.badRequest),
      );
    }

    final hasRawSegments = JsonCoerce.asMap(json['channels'])?.values.any(
          (c) => JsonCoerce.asMap(c)?['segments'] is List,
        ) ??
        false;

    final kind = WaveSpecKind.fromWire(json['kind']) ??
        (hasRawSegments ? WaveSpecKind.raw : WaveSpecKind.spec);

    final name = JsonCoerce.asStringOr(json['name'], '未命名波形');
    final seed = JsonCoerce.asIntOr(json['seed'], 0);
    final rawDuration = JsonCoerce.asInt(json['duration_ms']) ?? 2000;

    final channelsJson = _normalizeChannels(
      JsonCoerce.asMap(json['channels']) ?? const <String, dynamic>{},
      fallback: json,
    );

    if (kind == WaveSpecKind.raw) {
      final segments = <ChannelId, List<WaveSegment>>{};
      for (final id in ChannelId.values) {
        final channelJson = JsonCoerce.asMap(channelsJson[id.name]);
        if (channelJson == null) continue;
        if (JsonCoerce.asBoolOr(channelJson['silent'], false)) continue;
        segments[id] = _parseSegments(channelJson['segments']);
      }
      if (segments.isEmpty || segments.values.every((s) => s.isEmpty)) {
        return const Result.err(
          LlmFailure('raw 轨没有任何 segments', kind: LlmFailureKind.badRequest),
        );
      }
      final longest = segments.values.map((s) => s.length).reduce((a, b) => a > b ? a : b);
      return Result.ok(
        WaveSpec(
          kind: WaveSpecKind.raw,
          name: name,
          seed: seed,
          durationMs: (longest * WaveSegmentsPerFrame.segmentDuration.inMilliseconds)
              .clamp(WaveSpecLimits.minDurationMs, WaveSpecLimits.maxDurationMs),
          rawSegments: segments,
          description: JsonCoerce.asString(json['description']),
        ),
      );
    }

    final specs = <ChannelId, ChannelSpec>{};
    for (final id in ChannelId.values) {
      final channelJson = channelsJson[id.name];
      if (channelJson == null) continue;
      specs[id] = ChannelSpec.fromJson(channelJson);
    }
    if (specs.values.every((c) => c.silent)) {
      return const Result.err(
        LlmFailure('两个通道都是静音，波形不会有任何输出', kind: LlmFailureKind.badRequest),
      );
    }

    final spec = WaveSpec(
      kind: WaveSpecKind.spec,
      name: name,
      seed: seed,
      durationMs: rawDuration.clamp(WaveSpecLimits.minDurationMs, WaveSpecLimits.maxDurationMs),
      channels: specs,
      description: JsonCoerce.asString(json['description']),
    );

    final issues = spec.issues();
    if (issues.isNotEmpty) {
      return Result.err(
        LlmFailure('waveform 参数不合法：${issues.join('；')}', kind: LlmFailureKind.badRequest),
      );
    }
    return Result.ok(spec);
  }

  /// 通道键名归一：LLM 会写 `A` / `channelA` / `ch_a` 之类的变体，
  /// 而 `ChannelId.name` 只认 `a`/`b` —— 键名对不上时整条通道被静默丢弃，
  /// 最容易触发「两个通道都是静音」的假错误。
  ///
  /// 归一冲突时**精确键（`a`/`b`）优先**；没有 `channels` 但顶层给了
  /// `strength`/`freq` 时，把它们包装成 A 通道（单通道 spec 的常见偷懒写法）。
  static Map<String, dynamic> _normalizeChannels(
    Map<String, dynamic> raw, {
    required Map<String, dynamic> fallback,
  }) {
    String? canonical(String key) {
      final text = key.trim().toLowerCase().replaceAll(RegExp(r'[\s_\-]'), '');
      if (text == 'a') return 'a';
      if (text == 'b') return 'b';
      if (text == 'channela' || text == 'cha') return 'a';
      if (text == 'channelb' || text == 'chb') return 'b';
      return null;
    }

    final out = <String, dynamic>{};
    // 先放别名变体，后放精确键（精确键覆盖变体）。
    final entries = raw.entries.toList()
      ..sort((x, y) => canonical(x.key) == x.key.toLowerCase() ? 1 : -1);
    for (final entry in entries) {
      final key = canonical(entry.key);
      if (key == null) continue;
      out[key] = entry.value;
    }
    if (out.isEmpty &&
        (fallback['strength'] != null || fallback['freq'] != null)) {
      out['a'] = <String, dynamic>{
        'silent': false,
        'strength': fallback['strength'],
        'freq': fallback['freq'],
        if (fallback['rhythm'] != null) 'rhythm': fallback['rhythm'],
      };
    }
    return out;
  }

  static List<WaveSegment> _parseSegments(Object? source) {
    if (source is! List) return const <WaveSegment>[];
    final out = <WaveSegment>[];
    for (final element in source) {
      final json = JsonCoerce.asMap(element);
      if (json == null) continue;
      // `f` / `s` 是紧凑写法（省 token），`freq` / `strength` 全称也接受。
      final freq = JsonCoerce.asInt(json['f'] ?? json['freq']);
      final strength = JsonCoerce.asInt(json['s'] ?? json['strength']);
      if (freq == null || strength == null) continue;
      out.add(WaveSegment(freq: freq, strength: strength));
      if (out.length >= WaveSpecLimits.maxRawSegments) break;
    }
    return List<WaveSegment>.unmodifiable(out);
  }

  Map<String, dynamic> toJson() {
    final channelJson = <String, dynamic>{};
    for (final id in ChannelId.values) {
      if (kind == WaveSpecKind.raw) {
        final segments = rawSegments[id];
        if (segments == null || segments.isEmpty) {
          channelJson[id.name] = <String, dynamic>{'silent': true};
          continue;
        }
        channelJson[id.name] = <String, dynamic>{
          'segments': [
            for (final segment in segments) <String, dynamic>{'f': segment.freq, 's': segment.strength},
          ],
        };
      } else {
        channelJson[id.name] = (channels[id] ?? ChannelSpec.silentChannel).toJson();
      }
    }

    final json = <String, dynamic>{
      'kind': kind.wireName,
      'name': name,
      'seed': seed,
      'duration_ms': durationMs,
      'channels': channelJson,
    };
    if (description != null) json['description'] = description;
    return json;
  }

  /// spec 轨参数自洽性校验（raw 轨在解析时已按段校验）。
  List<String> issues() {
    if (kind == WaveSpecKind.raw) return const <String>[];
    final out = <String>[];
    if (name.trim().isEmpty) out.add('name 不能为空');
    if (durationMs < WaveSpecLimits.minDurationMs || durationMs > WaveSpecLimits.maxDurationMs) {
      out.add('duration_ms 必须落在 ${WaveSpecLimits.minDurationMs}~${WaveSpecLimits.maxDurationMs}');
    }
    for (final id in ChannelId.values) {
      final spec = channels[id];
      if (spec == null) continue;
      out.addAll(spec.issues().map((e) => '${id.name} 通道 $e'));
    }
    return out;
  }

  WaveSpec copyWith({
    String? name,
    int? seed,
    int? durationMs,
    Map<ChannelId, ChannelSpec>? channels,
    Map<ChannelId, List<WaveSegment>>? rawSegments,
    String? description,
  }) =>
      WaveSpec(
        kind: kind,
        name: name ?? this.name,
        seed: seed ?? this.seed,
        durationMs: durationMs ?? this.durationMs,
        channels: channels ?? this.channels,
        rawSegments: rawSegments ?? this.rawSegments,
        description: description ?? this.description,
      );

  @override
  bool operator ==(Object other) =>
      other is WaveSpec &&
      other.kind == kind &&
      other.name == name &&
      other.seed == seed &&
      other.durationMs == durationMs &&
      _sameChannels(other) &&
      _sameRaw(other) &&
      other.description == description;

  bool _sameChannels(WaveSpec other) {
    for (final id in ChannelId.values) {
      if (channels[id] != other.channels[id]) return false;
    }
    return true;
  }

  bool _sameRaw(WaveSpec other) {
    for (final id in ChannelId.values) {
      final a = rawSegments[id] ?? const <WaveSegment>[];
      final b = other.rawSegments[id] ?? const <WaveSegment>[];
      if (a.length != b.length) return false;
      for (var i = 0; i < a.length; i++) {
        if (a[i] != b[i]) return false;
      }
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(kind, name, seed, durationMs, description);

  @override
  String toString() => 'WaveSpec(${kind.wireName}, $name, ${durationMs}ms, seed=$seed)';
}
