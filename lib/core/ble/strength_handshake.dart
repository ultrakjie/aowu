import 'package:meta/meta.dart';

import '../ble/ble_constants.dart';
import '../logging/app_logger.dart';
import '../protocol/b0_frame_composer.dart';
import '../protocol/coyote_frame_codec.dart';
import '../protocol/strength_parse_mode.dart';
import '../protocol/waveform_models.dart';
import 'safety_guard.dart';

/// 一次已写入设备的强度指令（等待 B1 确认）。
@immutable
class _PendingCommand {
  const _PendingCommand({required this.sequence, this.settingA, this.settingB});

  /// 本次写入使用的序列号。
  ///
  /// `final`：每次重发（超时兜底）都新建一个实例换新序列号，而不是就地改写 ——
  /// 这样「已写入、等待确认」的那一份始终是不可变的记录。
  final int sequence;

  /// A 通道的绝对目标值；null 表示本次不改 A。
  final int? settingA;

  /// B 通道的绝对目标值；null 表示本次不改 B。
  final int? settingB;

  int? settingOf(ChannelId id) => id == ChannelId.a ? settingA : settingB;

  @override
  String toString() => '_PendingCommand(seq: $sequence, A: $settingA, B: $settingB)';
}

/// 强度指令的序列号握手。
///
/// ## 为什么必须握手
///
/// 协议规定：B0 的 byte[1] 高 4 位是序列号（1–15，0 表示「不回报」），
/// **非 0 时必须等到设备回报同序列号的 B1 才能再次改强度**。
/// 不等就连续下发，设备会把后到的当成同一次变化处理 ——
/// 表现是「快速连点 +5 三次只加了 5」，而且**不报任何错**。
///
/// ## 为什么全部用「绝对设置」，不用「相对增减」
///
/// 协议提供了相对模式（`increase` / `decrease`），但本应用**完全不用**，原因：
///
/// 1. **相对指令会累积漂移。** 丢一帧就是永久偏差，而 App 侧无从校正 ——
///    协议的 B1 只回报「当前实际强度」，那是唯一的真值来源，
///    只有绝对模式才能把漂移收敛回去。
/// 2. **安全上限无法用相对模式表达。** 「+20 但不超过 50」需要知道当前值才能算，
///    而当前值随时可能被物理滚轮改动。绝对模式天然免疫这个问题。
///
/// 相对模式仍保留在 [StrengthParseMode] 与编码器里（协议完整性、golden 测试需要）。
///
/// ## 门控会一直关着，直到真的收到确认
///
/// 超时（默认 500ms）处理**不是**「假设成功继续走」，而是**用新的序列号把同一个绝对值再发一次**。
/// 绝对值指令是幂等的，所以这次重发既可能是空操作（上次其实应用了），
/// 也可能补上真正的一次应用 —— 两种情况下设备状态都收敛到同一个值。
///
/// 因此强度**永远不可能因为丢包而跳过中间档位**：`_commanded` 只在收到确认后才推进。
/// 连续 [maxResends] 次仍无确认时进入 [isStalled] 并停止下发 ——
/// 宁可停在一个已知的强度上，也不在「不知道设备现在是多少」的情况下继续加。
class StrengthHandshake implements B0IntentSource {
  StrengthHandshake({
    required this._safety,
    this._logger,
    this.ackTimeout = const Duration(milliseconds: 500),
    this.maxResends = 4,
  });

  /// 等待 B1 确认的超时。超时后重发同一个绝对值（换新序列号）。
  final Duration ackTimeout;

  /// 连续重发多少次仍未确认就停摆。默认 4 次 ≈ 2s。
  final int maxResends;

  final SafetyGuard _safety;
  final AppLogger? _logger;

  @override
  B0IntentPriority get priority => B0IntentPriority.strength;

  int _desiredA = 0;
  int _desiredB = 0;

  int _actualA = 0;
  int _actualB = 0;

  /// 序列号游标。`_peekSequence()` 取下一个，`_commitSequence()` 才真正推进 ——
  /// 这样「提议了但被更高优先级抢占、没写出去」的帧不会浪费序列号。
  int _sequenceCursor = 0;

  _PendingCommand? _pending;

  /// 本 tick 提议发出的指令；只有 [_onCommitted] 被回调后才成为 [_pending]。
  _PendingCommand? _proposal;

  /// 提议发生时的时刻。同样只在提交时使用。
  DateTime? _proposalAt;

  DateTime? _lastSentAt;
  int _resendCount = 0;

  bool _stalled = false;

  int _ackCount = 0;
  int _resendTotal = 0;
  int _stallCount = 0;

