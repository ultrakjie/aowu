import 'package:meta/meta.dart';

import '../protocol/waveform_models.dart';
import '../utils/json_coerce.dart';
import 'ble_constants.dart';

/// AI 强度下发的确认策略。
///
/// **出厂默认是 [auto]：用户把上限配好之后，AI 在上限内下发不再逐次确认。**
/// 安全靠「配置一次」而非「每次询问」—— 理由见 `docs/02-蓝牙协议与波形引擎规格.md` §10。
/// 另外两档是留给用户主动收紧的，不是默认路径。
enum AiStrengthPolicy {
  /// 继承全局配置。只在**角色级**配置里出现 ——
  /// 角色可以覆盖全局策略，但「继承」本身不是一个可执行的策略。
  inherit('继承全局设置'),

  /// 直接执行：夹紧到用户上限后立即下发，不弹确认框。
  auto('直接执行（不询问）'),

  /// 仅在目标值超过 [SafetyConfig.confirmThreshold] 时确认。
  confirmOver('超过阈值时询问'),

  /// 每次强度下发都确认。
  confirmAll('每次下发都询问');

  const AiStrengthPolicy(this.label);

  /// 面向用户的中文说明，直接用于设置页选项。
  final String label;

  /// 解析「继承」：返回实际生效的策略。
  AiStrengthPolicy resolve(AiStrengthPolicy fallback) => this == AiStrengthPolicy.inherit ? fallback : this;

  bool get requiresConfirmation => this == AiStrengthPolicy.confirmOver || this == AiStrengthPolicy.confirmAll;

  /// 从持久化字符串还原。未知值返回 `null`，调用方回落到默认策略。
  static AiStrengthPolicy? fromName(String? name) {
    if (name == null) return null;
    for (final policy in values) {
      if (policy.name == name) return policy;
    }
    return null;
  }
}

/// 安全配置。**纯值对象**，放在 `core/ble/` 而非 `features/`，理由见 docs/02 §10 开头的说明。
///
/// 它是整个应用的强度天花板：`SafetyGuard` 用它夹紧、`BF` 软上限由它派生，
/// 两者同源，因此**连拨动设备上的物理滚轮也突破不了这个数字**。
///
/// ## 越界值一律回落到默认，而不是夹紧到边界
///
/// 本对象的合法来源只有设置页（滑条范围 1–200）。因此读到 500 只可能是
/// 数据损坏、手工改过 prefs、或旧版本回归 —— 三种情况都不能按「用户想要 500」
/// 来理解。夹到 200（物理上限）等于把一个错误放大成设备的最大出力；
/// 回落到默认的 50 才是保守解读。这条规则在 [sanitizeCap] 里统一实现。
@immutable
class SafetyConfig {
  const SafetyConfig({
    this.hardMaxStrengthA = ChannelStrengthRange.defaultUserCap,
    this.hardMaxStrengthB = ChannelStrengthRange.defaultUserCap,
    this.maxRampPer100ms = defaultMaxRampPer100ms,
    this.maxSessionDuration = defaultMaxSessionDuration,
    this.maxSessionTotalDuration = defaultMaxSessionTotalDuration,
    this.aiPolicy = AiStrengthPolicy.auto,
    this.confirmThreshold = defaultConfirmThreshold,
    this.allowAiModifySoftLimit = false,
  });

  /// 单帧（100ms）允许的强度变化量。
  ///
  /// 默认 10：从 0 爬到 50 需要 5 个 tick（500ms），用户能明显感到「爬升」而不是「突刺」。
  /// AI 最容易犯的错就是一帧从 0 跳到上限，这个参数是唯一能拦住它的地方。
  static const int defaultMaxRampPer100ms = 10;

