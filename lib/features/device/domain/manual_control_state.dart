import 'package:meta/meta.dart';

import '../../../core/protocol/waveform_models.dart';

/// 手动控制的只读快照。
///
/// ## 「目标值」与「实际值」为什么必须分开显示
///
/// 强度是经**序列号握手**逐 tick 逼近的（见 `docs/02-...` §8），因此存在一个
/// 持续 100–500ms 的中间态。只显示其中之一都会让人误判：
/// - 只显示目标：用户觉得「我拖到 60 了，设备怎么没反应」；
/// - 只显示实际：用户觉得「我点了 +5，是不是丢了」。
///
/// 两者同时显示，并且在实际值与目标值不一致时用琥珀色标出，
/// 「正在逼近」这件事就变得可见了。
@immutable
class ManualControlState {
  const ManualControlState({
    this.desiredA = 0,
    this.desiredB = 0,
    this.actualA = 0,
    this.actualB = 0,
    this.capA = 0,
    this.capB = 0,
    this.isGateOpen = true,
    this.isStalled = false,
    this.isEmergencyStopped = false,
    this.pendingSequence,
    this.softLimitKnown = false,
    this.revision = 0,
  });

  /// 我们想要的强度（已被安全上限夹紧）。
  final int desiredA;
  final int desiredB;

  /// 设备最近回报的实际强度（B1）。
  final int actualA;
  final int actualB;

  /// 有效上限 = `min(用户配置上限, 设备软上限)`。
  final int capA;
  final int capB;

  /// 握手门控是否空闲（可以立即下发新的强度指令）。
  final bool isGateOpen;

  /// 是否已停摆：连续重发仍拿不到 B1 确认，已停止调整强度。
  ///
  /// 停摆是一个**必须让用户看见**的状态 —— 它的表现是「点 +5 没反应」，
  /// 不提示的话用户只会以为按钮坏了。
  final bool isStalled;

  final bool isEmergencyStopped;

  /// 正在等待确认的序列号；null = 无在途指令。
  final int? pendingSequence;

  /// 设备软上限是否已知（即本次连接是否成功写过 BF）。
  final bool softLimitKnown;

  /// 每次刷新自增。
  ///
  /// 存在的唯一目的：让「需要重读设备计数的部件」有一个精确的刷新节拍。
  /// 强度不变时（例如只是帧计数增长）[desiredA] 等字段全都相等，
  /// 值相等过滤会让这些部件收不到通知 —— 这正是我们要的效果。
  final int revision;

  int desired(ChannelId channel) => channel == ChannelId.a ? desiredA : desiredB;

  int actual(ChannelId channel) => channel == ChannelId.a ? actualA : actualB;

  int cap(ChannelId channel) => channel == ChannelId.a ? capA : capB;

  /// 某通道是否正在逼近目标（实际 ≠ 目标）。
  bool isConverging(ChannelId channel) => actual(channel) != desired(channel);

  @override
  bool operator ==(Object other) =>
      other is ManualControlState &&
      other.desiredA == desiredA &&
      other.desiredB == desiredB &&
      other.actualA == actualA &&
      other.actualB == actualB &&
      other.capA == capA &&
      other.capB == capB &&
      other.isGateOpen == isGateOpen &&
      other.isStalled == isStalled &&
      other.isEmergencyStopped == isEmergencyStopped &&
      other.pendingSequence == pendingSequence &&
      other.softLimitKnown == softLimitKnown &&
      other.revision == revision;

  @override
  int get hashCode => Object.hash(
        desiredA,
        desiredB,
        actualA,
        actualB,
        capA,
        capB,
        isGateOpen,
        isStalled,
        isEmergencyStopped,
        pendingSequence,
        softLimitKnown,
        revision,
      );

  @override
  String toString() => 'ManualControlState(desired: $desiredA/$desiredB, '
      'actual: $actualA/$actualB, cap: $capA/$capB, gate: $isGateOpen, stalled: $isStalled)';
}