  // ------------------------------------------------------------ 对外读取

  /// 用户 / AI 的意图值（绝对）。已被安全上限夹紧。
  int desired(ChannelId id) => id == ChannelId.a ? _desiredA : _desiredB;

  /// 设备最近一次回报的实际强度。
  int actual(ChannelId id) => id == ChannelId.a ? _actualA : _actualB;

  /// 门控是否空闲（可以下发新的强度指令）。
  bool get isGateOpen => _pending == null && !_stalled;

  /// 是否已停摆：连续重发仍拿不到确认，已停止下发强度。
  bool get isStalled => _stalled;

  int? get pendingSequence => _pending?.sequence;

  /// 待确认的指令目标值（UI 可显示「正在下发」）。
  int? pendingSettingOf(ChannelId id) => _pending?.settingOf(id);

  int get ackCount => _ackCount;
  int get resendTotal => _resendTotal;
  int get stallCount => _stallCount;

  Duration? get lastSentAt => _lastSentAt == null ? null : Duration.zero;

  // ------------------------------------------------------------ 设定目标

  /// 设定某通道的绝对目标。
  ///
  /// 目标会**立即**更新（不受速率限制）—— 「连点三次 +5」的语义是「目标 +15」，
  /// 而不是「丢弃两次点击」。速率限制只作用在**逼近目标的过程**上（见 [B0IntentSource.contribute]）。
  ///
  /// 返回是否真的发生了变化。
  bool setTarget(ChannelId id, int value) {
    final capped = _safety.clampTarget(id, value);
    if (desired(id) == capped) return false;
    _setDesired(id, capped);
    return true;
  }

  /// 在目标上叠加增量（手动 +1 / +5 按钮）。
  bool nudge(ChannelId id, int delta) => setTarget(id, desired(id) + delta);

  /// 双通道归零（急停解除后、重连后）。
  void zeroTargets() {
    _desiredA = 0;
    _desiredB = 0;
  }

  // ------------------------------------------------------------ B1 对账

  /// 收到 B1 时调用。
  void onB1(B1Message msg) {
    _actualA = msg.strengthA.clamp(ChannelStrengthRange.min, ChannelStrengthRange.max);
    _actualB = msg.strengthB.clamp(ChannelStrengthRange.min, ChannelStrengthRange.max);

    if (msg.sequence != 0) {
      // 设备应用了我们下发的指令。
      final pending = _pending;
      if (pending != null) {
        _consumeAck(pending);
      }
      // 没有未完成指令却收到非 0 序列号：是一次迟到/重复的确认。
      // 此时只更新实际值，不动 desired —— 它反映的是我们上一次的意图，仍然有效。
      return;
    }

    // 序列号 0 表示「本次变化不是 B0 引起的」——典型情况是用户拨动了设备滚轮。
    //
    // 把手比我们存的意图更权威：接管 desired。否则下一次 ramp 会立刻把滚轮拨到的值
    // 拽回原处，用户会感到「设备在跟我抢」。设备的 BF 软上限仍在生效，
    // 所以滚轮同样突破不了用户设定的强度上限。
    if (_pending != null) return;

    for (final id in ChannelId.values) {
      final reported = actual(id);
      if (desired(id) != reported) _setDesired(id, reported);
    }
  }

  void _consumeAck(_PendingCommand pending) {
    _pending = null;
    _lastSentAt = null;
    _resendCount = 0;
    _ackCount += 1;

    for (final id in ChannelId.values) {
      final commanded = pending.settingOf(id);
      if (commanded == null) continue;
      final reported = actual(id);
      if (reported == commanded) continue;

      // 设备没有走到我们要求的值 —— 说明它的软上限更低（例如我们在 BF 写失败后
      // 仍然要求了更高的值），或者物理滚轮到了限位。
      // 设备的实际值就是事实，就近收敛，而不是继续对抗。
      _setDesired(id, reported);
      _safety.reportDeviceOverride(channel: id, commanded: commanded, reported: reported);
    }
  }

  // ------------------------------------------------------------ 调度集成

