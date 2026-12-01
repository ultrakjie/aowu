import 'dart:math' as math;

import 'package:meta/meta.dart';

import '../logging/app_logger.dart';
import '../protocol/coyote_frame_codec.dart';
import '../protocol/strength_parse_mode.dart';
import '../protocol/waveform_models.dart';
import 'ble_constants.dart';
import 'safety_config.dart';

/// 安全事件的类型。
enum SafetyEventKind {
  /// 数值被夹紧到用户上限
  clamped('已夹紧'),

  /// 波形数据越界，该通道按协议被整体作废
  waveSanitized('波形作废'),

  /// 单帧变化量被限速
  rateLimited('已限速'),

  /// 波形会话超时
  sessionExpired('会话超时'),

  /// 会话被续期（AI 或用户申请更长的输出时间）
  sessionRenewed('已续期'),

  /// 紧急停止
  emergencyStop('紧急停止'),

  /// 用户解除急停
  emergencyCleared('急停已解除'),

  /// 因急停或策略而拒绝执行
  blocked('已拦截'),

  /// 需要用户确认后才能执行
  confirmationRequired('需要确认');

  const SafetyEventKind(this.label);

  final String label;
}

/// 一条安全事件记录。
///
/// 存在的意义是**可回溯**：用户感到「刚才那一下不对」时，
/// 能查到这里到底发生了夹紧、限速、还是作废。
@immutable
class SafetyEvent {
  const SafetyEvent({
    required this.kind,
    required this.message,
    required this.at,
    this.channel,
    this.requested,
    this.applied,
  });

  final SafetyEventKind kind;

  /// 面向用户的中文描述。
  final String message;

  final DateTime at;

  /// 涉及哪个通道（全局事件为 null）。
  final ChannelId? channel;

  /// 调用方原本想要的值。
  final int? requested;

  /// 实际生效的值。
  final int? applied;

  bool get isAdjusted => requested != null && applied != null && requested != applied;

  Object? get detail {
    if (requested == null && applied == null) return null;
    return 'requested=$requested applied=$applied';
  }

  @override
  bool operator ==(Object other) =>
      other is SafetyEvent &&
      other.kind == kind &&
      other.message == message &&
      other.at == at &&
      other.channel == channel &&
      other.requested == requested &&
      other.applied == applied;

  @override
  int get hashCode => Object.hash(kind, message, at, channel, requested, applied);

  @override
  String toString() => 'SafetyEvent(${kind.name}, ${channel?.name ?? 'global'}, $message)';
}

/// 强度下发的裁决结果。
enum StrengthDecision {
  /// 放行。
  allow,

  /// 需要用户确认（仅当用户主动把策略改成 confirmOver / confirmAll）。
  requireConfirmation,

  /// 拒绝执行（急停中）。
  deny;

  bool get isAllowed => this == StrengthDecision.allow;
}

/// 安全层：**唯一可信的一道防线**。
///
/// ## 定位
///
/// 三重防线里，前两道（System Prompt 约定、工具 JSON Schema）都可能被模型绕过，
/// 只有这一道既不依赖模型、也不需要用户在运行时介入。因此：
///
/// - 它不弹窗（除用户主动开启 confirmOver / confirmAll）
/// - 它不抛异常（在 100ms 热路径上，静默降级为「不出力」远好于中断整条链路）
/// - 它不信任任何调用方（包括 AI 工具层与手动滑条，两者走同一条夹紧逻辑）
///
/// ## 为什么不做逐次确认
///
/// 用户把上限定下来之后，这个数字就是全部行为的天花板 ——
/// 安全靠「配置一次」，而不是「每次询问」。详见
/// `docs/03-大模型接入与工具调用规格.md` §11。
///
/// ## 无定时器
///
/// 本类**不持有任何 `Timer`**。会话超时的检查由外部的 100ms 调度器通过
/// [tickSession] 驱动 —— 这既避免了「安全层自己乱跳」的时序问题，
/// 也让全部行为都能用 `fake_async` 确定性地测出来。
class SafetyGuard {
  SafetyGuard({
    SafetyConfig config = const SafetyConfig(),
    this._logger,
    DateTime Function()? clock,
    this.eventThrottleWindow = const Duration(seconds: 1),
    this.maxEvents = 100,
  })  : _config = config.sanitized(),
        _clock = clock ?? DateTime.now;