  /// **单次授权时长**（会话租约），默认 30s。
  ///
  /// ## 语义在 2026-11 变了，但不是放松
  ///
  /// 旧语义是「一次输出最多 30 秒，到点归零」—— 于是「播 5 分钟」这种
  /// 完全正常的需求做不到，因为波形与授权都卡在 30s 上。
  ///
  /// 新语义是**租约**：AI（或用户）每次表态只买这段时间，到期自动归零。
  /// 想要更长，必须显式申请更长的 [maxSessionTotalDuration] 或调
  /// `renew_playback` 续期 —— 也就是「AI 要持续下发指令才能持续输出」。
  /// 保险没有变松：不表态就一定停，且总时长还有 [maxSessionTotalDuration] 兜底。
  static const Duration defaultMaxSessionDuration = Duration(seconds: 30);

  /// 单次连续输出的**总时长天花板**，默认 60 分钟。
  ///
  /// 无论 AI 申请多长（`hold_seconds`）或续期多少次，一次连续输出都不会
  /// 越过这个数字；到点仍然强制归零。它是「长时间连续刺激」的最后一道闸。
  ///
  /// 为什么是 60 分钟而不是更长：这是给身体用的设备。60 分钟已经覆盖
  /// 「一整段完整体验」，更长的连续刺激在生理上不是「更尽兴」而是风险。
  /// 用户可以在设置里往下调（1–60 分钟），但默认给足——否则 AI 申请
  /// 一小时也只批到十分钟，长时输出在实际使用中等于不可用。
  static const Duration defaultMaxSessionTotalDuration = Duration(minutes: 60);

  /// [confirmThreshold] 的默认值。仅在 [aiPolicy] 被显式改为 [AiStrengthPolicy.confirmOver] 时生效。
  static const int defaultConfirmThreshold = 30;

  /// 配置 schema 版本。
  ///
  /// `1`（2026-11-28 起）：`maxSessionTotalDuration` 默认 60 分钟。
  /// **没有该字段 = 旧版**（默认 10 分钟）—— `SafetyConfigController.ensureLoaded`
  /// 据此做一次迁移，否则老用户升级后读到的仍是存下来的 10 分钟，
  /// 表现为「改了默认值但没生效」。
  static const int schemaVersion = 1;

  /// 会话时长的可配范围。下限 1s 而非 0：0 会让每次播放都立刻触发急停，
  /// 那不是一个「配置」，而是把功能关死。
  static const Duration minSessionDuration = Duration(seconds: 1);
  static const Duration maxSessionDurationLimit = Duration(hours: 1);

  /// 总时长天花板的可配范围。
  ///
  /// 下限 1 分钟：比租约最小值还短的天花板毫无意义，只会让所有长输出立刻被截。
  /// 上限 60 分钟，与默认值一致 —— 也就是「最长就这么长」，用户只能往下调。
  static const Duration minSessionTotalDuration = Duration(minutes: 1);
  static const Duration maxSessionTotalDurationLimit = Duration(minutes: 60);

  /// A 通道强度上限（0–200 内，默认 50）。
  final int hardMaxStrengthA;

  /// B 通道强度上限（0–200 内，默认 50）。
  final int hardMaxStrengthB;

  /// 单帧强度变化速率上限（≥1）。
  final int maxRampPer100ms;

  /// 波形会话租约时长（不续期时的单次授权）。
  final Duration maxSessionDuration;

  /// 单次连续输出的总时长天花板。
  final Duration maxSessionTotalDuration;

  /// AI 强度策略。全局配置默认 [AiStrengthPolicy.auto]。
  final AiStrengthPolicy aiPolicy;

  /// 确认阈值，仅在 [aiPolicy] == [AiStrengthPolicy.confirmOver] 时生效。
  final int confirmThreshold;

  /// AI 能否修改设备软上限（BF）。
  ///
  /// 默认 `false`，且**不随设置页暴露**：软上限是设备侧持久配置，
  /// 由用户在设备页手动写入。AI 改它等于让模型自己决定天花板，
  /// 这正是三重防线要排除的情况。
  final bool allowAiModifySoftLimit;

  /// 取某通道的上限。
  int maxFor(ChannelId id) => id == ChannelId.a ? hardMaxStrengthA : hardMaxStrengthB;

  /// 返回把某通道上限改为 [value]（已净化）的副本。
  SafetyConfig withMaxFor(ChannelId id, int value) {
    final safe = sanitizeCap(value);
    return id == ChannelId.a ? copyWith(hardMaxStrengthA: safe) : copyWith(hardMaxStrengthB: safe);
  }

