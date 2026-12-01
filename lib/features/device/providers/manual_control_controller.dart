import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/protocol/waveform_models.dart';
import '../../../providers/app_providers.dart';
import '../domain/manual_control_state.dart';
import 'device_providers.dart';

/// 手动强度控制与急停。
///
/// ## 为什么手动控制与 AI 工具层共用同一个 `StrengthHandshake`
///
/// 协议规定「发出 seq≠0 的强度指令后，必须等到同序列号的 B1 才能再改强度」。
/// 若手动控制与 AI 各自持有一份握手状态，两者会互相踩：手动在等确认时 AI 抢先发一条，
/// 那条指令的序列号推进了，手动那条的确认就永远等不到 —— 表现是「AI 说话时手动调强度没反应」。
/// 共用一个实例之后，「谁在等确认」这件事全局唯一，冲突自然消失（见 `docs/04` R18）。
///
/// ## 为什么急停在这里而不是在连接控制器
///
/// 急停要做两件互相关联的事：安全层置位（全局）+ **把握手的强度目标清 0**。
/// 后者是握手器内部的意图状态，只有拿着它的地方才能保证清干净。
/// 顺带的一个好处是：急停后本快照可以**立即**刷新（目标 0、急停中），
/// 不必等设备回报 B1 —— 按停的那一刻界面就应该是停下来的样子。
///
/// ## 会话超时（`SafetyGuard.beginSession`）为什么在这里不启用
///
/// `maxSessionDuration`（默认 30s）语义是「一次波形播放会话的最长时长」，
/// 服务对象是**AI/波形库自动播放**（P3 接入）。手动控制是用户自己的手在操作，
/// 30 秒自动归零会让正常使用变得不可用（「我设到 40，它自己停了」）。
/// 手动场景下的失控风险由「一键急停」与「应用转后台时归零」覆盖。
class ManualControlController extends Notifier<ManualControlState> {
  @override
  ManualControlState build() {
    final manager = ref.watch(bleConnectionManagerProvider);

    final sub = manager.strengthUpdates.listen((_) => _refresh());
    ref.onDispose(() => unawaited(sub.cancel()));

    // 设备运行态变化（连接、断开、BF 写入、软上限变化）都会影响有效上限与可用性，
    // 因此跟着刷新。用 listen 而不是 watch：本控制器不必因为运行态变化而重建，
    // 重建会丢掉 _refreshing 等内部状态。
    ref.listen(deviceRuntimeProvider, (_, _) => _refresh());

    // 安全上限变化会改变「有效上限」（滑条的最大值）。不订阅它的话，
    // 用户将来在设置页调低上限、再回到设备页时，滑条仍按旧上限显示 ——
    // 看起来像上限没生效，而实际上强度已经收敛了。
    ref.listen(safetyConfigProvider, (_, _) => _refresh());

    // 急停态翻转（置位/解除）都要刷新。急停可能来自 AI 工具或会话超时，
    // 不只是本控制器的按钮 —— 不订阅的话，那些路径下页面上的按钮文案
    // 会一直停在旧状态。
    void onSafetyStateChanged() => _refresh();
    manager.safety.addStateListener(onSafetyStateChanged);
    ref.onDispose(() => manager.safety.removeStateListener(onSafetyStateChanged));

    return _snapshot(0);
  }

  /// 设置某通道的绝对目标值。返回是否真的发生了变化。
  ///
  /// 目标值会**立即**更新（不受速率限制），这正是「连点三次 +5 = 目标 +15」的语义。
  /// 速率限制只作用在**逼近目标的过程**上（`StrengthHandshake.contribute`）。
  bool setTarget(ChannelId channel, int value) {
    final changed = ref.read(bleConnectionManagerProvider).handshake.setTarget(channel, value);
    if (changed) _refresh();
    return changed;
  }

  /// 在目标值上叠加增量。
  bool nudge(ChannelId channel, int delta) {
    final changed = ref.read(bleConnectionManagerProvider).handshake.nudge(channel, delta);
    if (changed) _refresh();
    return changed;
  }

  /// 双通道归零（不断开连接）。
  void zeroTargets() {
    ref.read(bleConnectionManagerProvider).handshake.zeroTargets();
    _refresh();
  }

  /// 一键急停。**不弹确认** —— 它是反向操作，确认框只会延误。
  Future<void> emergencyStop({String reason = '用户急停'}) async {
    try {
      await ref.read(bleConnectionManagerProvider).emergencyStop(reason: reason);
    } finally {
      // finally 而不是顺序执行：设备侧写帧失败也必须刷新 UI ——
      // 安全层其实已经置位了，界面却还显示「未急停」是最坏的组合
      // （用户以为没停，实际停了；或者反过来以为停了实际没停）。
      _refresh();
    }
  }

  /// 解除急停。强度从 0 重新开始（刻意不恢复急停前的值）。
  Future<void> resumeFromEmergencyStop() async {
    try {
      await ref.read(bleConnectionManagerProvider).resumeFromEmergencyStop();
    } finally {
      // 同上：安全层的置位在写帧之前已经撤销，抛异常也必须让界面跟上。
      _refresh();
    }
  }

  /// 停摆后手动重新同步：放弃未完成的指令，把目标对齐设备当前实际值。
  ///
  /// 用户看到的场景是「点 +5 没反应，提示已停摆」——这个按钮就是出口。
  void resync() {
    ref.read(bleConnectionManagerProvider).handshake.resync();
    _refresh();
  }

  void _refresh() {
    if (!ref.mounted) return;
    state = _snapshot(state.revision + 1);
  }

  ManualControlState _snapshot(int revision) {
    final manager = ref.read(bleConnectionManagerProvider);
    final handshake = manager.handshake;
    final safety = manager.safety;
    return ManualControlState(
      desiredA: handshake.desired(ChannelId.a),
      desiredB: handshake.desired(ChannelId.b),
      actualA: handshake.actual(ChannelId.a),
      actualB: handshake.actual(ChannelId.b),
      capA: safety.effectiveCap(ChannelId.a),
      capB: safety.effectiveCap(ChannelId.b),
      isGateOpen: handshake.isGateOpen,
      isStalled: handshake.isStalled,
      isEmergencyStopped: safety.isEmergencyStopped,
      pendingSequence: handshake.pendingSequence,
      softLimitKnown: safety.isSoftLimitKnown,
      revision: revision,
    );
  }
}

/// 手动控制快照。
final manualControlProvider = NotifierProvider<ManualControlController, ManualControlState>(
  ManualControlController.new,
  retry: (_, _) => null,
);