  /// 同类同通道事件的记录间隔。
  ///
  /// AI 受控下的夹紧/作废是**每 100ms 一次**的，不节流会在几秒内冲掉整个事件环形缓冲，
  /// 把真正的急停、会话超时挤出去 —— 那正是最需要看到的两条。
  final Duration eventThrottleWindow;

  /// 事件环形缓冲容量。
  final int maxEvents;

  final AppLogger? _logger;
  final DateTime Function() _clock;

  SafetyConfig _config;

  /// 设备侧软上限（由 BF 写入后回填）。设备不提供回读，所以这里只反映「我们写下去的值」。
  int? _softLimitA;
  int? _softLimitB;

  bool _emergencyStopped = false;

  DateTime? _sessionStartedAt;

  /// 当前租约的**到期时刻**。`null` 表示没有进行中的会话。
  ///
  /// 为什么存到期时刻而不是「开始时刻 + 时长」：续期的语义就是「从现在重新
  /// 买一段时间」，用到期时刻表达时续期只需要一次赋值，而用开始时刻则要
  /// 同时维护一个被累加过的时长，两处不同步就会出现「续了但没生效」。
  DateTime? _sessionExpiresAt;

  final List<SafetyEvent> _events = <SafetyEvent>[];
  final Map<String, DateTime> _lastRecordedAt = <String, DateTime>{};
  final List<void Function(SafetyEvent event)> _emergencyListeners = <void Function(SafetyEvent event)>[];

  /// 「急停态发生翻转」的监听者（置位与解除都算）。
  ///
  /// 为什么不能复用 [_emergencyListeners]：那一路的语义是「急停**发生了**」，
  /// 用来触发设备侧归零（只应该跑一次）。解除急停不该触发归零。
  /// 而 UI 需要的是「状态变了，重画」—— 两个方向都要，且不关心语义。
  /// 早先只有置位通知，于是「解除急停」之后设备页仍显示「已急停」，
  /// 用户看到的现象就是「这个按钮不管用」。
  final List<void Function()> _stateListeners = <void Function()>[];

  int _clampCount = 0;
  int _sanitizeCount = 0;
  int _emergencyCount = 0;

  // ---------------------------------------------------------------- 配置

  SafetyConfig get config => _config;

  /// 更新配置。传入值会被 [SafetyConfig.sanitized] 净化 ——
  /// 因此设置页即使传进 500，实际生效的也只是默认上限。
  ///
  /// 若上限被调低到当前输出之下，不做强制归零：`StrengthHandshake` 会在
  /// 1–2 个 tick（≤200ms）内把强度降到新上限，比「突然断掉再爬回来」更符合预期。
  void updateConfig(SafetyConfig value) {
    final next = value.sanitized();
    if (next == _config) return;
    final lowered = next.strictestMax < _config.strictestMax;
    _config = next;
    _logger?.info(
      'SAFETY',
      '安全配置已更新：上限 A=${next.hardMaxStrengthA} / B=${next.hardMaxStrengthB}，'
      '限速 ${next.maxRampPer100ms}/100ms，'
      '租约 ${next.maxSessionDuration.inSeconds}s，单次最长输出 ${next.maxSessionTotalDuration.inMinutes}min'
      '${lowered ? '（上限已调低，强度将在 ≤200ms 内收敛到新上限）' : ''}',
    );
  }

  // ------------------------------------------------------- 设备软上限（BF）

  int? softLimitOf(ChannelId id) => id == ChannelId.a ? _softLimitA : _softLimitB;

  /// 设备软上限是否已知。断线后必须置回 false —— 设备不记忆，我们也不该记住。
  bool get isSoftLimitKnown => _softLimitA != null;

