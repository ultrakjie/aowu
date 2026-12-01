import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../ble/ble_constants.dart';
import '../utils/json_coerce.dart';

/// 通道标识。
enum ChannelId {
  a('A 通道'),
  b('B 通道');

  const ChannelId(this.label);

  final String label;

  ChannelId get other => this == ChannelId.a ? ChannelId.b : ChannelId.a;
}

/// 波形频率的语义。
enum FreqMode {
  /// 数值直接就是设备编码值（10–240）。内置波形（官方 `example.md` 数据）用此模式。
  raw,

  /// 数值是人读波形频率（10–1000 ms），编码前需经 `FreqCompressor.compress`。
  human,
}

/// 一个 25ms 输出单元：1 组波形频率 + 1 组波形强度。
///
/// **不变量**：`freq` 是设备编码值，合法区间 10–240；`strength` 合法区间 0–100。
/// 越界的段不会被「夹紧」，而是被保留为越界值 —— 因为**越界正是协议用来作废整组数据的手段**
/// （单通道静音、安全停机都依赖它）。夹紧发生在更上层：`SafetyGuard` 与 `WaveformSynthesizer`。
@immutable
class WaveSegment {
  const WaveSegment({required this.freq, required this.strength});

  /// 设备侧波形频率编码值（10–240）。
  final int freq;

  /// 波形强度（0–100，相对值，无实际单位）。
  final int strength;

  /// 越界占位段（频率 0 越界）。用于把不足 4 段的通道数据补齐到 4 段，
  /// 因为该通道整组会被设备丢弃，所以不会产生任何输出。
  static const WaveSegment padding = WaveSegment(freq: 0, strength: 0);

  /// 该段是否会触发所属通道整组作废。
  bool get invalidatesChannel => freq < WaveFreqRange.min || freq > WaveFreqRange.max || strength < WaveStrengthRange.min || strength > WaveStrengthRange.max;

  /// 是否在合法区间内（可安全沿用为真实输出）。
  bool get isWellFormed => !invalidatesChannel;

  @override
  bool operator ==(Object other) => other is WaveSegment && other.freq == freq && other.strength == strength;

  @override
  int get hashCode => Object.hash(freq, strength);

  @override
  String toString() => 'WaveSegment(freq: $freq, strength: $strength)';

  /// 紧凑序列化（波形库持久化用）：`{"f":10,"s":30}`。
  Map<String, dynamic> toJson() => <String, dynamic>{'f': freq, 's': strength};

  /// 字段缺失或不是整数时返回 null（调用方丢弃该条）。
  static WaveSegment? fromJson(Object? source) {
    final map = JsonCoerce.asMap(source);
    if (map == null) return null;
    final freq = JsonCoerce.asInt(map['f']);
    final strength = JsonCoerce.asInt(map['s']);
    if (freq == null || strength == null) return null;
    return WaveSegment(freq: freq, strength: strength);
  }
}

/// 一个通道的 100ms 数据，恰好 4 段（每段 25ms）。
@immutable
class ChannelBuffer {
  /// **不变量**：`segments.length == 4`。
  ///
  /// 这里刻意不用 `assert` 守卫：Dart 的常量表达式不允许访问 `List.length`，
  /// 而 [muted] 等常量必须以 const 构造。越界兜底放在
  /// `CoyoteFrameCodec.encodeB0`（通过 [segmentAt] 补齐），
  /// 从而保证 100ms 热路径上永远不会抛异常 —— 在安全关键路径上，
  /// 「静默降级为静音」远好于「抛异常中断整条链路」。
  const ChannelBuffer(this.segments);

  final List<WaveSegment> segments;

  /// 越界时返回 [WaveSegment.padding]，让编码器保持全域（total）。
  WaveSegment segmentAt(int index) => (index >= 0 && index < segments.length) ? segments[index] : WaveSegment.padding;

  /// 段数是否符合协议要求。
  bool get hasValidLength => segments.length == WaveSegmentsPerFrame.count;

  /// 序列化为 4 段数组：`[{"f":..,"s":..} × 4]`。
  List<Map<String, dynamic>> toJson() =>
      <Map<String, dynamic>>[for (final segment in segments) segment.toJson()];

  /// 任何一段非法即整通道判废（与协议「整组作废」语义一致）。
  static ChannelBuffer? fromJson(Object? source) {
    if (source is! List) return null;
    final segments = <WaveSegment>[];
    for (final item in source) {
      final segment = WaveSegment.fromJson(item);
      if (segment == null) return null;
      segments.add(segment);
    }
    return ChannelBuffer.fromSegments(segments);
  }

  /// 完全静音该通道。
  ///
  /// 频率全 0（越界）+ 末段强度 101（越界）。与协议文档示例逐字节一致：
  /// `{0,0,0,0}` 频率 + `{0,0,0,101}` 强度 → HEX `0000000000000065`。
  static const ChannelBuffer muted = ChannelBuffer([
    WaveSegment.padding,
    WaveSegment.padding,
    WaveSegment.padding,
    WaveSegment(freq: 0, strength: 101),
  ]);