  /// 平台上限（两端中最严的）—— 用于 UI 概览显示「AI 最多能到多少」。
  int get strictestMax => hardMaxStrengthA < hardMaxStrengthB ? hardMaxStrengthA : hardMaxStrengthB;

  /// 上限净化：越界即回落到默认值（理由见类文档）。
  static int sanitizeCap(int value) {
    if (value < ChannelStrengthRange.userCapMin || value > ChannelStrengthRange.userCapMax) {
      return ChannelStrengthRange.defaultUserCap;
    }
    return value;
  }

  /// 速率上限净化：越界或非正即回落到默认。
  static int sanitizeRamp(int value) {
    if (value < 1 || value > ChannelStrengthRange.max) return defaultMaxRampPer100ms;
    return value;
  }

  /// 会话时长净化：越界即回落到默认。
  static Duration sanitizeSessionDuration(Duration value) {
    if (value < minSessionDuration || value > maxSessionDurationLimit) {
      return defaultMaxSessionDuration;
    }
    return value;
  }

  /// 总时长天花板净化。
  ///
  /// 额外一条：**天花板不能低于租约**。否则「申请 5 分钟租约、天花板 1 分钟」
  /// 会让每次播放都在 1 分钟被截断，而用户以为自己批了 5 分钟。
  /// 这种情况下把天花板抬到租约值 —— 这是唯一一处「向上修正」，
  /// 理由是两个值同属用户意图，彼此矛盾时应让更宽松的那个生效而非静默收紧。
  static Duration sanitizeSessionTotalDuration(Duration value, {Duration? lease}) {
    final base = (value < minSessionTotalDuration || value > maxSessionTotalDurationLimit)
        ? defaultMaxSessionTotalDuration
        : value;
    if (lease != null && base < lease) {
      return lease > maxSessionTotalDurationLimit ? defaultMaxSessionTotalDuration : lease;
    }
    return base;
  }

  /// 返回全部字段都已净化的副本。
  ///
  /// 设置页的每次改动都应经过它 —— 让「非法配置」在类型层面就无法被构造出来，
  /// 是比在每个使用点各写一次 `clamp` 更可靠的守法。
  SafetyConfig sanitized() {
    final lease = sanitizeSessionDuration(maxSessionDuration);
    return SafetyConfig(
      hardMaxStrengthA: sanitizeCap(hardMaxStrengthA),
      hardMaxStrengthB: sanitizeCap(hardMaxStrengthB),
      maxRampPer100ms: sanitizeRamp(maxRampPer100ms),
      maxSessionDuration: lease,
      maxSessionTotalDuration: sanitizeSessionTotalDuration(maxSessionTotalDuration, lease: lease),
      aiPolicy: aiPolicy,
      confirmThreshold: confirmThreshold.clamp(0, ChannelStrengthRange.max),
      allowAiModifySoftLimit: allowAiModifySoftLimit,
    );
  }

  SafetyConfig copyWith({
    int? hardMaxStrengthA,
    int? hardMaxStrengthB,
    int? maxRampPer100ms,
    Duration? maxSessionDuration,
    Duration? maxSessionTotalDuration,
    AiStrengthPolicy? aiPolicy,
    int? confirmThreshold,
    bool? allowAiModifySoftLimit,
  }) =>
      SafetyConfig(
        hardMaxStrengthA: hardMaxStrengthA ?? this.hardMaxStrengthA,
        hardMaxStrengthB: hardMaxStrengthB ?? this.hardMaxStrengthB,
        maxRampPer100ms: maxRampPer100ms ?? this.maxRampPer100ms,
        maxSessionDuration: maxSessionDuration ?? this.maxSessionDuration,
        maxSessionTotalDuration: maxSessionTotalDuration ?? this.maxSessionTotalDuration,
        aiPolicy: aiPolicy ?? this.aiPolicy,
        confirmThreshold: confirmThreshold ?? this.confirmThreshold,
        allowAiModifySoftLimit: allowAiModifySoftLimit ?? this.allowAiModifySoftLimit,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'schemaVersion': schemaVersion,
        'hardMaxStrengthA': hardMaxStrengthA,
        'hardMaxStrengthB': hardMaxStrengthB,
        'maxRampPer100ms': maxRampPer100ms,
        'maxSessionDurationMs': maxSessionDuration.inMilliseconds,
        'maxSessionTotalDurationMs': maxSessionTotalDuration.inMilliseconds,
        'aiPolicy': aiPolicy.name,
        'confirmThreshold': confirmThreshold,
        'allowAiModifySoftLimit': allowAiModifySoftLimit,
      };