  /// BF 写入后回填。
  ///
  /// 命名刻意用 `record...Written` 而不是 `set...`：BF 无返回值，
  /// 我们能确认的只是「已经写下去了」，**不是**「设备已接受」。
  void recordSoftLimitWritten({required int a, required int b}) {
    _softLimitA = a;
    _softLimitB = b;
  }

  /// 断线时清空。软上限是设备侧状态，重连后必须重写（见 docs/02 §11）。
  void clearSoftLimit() {
    _softLimitA = null;
    _softLimitB = null;
  }

  /// 某通道的有效上限 = min(用户配置, 设备软上限)。
  ///
  /// 取 min 而不是直接用用户配置：设备软上限只有在我们写过之后才知道，
  /// 若上次写入失败（或设备侧被别的方式改过），设备会按它自己的上限截断，
  /// 那时应用侧按更严的那个来算，才能保证「我们认为的」与「实际发生的」一致。
  int effectiveCap(ChannelId id) {
    final configured = _config.maxFor(id);
    final device = softLimitOf(id);
    if (device == null) return configured;
    return math.min(configured, device);
  }

  /// 记录一次「设备反向截断」：我们要求了 [commanded]，设备实际停在 [reported]。
  ///
  /// 这不是故障。可能的原因有两个，都与安全相关：
  /// 1. BF 写入失败或从未写入，设备软上限仍是旧值（可能低于用户上限）；
  /// 2. 用户拨动了物理滚轮，撞到限位。
  ///
  /// 两种情况下「设备的实际值」都是唯一事实。记录它是为了让用户在强度
  /// 「不听话」时能查到原因，而不是反复看到失败却不知道为什么。
  void reportDeviceOverride({
    required ChannelId channel,
    required int commanded,
    required int reported,
    DateTime? at,
  }) {
    _record(
      SafetyEvent(
        kind: SafetyEventKind.clamped,
        channel: channel,
        message: '${channel.label} 要求 $commanded，设备实际停在 $reported（软上限更低或滚轮到位）',
        at: at ?? _clock(),
        requested: commanded,
        applied: reported,
      ),
      throttle: true,
    );
  }

  // ------------------------------------------------------------ 数值夹紧

  /// 夹紧绝对目标值到 [0, effectiveCap]。
  int clampTarget(ChannelId id, int value) {
    final cap = effectiveCap(id);
    final clamped = value.clamp(ChannelStrengthRange.min, cap);
    if (clamped != value) {
      _clampCount += 1;
      _record(
        SafetyEvent(
          kind: SafetyEventKind.clamped,
          channel: id,
          message: '${id.label} 目标强度 $value 超出上限 $cap，已夹紧为 $clamped',
          at: _clock(),
          requested: value,
          applied: clamped,
        ),
        throttle: true,
      );
    }
    return clamped;
  }

  /// 速率限制：返回本 tick 允许到达的**中间值**。
  ///
  /// [current] 应是设备最近一次回报的实际值（来自 B1），而不是我们以为的值 ——
  /// 这样「用户拨动滚轮」造成的偏差会被自动吸收，不需要额外对账。
  ///
  /// ## 上限优先于限速
  ///
  /// 中间值**同样**要满足有效上限（末了一步 `clampTarget` 就是干这个的）。
  /// 于是当设备实际值本身已经高于上限时（软上限被外部改动过、或滚轮刚被拨上去），
  /// 本方法会在**一帧内**把值收到上限，而不是按限速逐帧下坡。
  ///
  /// 这不是妥协，而是两害相权：
  /// - 限速的目的是**防止强度突变**（尤其是突然变强），而这里的方向是往下；
  /// - 上限是用户设定的天花板，是**硬**约束 —— 中间值高于上限既会被
  ///   [guardFrame] 夹回去（绝对模式），也会让「上限」这个承诺落空。
  ///
  /// 反过来，正常下坡（`current ≤ 上限`）仍严格按限速走，例如
  /// `current=50, target=0` → 40 → 30 …
  int rampStep(ChannelId id, {required int current, required int target}) {
    final capped = clampTarget(id, target);
    final from = current.clamp(ChannelStrengthRange.min, ChannelStrengthRange.max);
    final delta = capped - from;
    final limit = _config.maxRampPer100ms;
    if (delta.abs() <= limit) return capped;

    final stepped = from + (delta > 0 ? limit : -limit);
    final result = clampTarget(id, stepped);
    _record(
      SafetyEvent(
        kind: SafetyEventKind.rateLimited,
        channel: id,
        message: '${id.label} 单帧变化量 ${delta.abs()} 超过限速 $limit/100ms，本帧只走到 $result',
        at: _clock(),
        requested: capped,
        applied: result,
      ),
      throttle: true,
    );
    return result;
  }