  /// 由任意长度的段列表构造：不足 4 段补 [WaveSegment.padding]，超出则截断为前 4 段。
  factory ChannelBuffer.fromSegments(List<WaveSegment> raw) {
    if (raw.length == WaveSegmentsPerFrame.count) {
      return ChannelBuffer(List.unmodifiable(raw));
    }
    final padded = List<WaveSegment>.filled(WaveSegmentsPerFrame.count, WaveSegment.padding);
    for (var i = 0; i < math.min(raw.length, WaveSegmentsPerFrame.count); i++) {
      padded[i] = raw[i];
    }
    return ChannelBuffer(List.unmodifiable(padded));
  }

  /// 4 段完全相同的常值通道。
  factory ChannelBuffer.uniform({required int freq, required int strength}) {
    final segment = WaveSegment(freq: freq, strength: strength);
    return ChannelBuffer(List<WaveSegment>.filled(WaveSegmentsPerFrame.count, segment));
  }

  /// 4 段强度各不相同、频率恒定的通道。用于手写包络。
  factory ChannelBuffer.envelope({required int freq, required List<int> strengths}) {
    assert(strengths.length == WaveSegmentsPerFrame.count);
    return ChannelBuffer([for (final s in strengths) WaveSegment(freq: freq, strength: s)]);
  }

  WaveSegment operator [](int index) => segmentAt(index);

  /// 通道的强度峰值（0–100）。
  ///
  /// **被作废的通道恒返回 0**，而不是它的原始字节值。
  /// 例：[muted] 末段的强度是 101（越界哨兵值），但设备会把该通道整组丢弃，
  /// 实际输出就是零。若这里如实返回 101，上层（安全上限校验、UI 概览）
  /// 会把一个完全安全的静音帧误判成「超限」，进而拒绝下发 —— 静音反而发不出去。
  int get peakStrength => isSilenced ? 0 : segments.map((s) => s.strength).reduce(math.max);

  /// 通道频率编码值的下界。被作废的通道返回 0（无输出，与 [peakStrength] 同理）。
  int get minFreq => isSilenced ? 0 : segments.map((s) => s.freq).reduce(math.min);

  /// 通道频率编码值的上界。被作废的通道返回 0（无输出，与 [peakStrength] 同理）。
  int get maxFreq => isSilenced ? 0 : segments.map((s) => s.freq).reduce(math.max);

  /// 整个通道是否被作废（4 段中任意一段越界即作废；段数不合法视为作废）。
  bool get isSilenced => !hasValidLength || segments.any((s) => s.invalidatesChannel);

  /// 逐段映射，保持 4 段长度。
  ChannelBuffer mapSegments(WaveSegment Function(int index, WaveSegment segment) transform) =>
      ChannelBuffer([for (var i = 0; i < segments.length; i++) transform(i, segments[i])]);