  @override
  B0Intent? contribute(int tickIndex, DateTime at) {
    _proposal = null;
    _proposalAt = null;

    if (_stalled) return null;

    if (_safety.isEmergencyStopped) {
      // 急停期间不下发强度：门控与目标一并清空，避免解除急停后补发一批旧指令。
      _pending = null;
      _lastSentAt = null;
      _resendCount = 0;
      return null;
    }

    final pending = _pending;
    if (pending != null) {
      final last = _lastSentAt;
      if (last == null) return null;
      if (at.difference(last) < ackTimeout) return null;

      if (_resendCount >= maxResends) {
        _markStalled(pending, at);
        return null;
      }
      _resendCount += 1;
      _resendTotal += 1;

      // 同一个绝对值，换一个新序列号。
      // 换号而不是沿用旧号：部分设备会按序列号去重，沿用会导致永远收不到确认。
      final resend = _PendingCommand(
        sequence: _peekSequence(),
        settingA: pending.settingA,
        settingB: pending.settingB,
      );
      _proposal = resend;
      _proposalAt = at;
      return B0Intent(strength: _directiveFrom(resend));
    }

    final stepA = _stepFor(ChannelId.a);
    final stepB = _stepFor(ChannelId.b);
    if (stepA == null && stepB == null) return null;

    final command = _PendingCommand(sequence: _peekSequence(), settingA: stepA, settingB: stepB);
    _proposal = command;
    _proposalAt = at;
    return B0Intent(strength: _directiveFrom(command));
  }

  @override
  void onFrameSent(int tickIndex) {
    final proposal = _proposal;
    if (proposal == null) return;

    _sequenceCursor = proposal.sequence;
    _pending = proposal;
    _lastSentAt = _proposalAt;
    _proposal = null;
    _proposalAt = null;

    _logger?.debug(
      'SAFETY',
      '强度指令已下发 seq=${proposal.sequence}',
      detail: 'A=${proposal.settingA ?? '-'} B=${proposal.settingB ?? '-'}',
    );
  }

  /// 计算某通道本 tick 的下一步。返回 null 表示该通道无需变更。
  int? _stepFor(ChannelId id) {
    // 每次取值时都重新夹紧 desired：用户可能刚在设置页调低了上限，
    // 这样无需任何事件通知，强度就会在 ≤200ms 内自然收敛到新上限。
    final capped = _safety.clampTarget(id, desired(id));
    if (capped != desired(id)) _setDesired(id, capped);

    final current = actual(id);
    if (current == capped) return null;

    final step = _safety.rampStep(id, current: current, target: capped);
    return step == current ? null : step;
  }

  StrengthDirective _directiveFrom(_PendingCommand command) => StrengthDirective(
        sequence: command.sequence,
        modeA: command.settingA == null ? StrengthParseMode.none : StrengthParseMode.absolute,
        modeB: command.settingB == null ? StrengthParseMode.none : StrengthParseMode.absolute,
        settingA: command.settingA ?? 0,
        settingB: command.settingB ?? 0,
      );

  /// 下一个要用的序列号（不推进游标）。范围 1–15，跳过 0 ——
  /// 0 的语义是「不回报」，用它等于放弃握手。
  int _peekSequence() => (_sequenceCursor % 15) + 1;

  void _markStalled(_PendingCommand pending, DateTime at) {
    _stalled = true;
    _stallCount += 1;
    _pending = null;
    _lastSentAt = null;
    _logger?.error(
      'SAFETY',
      '连续 ${maxResends + 1} 次下发强度均未收到 B1 确认，已停止调整强度以避免超调',
      detail: '最后一次 seq=${pending.sequence}，目标 A=${pending.settingA ?? '-'} B=${pending.settingB ?? '-'}',
    );
  }

  /// 停摆后重新同步：放弃未完成的指令，把目标对齐到设备当前实际值。
  void resync() {
    _stalled = false;
    _pending = null;
    _proposal = null;
    _proposalAt = null;
    _lastSentAt = null;
    _resendCount = 0;
    _desiredA = _actualA;
    _desiredB = _actualB;
    _logger?.warn('SAFETY', '强度握手已手动重新同步，目标对齐设备实际值 A=$_actualA B=$_actualB');
  }

  /// 断线 / 重连时调用。
  ///
  /// 重连后设备会收到归零帧，因此这里把目标与实际一并清 0 —— 若保留旧的 desired，
  /// 重连瞬间就会自动爬回断线前的强度，那是一件很危险的事。
  void reset() {
    _pending = null;
    _proposal = null;
    _proposalAt = null;
    _lastSentAt = null;
    _resendCount = 0;
    _stalled = false;
    _actualA = 0;
    _actualB = 0;
    _desiredA = 0;
    _desiredB = 0;
  }

  void _setDesired(ChannelId id, int value) {
    if (id == ChannelId.a) {
      _desiredA = value;
    } else {
      _desiredB = value;
    }
  }

  @override
  String toString() => 'StrengthHandshake(desired: $_desiredA/$_desiredB, '
      'actual: $_actualA/$_actualB, pending: ${_pending?.sequence}, stalled: $_stalled)';
}