  // ------------------------------------------------------------ 波形净化
  /// 波形净化。
  ///
  /// 规则来自协议：**通道内任意一段越界 → 设备丢弃该通道整组数据**。
  /// 这不是需要绕过的故障，而是协议提供的「不出力」手段，本方法做的是：
  ///
  /// 1. 全段合法 → 原样通过（返回同一个实例，保住 `identical` 从而让上层可以短路）
  /// 2. 全段作废 → 规范成 [ChannelBuffer.muted]
  ///    （设备行为不变，但字节变得确定，便于日志解读与 golden 断言）
  /// 3. **部分合法、部分越界 → 记录一条事件**。这一种是最危险的输入：
  ///    用户看到的是「波形忽然掉了一半」，而设备不会报任何错。
  WaveFrame sanitizeWave(WaveFrame frame) {
    final a = _sanitizeChannel(ChannelId.a, frame.a);
    final b = _sanitizeChannel(ChannelId.b, frame.b);
    if (identical(a, frame.a) && identical(b, frame.b)) return frame;
    return WaveFrame(a: a, b: b);
  }

  ChannelBuffer _sanitizeChannel(ChannelId id, ChannelBuffer buffer) {
    var valid = 0;
    var invalid = 0;
    for (final segment in buffer.segments) {
      if (segment.invalidatesChannel) {
        invalid += 1;
      } else {
        valid += 1;
      }
    }

    if (invalid == 0) return buffer;
    if (valid == 0) {
      return identical(buffer, ChannelBuffer.muted) || buffer == ChannelBuffer.muted
          ? buffer
          : ChannelBuffer.muted;
    }

    _sanitizeCount += 1;
    _record(
      SafetyEvent(
        kind: SafetyEventKind.waveSanitized,
        channel: id,
        message: '${id.label} 有 $invalid/${buffer.segments.length} 段取值越界，'
            '按协议该通道整组已作废（本次不出力）',
        at: _clock(),
      ),
      throttle: true,
    );
    return ChannelBuffer.muted;
  }

  // ------------------------------------------------------------ 整帧裁决