  @override
  bool operator ==(Object other) {
    if (other is! ChannelBuffer) return false;
    for (var i = 0; i < segments.length; i++) {
      if (other.segments[i] != segments[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hashAll(segments);

  @override
  String toString() => 'ChannelBuffer(${segments.join(', ')})';
}

/// 一帧完整 B0 的**波形部分**（不含强度修改指令）。
@immutable
class WaveFrame {
  const WaveFrame({required this.a, required this.b});

  final ChannelBuffer a;
  final ChannelBuffer b;

  /// 双通道同时静音。
  static const WaveFrame muted = WaveFrame(a: ChannelBuffer.muted, b: ChannelBuffer.muted);

  ChannelBuffer channel(ChannelId id) => id == ChannelId.a ? a : b;

  WaveFrame withChannel(ChannelId id, ChannelBuffer buffer) => id == ChannelId.a
      ? WaveFrame(a: buffer, b: b)
      : WaveFrame(a: a, b: buffer);

  bool get isSilenced => a.isSilenced && b.isSilenced;

  @override
  bool operator ==(Object other) => other is WaveFrame && other.a == a && other.b == b;

  @override
  int get hashCode => Object.hash(a, b);

  @override
  String toString() => 'WaveFrame(a: $a, b: $b)';

  /// 序列化：`{"a":[..4 段..],"b":[..4 段..]}`。
  Map<String, dynamic> toJson() => <String, dynamic>{
        'a': a.toJson(),
        'b': b.toJson(),
      };

  static WaveFrame? fromJson(Object? source) {
    final map = JsonCoerce.asMap(source);
    if (map == null) return null;
    final a = ChannelBuffer.fromJson(map['a']);
    final b = ChannelBuffer.fromJson(map['b']);
    if (a == null || b == null) return null;
    return WaveFrame(a: a, b: b);
  }
}

/// 波形的来源。
enum WavePatternSource {
  /// 官方内置（呼吸、潮汐…）
  builtin,

  /// 大模型生成
  ai,

  /// 用户手动编辑
  manual,
}

/// 一段可命名、可回放、可持久化的完整波形。
///
/// 时长 = `frames.length × 100ms`。建议不超过 30 秒（300 帧），
/// 超出部分由 `WavePlayer` 循环播放，并由 `SafetyGuard` 的会话超时强制归零。
@immutable
class WavePattern {
  const WavePattern({
    required this.id,
    required this.name,
    required this.source,
    required this.frames,
    this.description,
    this.roleId,
    this.seed,
    this.createdAt,
  });

  final String id;
  final String name;
  final WavePatternSource source;
  final List<WaveFrame> frames;

  final String? description;

  /// 由哪个角色/会话生成（AI 来源时记录）
  final String? roleId;

  /// AI 生成时的随机种子。同 seed + 同 spec 可完全复现。
  final int? seed;

  final DateTime? createdAt;

  Duration get duration => WaveSegmentsPerFrame.frameDuration * frames.length;

  int get frameCount => frames.length;

  /// 单通道的强度峰值，用于 UI 概览与安全校验。
  ///
  /// 被作废的通道（静音、单通道驱动里的空通道）计为 0 —— 详见
  /// [ChannelBuffer.peakStrength]，因此可直接与用户设定的强度上限比较。
  int peakStrength(ChannelId id) =>
      frames.isEmpty ? 0 : frames.map((f) => f.channel(id).peakStrength).reduce(math.max);

  WavePattern copyWith({
    String? id,
    String? name,
    WavePatternSource? source,
    List<WaveFrame>? frames,
    String? description,
    String? roleId,
    int? seed,
    DateTime? createdAt,
  }) =>
      WavePattern(
        id: id ?? this.id,
        name: name ?? this.name,
        source: source ?? this.source,
        frames: frames ?? this.frames,
        description: description ?? this.description,
        roleId: roleId ?? this.roleId,
        seed: seed ?? this.seed,
        createdAt: createdAt ?? this.createdAt,
      );

  /// 值相等。
  ///
  /// 波形会作为 `Notifier` 的状态元素出现（波形库列表、播放控制器），
  /// 而 Riverpod 3.x 完全依赖 `==` 判断「要不要通知监听者」——
  /// 没有值相等的对象会让「内容没变」被当成「变化了」，产生无意义的重建。
  ///
  /// `frames` 按元素逐帧比较（[WaveFrame] 已有值相等），而不是比引用：
  /// 「同 seed 两次合成应当完全相等」这条可复现性承诺就落在这里。
  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! WavePattern) return false;
    if (other.id != id ||
        other.name != name ||
        other.source != source ||
        other.description != description ||
        other.roleId != roleId ||
        other.seed != seed ||
        other.createdAt != createdAt ||
        other.frames.length != frames.length) {
      return false;
    }
    for (var i = 0; i < frames.length; i++) {
      if (other.frames[i] != frames[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        source,
        description,
        roleId,
        seed,
        createdAt,
        Object.hashAll(frames),
      );

  @override
  String toString() => 'WavePattern($name, ${frames.length} 帧, ${duration.inMilliseconds}ms, $source)';

  /// 序列化（波形库持久化用）。帧数据是体积大头，用紧凑数组形式。
  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'source': source.name,
        'frames': <dynamic>[for (final frame in frames) frame.toJson()],
        if (description != null) 'description': description,
        if (roleId != null) 'roleId': roleId,
        if (seed != null) 'seed': seed,
        if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
      };

  /// 解析单条。id/name/frames 任一缺失返回 null（仓储层丢弃该条）。
  static WavePattern? fromJson(Object? source) {
    final map = JsonCoerce.asMap(source);
    if (map == null) return null;
    final id = JsonCoerce.asString(map['id']);
    final name = JsonCoerce.asString(map['name']);
    if (id == null || id.isEmpty || name == null || name.isEmpty) return null;
    if (map['frames'] is! List) return null;

    final frames = <WaveFrame>[];
    for (final item in map['frames']! as List) {
      final frame = WaveFrame.fromJson(item);
      if (frame == null) return null;
      frames.add(frame);
    }
    if (frames.isEmpty) return null;

    final sourceName = JsonCoerce.asString(map['source']);
    WavePatternSource? patternSource;
    for (final value in WavePatternSource.values) {
      if (value.name == sourceName) patternSource = value;
    }
    final createdAt = JsonCoerce.asString(map['createdAt']);

    return WavePattern(
      id: id,
      name: name,
      source: patternSource ?? WavePatternSource.manual,
      frames: List<WaveFrame>.unmodifiable(frames),
      description: JsonCoerce.asString(map['description']),
      roleId: JsonCoerce.asString(map['roleId']),
      seed: JsonCoerce.asInt(map['seed']),
      createdAt: createdAt == null ? null : DateTime.tryParse(createdAt),
    );
  }
}