  /// 逐字段兜底 + 整体净化。
  ///
  /// 字段缺失用默认值、类型不对用默认值、值越界也在 [sanitized] 里回落 ——
  /// 因此一份被截断或改坏的 prefs 永远读不出「比默认更宽松」的配置。
  factory SafetyConfig.fromJson(Map<String, dynamic> json) => SafetyConfig(
        hardMaxStrengthA: JsonCoerce.asIntOr(json['hardMaxStrengthA'], ChannelStrengthRange.defaultUserCap),
        hardMaxStrengthB: JsonCoerce.asIntOr(json['hardMaxStrengthB'], ChannelStrengthRange.defaultUserCap),
        maxRampPer100ms: JsonCoerce.asIntOr(json['maxRampPer100ms'], defaultMaxRampPer100ms),
        maxSessionDuration: Duration(
          milliseconds: JsonCoerce.asIntOr(
            json['maxSessionDurationMs'],
            defaultMaxSessionDuration.inMilliseconds,
          ),
        ),
        // 缺失即默认 60 分钟：旧版本 prefs 里没有这个键，升级后必须给出
        // 「能跑长输出」的默认值，否则用户会发现新功能一升级就不可用。
        maxSessionTotalDuration: Duration(
          milliseconds: JsonCoerce.asIntOr(
            json['maxSessionTotalDurationMs'],
            defaultMaxSessionTotalDuration.inMilliseconds,
          ),
        ),
        // 未知策略名回落到 auto：语义是「这个策略名我不认识，那就按出厂默认不询问」。
        // 刻意不回落成 confirmAll —— 那会让升级后的 AI 突然全部弹窗，属于功能性回归。
        aiPolicy: AiStrengthPolicy.fromName(JsonCoerce.asString(json['aiPolicy'])) ?? AiStrengthPolicy.auto,
        confirmThreshold: JsonCoerce.asIntOr(json['confirmThreshold'], defaultConfirmThreshold),
        allowAiModifySoftLimit: JsonCoerce.asBoolOr(json['allowAiModifySoftLimit'], false),
      ).sanitized();

  @override
  bool operator ==(Object other) =>
      other is SafetyConfig &&
      other.hardMaxStrengthA == hardMaxStrengthA &&
      other.hardMaxStrengthB == hardMaxStrengthB &&
      other.maxRampPer100ms == maxRampPer100ms &&
      other.maxSessionDuration == maxSessionDuration &&
      other.maxSessionTotalDuration == maxSessionTotalDuration &&
      other.aiPolicy == aiPolicy &&
      other.confirmThreshold == confirmThreshold &&
      other.allowAiModifySoftLimit == allowAiModifySoftLimit;

  @override
  int get hashCode => Object.hash(
        hardMaxStrengthA,
        hardMaxStrengthB,
        maxRampPer100ms,
        maxSessionDuration,
        maxSessionTotalDuration,
        aiPolicy,
        confirmThreshold,
        allowAiModifySoftLimit,
      );

  @override
  String toString() => 'SafetyConfig(cap: $hardMaxStrengthA/$hardMaxStrengthB, '
      'ramp: $maxRampPer100ms/100ms, lease: ${maxSessionDuration.inSeconds}s, '
      'total: ${maxSessionTotalDuration.inMinutes}min, '
      'ai: ${aiPolicy.name}, aiSoftLimit: $allowAiModifySoftLimit)';
}