  /// 写帧前的最后一道。
  ///
  /// 无论上游是谁（AI 工具、手动滑条、波形回放），落到设备上的字节都必经此处：
  ///
  /// - 急停生效期间 → **无条件**返回双通道归零帧。这一条让「急停后不可能有输出」
  ///   成为**单点保证**，不依赖合成器是否正确处理了覆盖请求。
  /// - `mode == none` 的设定值清零（协议规定其无效，留着只会让日志难读）
  /// - 绝对模式夹紧到有效上限；相对模式的单帧变化量限速
  /// - 波形净化
  B0Payload guardFrame(B0Payload payload) {
    if (_emergencyStopped) {
      return payload == B0Payload.zeroStrength ? payload : B0Payload.zeroStrength;
    }

    var sequence = payload.sequence;
    var modeA = payload.modeA;
    var modeB = payload.modeB;
    var settingA = payload.strengthSettingA;
    var settingB = payload.strengthSettingB;
    var changed = false;

    if (modeA == StrengthParseMode.none && settingA != 0) {
      settingA = 0;
      changed = true;
    }
    if (modeB == StrengthParseMode.none && settingB != 0) {
      settingB = 0;
      changed = true;
    }

    if (modeA == StrengthParseMode.absolute) {
      final clamped = clampTarget(ChannelId.a, settingA);
      if (clamped != settingA) {
        settingA = clamped;
        changed = true;
      }
    } else if (modeA != StrengthParseMode.none) {
      final limited = settingA.clamp(0, _config.maxRampPer100ms);
      if (limited != settingA) {
        settingA = limited;
        changed = true;
      }
    }

    if (modeB == StrengthParseMode.absolute) {
      final clamped = clampTarget(ChannelId.b, settingB);
      if (clamped != settingB) {
        settingB = clamped;
        changed = true;
      }
    } else if (modeB != StrengthParseMode.none) {
      final limited = settingB.clamp(0, _config.maxRampPer100ms);
      if (limited != settingB) {
        settingB = limited;
        changed = true;
      }
    }

    final wave = sanitizeWave(payload.wave);
    if (!identical(wave, payload.wave)) changed = true;

    // 无改动时返回原实例：上层的同帧去重与 Riverpod 的 == 过滤都依赖引用/值相等。
    if (!changed) return payload;

    // sequence 目前不会被本方法改写，显式保留是为了让「谁改了帧」这件事在代码里可追溯。
    return payload.copyWith(
      sequence: sequence,
      modeA: modeA,
      modeB: modeB,
      strengthSettingA: settingA,
      strengthSettingB: settingB,
      wave: wave,
    );
  }

  // ------------------------------------------------------------ 策略裁决

  /// 裁决一次强度下发是否需要确认。
  ///
  /// [policyOverride] 为角色级策略；`inherit` 会落到全局 [SafetyConfig.aiPolicy]。
  StrengthDecision decideStrength({required int target, AiStrengthPolicy? policyOverride}) {
    if (_emergencyStopped) return StrengthDecision.deny;

    // 全局策略本身若被写成 inherit（不该发生），按出厂默认 auto 处理，
    // 而不是让「继承自己」变成一个死循环。
    final global = _config.aiPolicy.resolve(AiStrengthPolicy.auto);
    final policy = (policyOverride ?? AiStrengthPolicy.inherit).resolve(global);

    switch (policy) {
      case AiStrengthPolicy.auto:
      case AiStrengthPolicy.inherit:
        return StrengthDecision.allow;
      case AiStrengthPolicy.confirmAll:
        return StrengthDecision.requireConfirmation;
      case AiStrengthPolicy.confirmOver:
        return target > _config.confirmThreshold
            ? StrengthDecision.requireConfirmation
            : StrengthDecision.allow;
    }
  }

  /// AI 是否可以修改设备软上限（BF）。默认 `false`，且设置页不暴露该开关。
  bool get aiMayModifySoftLimit => _config.allowAiModifySoftLimit;

  // ------------------------------------------------------------ 会话租约

  bool get isSessionActive => _sessionExpiresAt != null;

  DateTime? get sessionStartedAt => _sessionStartedAt;

  /// 本次租约的到期时刻。
  DateTime? get sessionExpiresAt => _sessionExpiresAt;

  Duration get sessionElapsed {
    final started = _sessionStartedAt;
    if (started == null) return Duration.zero;
    return _clock().difference(started);
  }

  /// 单次连续输出的总时长天花板（来自配置）。
  Duration get sessionTotalLimit => _config.maxSessionTotalDuration;

  /// 剩余授权时长；没有会话或已过期返回 [Duration.zero]。
  Duration get sessionRemaining {
    final expires = _sessionExpiresAt;
    if (expires == null) return Duration.zero;
    final left = expires.difference(_clock());
    return left.isNegative ? Duration.zero : left;
  }

  /// 本次会话还能「买到」的最长租约。
  ///
  /// 用途是给 `play_waveform(hold_seconds:...)` 一个**提前可查的上界**：
  /// 模型申请 10 分钟而天花板只剩 2 分钟时，应在工具结果里直接告诉它
  /// 「实际只批了 2 分钟」，而不是让它等 2 分钟后被静默截断。
  Duration get sessionCapacity {
    final started = _sessionStartedAt;
    final total = _config.maxSessionTotalDuration;
    if (started == null) return total;
    final left = total - _clock().difference(started);
    return left.isNegative ? Duration.zero : left;
  }

  /// 开始一次波形会话（波形播放开始时调用）。
  ///
  /// [holdFor] 是本次申请的授权时长；不传则用配置里的单次租约
  /// （[SafetyConfig.maxSessionDuration]，默认 30s）。
  /// 实际授予值同时受总时长天花板约束。
  ///
  /// 返回实际授予的租约 —— 调用方据此在工具结果里回填「到几点为止」，
  /// 让模型知道要不要续期，而不是盲猜。
  SessionGrant beginSession({Duration? holdFor, DateTime? at}) {
    final now = at ?? _clock();
    // ⚠️ **已有会话时不重置起点**。
    //
    // 否则「再播一条新波形」就等于重新计时，单次最长输出天花板可以被
    // 无限绕过 —— AI 只要每 4 分钟换一条波形，就能一直输出下去，
    // 而用户以为「一次最长 10 分钟」是硬约束。
    //
    // 想真正重置只能先 `stop()`（它调用 [endSession]）—— 那是一个
    // 显式的「这次结束了」的意图，与「换一条波形接着放」不同。
    _sessionStartedAt ??= now;
    final started = _sessionStartedAt!;

    final total = _config.maxSessionTotalDuration;
    final left = total - now.difference(started);
    final capacity = left.isNegative ? Duration.zero : left;

    final want = holdFor ?? _config.maxSessionDuration;
    final granted = want <= capacity ? want : capacity;
    _sessionExpiresAt = now.add(granted);
    return SessionGrant(
      granted: granted,
      expiresAt: now.add(granted),
      capped: granted < want,
      capacity: capacity,
    );
  }

  /// 续期：从**当前时刻**重新购买一段时间。
  ///
  /// 续期不是「在原到期时间上相加」—— 那样在只剩 1 秒时续 30 秒，
  /// 实际只多拿到 1 秒的缓冲，与「再给我 30 秒」的直觉不符。
  ///
  /// 返回 [SessionGrant]；`granted` 为 [Duration.zero] 表示被拒
  /// （无会话或已达总时长天花板），`reason` 是可直接展示的中文原因。
  SessionGrant renewSession({Duration? request, DateTime? at}) {
    final now = at ?? _clock();
    final started = _sessionStartedAt;
    if (started == null) {
      return const SessionGrant.denied('当前没有进行中的波形会话，无法续期');
    }

    final total = _config.maxSessionTotalDuration;
    final left = total - now.difference(started);
    if (left <= Duration.zero) {
      return SessionGrant.denied(
        '已达到单次最长输出 ${_minutesLabel(total)} 的上限，请先停止再重新开始',
      );
    }

    final want = request ?? _config.maxSessionDuration;
    final granted = want <= left ? want : left;
    _sessionExpiresAt = now.add(granted);

    _record(
      SafetyEvent(
        kind: SafetyEventKind.sessionRenewed,
        message: '波形会话已续期 ${_durationLabel(granted)}'
            '${granted < want ? '（受单次最长输出 ${_minutesLabel(total)} 限制）' : ''}',
        at: now,
      ),
    );

    return SessionGrant(
      granted: granted,
      expiresAt: now.add(granted),
      capped: granted < want,
      capacity: left,
    );
  }

  void endSession() {
    _sessionStartedAt = null;
    _sessionExpiresAt = null;
  }

  /// 由 100ms 调度器每 tick 驱动。返回 `true` 表示本次因租约到期触发了急停。
  ///
  /// **判据是「到期时刻已过」而不是「已持续 N 秒」**：这是长时输出的关键 ——
  /// 续期把到期时刻往后挪了，同一个 [tickSession] 自然就不再触发急停，
  /// 不需要在续期路径上额外维护「已累积时长」这类易漂移的状态。
  bool tickSession(DateTime at) {
    final expires = _sessionExpiresAt;
    if (expires == null) return false;
    if (at.isBefore(expires)) return false;

    final started = _sessionStartedAt;
    final elapsed = started == null ? 0 : at.difference(started).inSeconds;
    final total = _config.maxSessionTotalDuration;
    final reachedTotal = elapsed >= total.inSeconds;
    _record(
      SafetyEvent(
        kind: SafetyEventKind.sessionExpired,
        message: reachedTotal
            ? '波形会话已持续 $elapsed s，达到单次最长输出 ${_minutesLabel(total)} 上限，已自动归零'
            : '波形会话租约到期（已输出 $elapsed s，未续期），已自动归零',
        at: at,
      ),
    );
    emergencyStop(reason: '波形会话租约到期（已输出 ${elapsed}s）', at: at);
    return true;
  }

  String _durationLabel(Duration value) => value.inSeconds >= 60
      ? '${(value.inSeconds / 60).toStringAsFixed(value.inSeconds % 60 == 0 ? 0 : 1)} 分钟'
      : '${value.inSeconds} 秒';

  String _minutesLabel(Duration value) => '${value.inMinutes} 分钟';

  // ------------------------------------------------------------ 紧急停止

  bool get isEmergencyStopped => _emergencyStopped;

  /// 是否能驱动设备出力。
  bool get allowsOutput => !_emergencyStopped;

  int get emergencyCount => _emergencyCount;
  int get clampCount => _clampCount;
  int get sanitizeCount => _sanitizeCount;

  /// 紧急停止。**不弹确认，一键即停**，且幂等 —— 超时检查与用户按钮会同时调用它。
  ///
  /// 本方法只负责置位、结束会话、记录事件并通知监听者。
  /// 真正的「清空合成器意图 + 写出归零帧」由 [BleConnectionManager] 完成 ——
  /// 因为只有它持有合成器与写通道。
  void emergencyStop({String reason = '用户急停', DateTime? at}) {
    if (_emergencyStopped) return;

    final moment = at ?? _clock();
    _emergencyStopped = true;
    _emergencyCount += 1;
    _sessionStartedAt = null;
    // 租约必须一并清空：否则解除急停后 `isSessionActive` 仍为 true，
    // 播放器会在「没有授权」的状态下继续被 tick 检查，行为难以解释。
    _sessionExpiresAt = null;

    final event = SafetyEvent(
      kind: SafetyEventKind.emergencyStop,
      message: '紧急停止：$reason',
      at: moment,
    );
    _record(event);

    for (final listener in List<void Function(SafetyEvent event)>.of(_emergencyListeners)) {
      listener(event);
    }
    _notifyStateChanged();
  }

  /// 解除急停。**只能由用户显式操作触发**，不随重连自动解除 ——
  /// 「我刚才按了停」是一个意图，不该被一次断线重连抹掉。
  void clearEmergencyStop() {
    if (!_emergencyStopped) return;
    _emergencyStopped = false;
    _record(
      SafetyEvent(
        kind: SafetyEventKind.emergencyCleared,
        message: '急停已由用户解除，强度从 0 重新开始',
        at: _clock(),
      ),
    );
    _logger?.warn('SAFETY', '急停已由用户解除，强度恢复从 0 开始（不会回到急停前的值）');
    _notifyStateChanged();
  }

  /// 通知「急停态翻转」。置位与解除都走这里，UI 才可能两个方向都刷新。
  void _notifyStateChanged() {
    for (final listener in List<void Function()>.of(_stateListeners)) {
      listener();
    }
  }

  /// 订阅急停态翻转（置位 + 解除）。回调必须**同步轻量**（只做状态刷新），
  /// 它在 tick/按钮回调里执行，任何耗时操作都会拖慢归零帧的下发。
  void addStateListener(void Function() listener) {
    if (_stateListeners.contains(listener)) return;
    _stateListeners.add(listener);
  }

  void removeStateListener(void Function() listener) => _stateListeners.remove(listener);

  // ------------------------------------------------------------ 事件与监听

  /// 安全事件，最新在前。
  List<SafetyEvent> get recentEvents => List<SafetyEvent>.unmodifiable(_events);

  void addEmergencyListener(void Function(SafetyEvent event) listener) {
    if (_emergencyListeners.contains(listener)) return;
    _emergencyListeners.add(listener);
  }

  void removeEmergencyListener(void Function(SafetyEvent event) listener) {
    _emergencyListeners.remove(listener);
  }

  void resetCounters() {
    _clampCount = 0;
    _sanitizeCount = 0;
    _emergencyCount = 0;
  }

  void _record(SafetyEvent event, {bool throttle = false}) {
    if (throttle) {
      final key = '${event.kind.name}#${event.channel?.name ?? '-'}';
      final last = _lastRecordedAt[key];
      if (last != null && event.at.difference(last) < eventThrottleWindow) return;
      _lastRecordedAt[key] = event.at;
    }

    _events.insert(0, event);
    if (_events.length > maxEvents) {
      _events.removeRange(maxEvents, _events.length);
    }

    switch (event.kind) {
      case SafetyEventKind.emergencyStop:
      case SafetyEventKind.sessionExpired:
      case SafetyEventKind.waveSanitized:
      case SafetyEventKind.blocked:
        _logger?.warn('SAFETY', event.message, detail: event.detail);
      case SafetyEventKind.confirmationRequired:
      case SafetyEventKind.sessionRenewed:
      case SafetyEventKind.emergencyCleared:
        _logger?.info('SAFETY', event.message, detail: event.detail);
      case SafetyEventKind.clamped:
      case SafetyEventKind.rateLimited:
        _logger?.debug('SAFETY', event.message, detail: event.detail);
    }
  }

  @override
  String toString() => 'SafetyGuard($config, softLimit: $_softLimitA/$_softLimitB, '
      'emergency: $_emergencyStopped, events: ${_events.length})';
}

/// 一次会话租约的授予结果（`beginSession` / `renewSession` 的返回）。
///
/// 为什么要返回「实际授予」而不是让调用方自己算：
/// 用户配置了两个彼此约束的数字（单次租约、总时长天花板），模型申请的
/// `hold_seconds` 可能同时撞上两者。把「到底批了多少」变成一个显式的
/// 返回值，工具层才能如实回填给模型 —— 否则模型会以为它拿到了 10 分钟，
/// 而实际上 2 分钟就被截断，对话里就会出现「说好的 10 分钟呢」。
@immutable
class SessionGrant {
  const SessionGrant({
    required this.granted,
    required this.expiresAt,
    this.capped = false,
    this.capacity = Duration.zero,
    this.reason,
  });

  /// 被拒：没有任何时长被授予。
  const SessionGrant.denied(this.reason)
      : granted = Duration.zero,
        expiresAt = null,
        capped = false,
        capacity = Duration.zero;

  /// 实际授予的时长。为 [Duration.zero] 表示被拒。
  final Duration granted;

  /// 本次租约的到期时刻（被拒时为 `null`）。
  final DateTime? expiresAt;

  /// 是否因为总时长天花板而被压缩（申请的比批下来的长）。
  final bool capped;

  /// 授予时剩余的可用余量（诊断用）。
  final Duration capacity;

  /// 被拒原因（仅 [denied] 时有值）。
  final String? reason;

  bool get isOk => granted > Duration.zero;

  @override
  bool operator ==(Object other) =>
      other is SessionGrant &&
      other.granted == granted &&
      other.expiresAt == expiresAt &&
      other.capped == capped &&
      other.capacity == capacity &&
      other.reason == reason;

  @override
  int get hashCode => Object.hash(granted, expiresAt, capped, capacity, reason);

  @override
  String toString() => isOk
      ? 'SessionGrant(${granted.inMilliseconds}ms, 至 $expiresAt${capped ? '，已被总时长压缩' : ''})'
      : 'SessionGrant.denied($reason)';
}
