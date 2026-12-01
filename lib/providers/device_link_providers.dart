import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meta/meta.dart';

import '../core/ble/ble_transport.dart';
import '../core/error/result.dart';
import '../core/protocol/waveform_models.dart';
import '../features/device/providers/device_providers.dart';
import '../features/device/providers/manual_control_controller.dart';
import '../features/waveform/providers/waveform_providers.dart';
import 'app_providers.dart';
import 'output_plan.dart';

/// 「设备连接」相关的**跨 feature 只读视图**。
///
/// ## 为什么需要这个文件（而不是让设置页直接读 `deviceRuntimeProvider`）
///
/// `deviceRuntimeProvider` 住在 `features/device/providers/`。设置页与对话页若
/// 直接 import 它，就是 `features/settings` → `features/device` 的跨 feature import
/// （架构红线 1）。
///
/// 而它们确实需要**同一份**连接状态：设置页要显示状态徽标、对话页要判断
/// 「能不能下发波形」。把状态复制一份是不行的 —— 两份状态迟早会不一致，
/// 而症状是「设备页显示已连接，对话页说设备未连接」。
///
/// 所以这里做**单向的窄接口**：只暴露展示需要的几个字段，且用本文件定义的
/// 值对象承载。消费方因此既拿得到数据，又不必认识 `DeviceRuntimeState` 这个类型。
///
/// ## 为什么不能直接写进 `app_providers.dart`
///
/// `features/device/providers/device_providers.dart` 自己就 import 了
/// `app_providers.dart`（取组合根的单例）。若 `app_providers` 反向 import 它，
/// 就成环了。
///
/// ## 依赖方向
///
/// ```text
/// features/device/providers  ──▶  providers/app_providers
///             │                            ▲
///             └──▶ providers/device_link_providers
///                            ▲
///        features/{settings,chat} ─────────┘
/// ```
@immutable
class DeviceLinkSummary {
  const DeviceLinkSummary({
    required this.status,
    this.batteryLevel,
    this.bfConfigured = false,
    this.emergencyStopped = false,
    this.softLimitA = 0,
    this.softLimitB = 0,
  });

  final ConnectionStatus status;

  final int? batteryLevel;

  /// 软上限是否已写入设备。未写入时不允许出力（这是协议层的前提条件）。
  final bool bfConfigured;

  final bool emergencyStopped;

  final int softLimitA;
  final int softLimitB;

  bool get isConnected => status == ConnectionStatus.connected;

  /// 是否具备下发波形/强度的前提条件。
  bool get readyForOutput =>
      isConnected && bfConfigured && !emergencyStopped;

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is DeviceLinkSummary &&
        other.status == status &&
        other.batteryLevel == batteryLevel &&
        other.bfConfigured == bfConfigured &&
        other.emergencyStopped == emergencyStopped &&
        other.softLimitA == softLimitA &&
        other.softLimitB == softLimitB;
  }

  @override
  int get hashCode => Object.hash(
        status,
        batteryLevel,
        bfConfigured,
        emergencyStopped,
        softLimitA,
        softLimitB,
      );
}

/// 设备连接的展示摘要。
///
/// ⚠️ 值对象实现了 `==`，所以「B1 回报但一切没变」不会触发重建 ——
/// 这是 Riverpod 3.x 用 `==` 过滤通知的前提（见 docs/01 §2.1）。
final deviceLinkProvider = Provider<DeviceLinkSummary>((ref) {
  final runtime = ref.watch(deviceRuntimeProvider);
  return DeviceLinkSummary(
    status: runtime.status,
    batteryLevel: runtime.batteryLevel,
    bfConfigured: runtime.bfConfigured,
    emergencyStopped: runtime.isEmergencyStopped,
    // softLimit 在未写入/断开时是 null —— 对展示层来说「不知道」和「0」
    // 是同一件事（都没写进设备），收敛成 0 让值对象保持非可空。
    softLimitA: runtime.softLimitA ?? 0,
    softLimitB: runtime.softLimitB ?? 0,
  );
});

/// 对话 system prompt 注入用的设备快照（docs/03 §7.2）。
///
/// ## 为什么单独一个 provider 而不是塞进 [DeviceLinkSummary]
///
/// 强度值来自手动控制快照（B1 回报期间会以 ~10Hz 变化）、播放名来自
/// 波形播放状态（每帧都变）。若并进 `deviceLinkProvider`，设置页里
/// watch 它的「当前连接」行会在波形播放时跟着 10Hz 重建。
/// 这里用 `select` 把两个高频源压成**低频投影**：只有数值真正变化时
/// （强度改变 / 播放名改变）才通知订阅者。
@immutable
class ChatDeviceState {
  const ChatDeviceState({
    required this.connected,
    this.batteryLevel,
    required this.strengthA,
    required this.strengthB,
    required this.softLimitA,
    required this.softLimitB,
    required this.userCapA,
    required this.userCapB,
    this.playingWaveform,
  });

  final bool connected;
  final int? batteryLevel;
  final int strengthA;
  final int strengthB;
  final int softLimitA;
  final int softLimitB;
  final int userCapA;
  final int userCapB;
  final String? playingWaveform;

  @override
  bool operator ==(Object other) =>
      other is ChatDeviceState &&
      other.connected == connected &&
      other.batteryLevel == batteryLevel &&
      other.strengthA == strengthA &&
      other.strengthB == strengthB &&
      other.softLimitA == softLimitA &&
      other.softLimitB == softLimitB &&
      other.userCapA == userCapA &&
      other.userCapB == userCapB &&
      other.playingWaveform == playingWaveform;

  @override
  int get hashCode => Object.hash(connected, batteryLevel, strengthA, strengthB, softLimitA,
      softLimitB, userCapA, userCapB, playingWaveform);
}

final chatDeviceStateProvider = Provider<ChatDeviceState>((ref) {
  final link = ref.watch(deviceLinkProvider);
  final safety = ref.watch(safetyConfigProvider);
  // select 压频：播放中的帧级进度不会流到这里。
  final (strengthA, strengthB) = ref.watch(
    manualControlProvider.select((s) => (s.actualA, s.actualB)),
  );
  final playing = ref.watch(
    wavePlaybackProvider.select(
      (s) => s.hasPattern && !s.isFinished ? s.name : null,
    ),
  );

  return ChatDeviceState(
    connected: link.isConnected,
    batteryLevel: link.batteryLevel,
    strengthA: strengthA,
    strengthB: strengthB,
    softLimitA: link.softLimitA,
    softLimitB: link.softLimitB,
    userCapA: safety.hardMaxStrengthA,
    userCapB: safety.hardMaxStrengthB,
    playingWaveform: playing,
  );
});

/// 一键急停的**动作出口**（对话页悬浮急停按钮用）。
///
/// 为什么是「返回闭包的 provider」而不是暴露 ManualControlController：
/// 后者住在 device feature，chat 直接读它就是跨 feature import（红线 1）。
/// wiring 层把动作包成无参闭包交出去，调用方不需要认识任何设备类型。
final emergencyStopActionProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    // 与工具层同序：先停波形（会话计时）再急停（握手目标清零 + 安全层置位）。
    ref.read(wavePlaybackProvider.notifier).stop(reason: '对话页急停');
    await ref.read(manualControlProvider.notifier).emergencyStop(reason: '对话页急停');
  };
});

// ==================================================================
// 暂停 / 继续
// ==================================================================

/// 暂停前的输出快照。
///
/// 只记「强度目标」与「波形 id」，不记实际强度：恢复时用户要的是
/// 「回到我刚才设的那个值」，而不是「回到设备当时恰好爬到的那一档」。
@immutable
class PausedOutput {
  const PausedOutput({required this.a, required this.b, this.patternId});

  final int a;
  final int b;

  /// 暂停时正在播的波形（可能为空：只调强度没播波形）。
  final String? patternId;

  bool get hasStrength => a > 0 || b > 0;

  @override
  bool operator ==(Object other) =>
      other is PausedOutput && other.a == a && other.b == b && other.patternId == patternId;

  @override
  int get hashCode => Object.hash(a, b, patternId);

  @override
  String toString() => 'PausedOutput(A:$a, B:$b, wave: $patternId)';
}

class PausedOutputController extends Notifier<PausedOutput?> {
  @override
  PausedOutput? build() => null;

  void remember(PausedOutput value) => state = value;

  void clear() => state = null;
}

/// 当前是否有可恢复的暂停。对话页据此切换「暂停 / 继续」按钮文案。
final pausedOutputProvider = NotifierProvider<PausedOutputController, PausedOutput?>(
  PausedOutputController.new,
  retry: (_, _) => null,
);

/// 暂停输出的动作出口（对话页快捷按钮）。
///
/// 与「停止」的区别：停止丢弃一切（波形、目标、位置），暂停把这一切
/// 记在 [pausedOutputProvider] 里，等用户点继续时原样接回去。
final pauseOutputActionProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    final manual = ref.read(manualControlProvider);
    final playback = ref.read(wavePlaybackProvider);
    // 计划也算「输出中」：可能这一刻强度还是 0（刚起头），但马上就会动起来。
    final planRunning = ref.read(outputPlanProvider).isRunning;
    final nothingToPause =
        manual.desiredA + manual.desiredB == 0 && !playback.isPlaying && !planRunning;
    if (nothingToPause) return;

    ref.read(pausedOutputProvider.notifier).remember(
          PausedOutput(
            a: manual.desiredA,
            b: manual.desiredB,
            patternId: playback.patternId,
          ),
        );

    // 计划必须一起冻结：否则用户点了暂停，200ms 后下一个 step 又把强度加上去 ——
    // 现象是「暂停按钮只能管两秒」。
    ref.read(outputPlanProvider.notifier).pause();

    // 先停波形（这一步会释放会话租约），再清强度目标：
    // 反过来会让强度在「仍有授权」时先掉到 0，出现一次无意义的爬升中断。
    ref.read(wavePlaybackProvider.notifier).pause();
    ref.read(manualControlProvider.notifier).zeroTargets();
  };
});

/// 继续输出的动作出口。
final resumeOutputActionProvider = Provider<Future<void> Function()>((ref) {
  return () async {
    final saved = ref.read(pausedOutputProvider);
    if (saved == null) return;

    // 先恢复波形（它负责重新申请租约），再恢复强度 ——
    // 顺序反了的话，强度会在「还没有授权」的瞬间被 tick 归零，
    // 用户看到的是「点了继续，强度自己掉回去了」。
    ref.read(wavePlaybackProvider.notifier).resume();
    if (saved.a > 0) {
      ref.read(manualControlProvider.notifier).setTarget(ChannelId.a, saved.a);
    }
    if (saved.b > 0) {
      ref.read(manualControlProvider.notifier).setTarget(ChannelId.b, saved.b);
    }
    // 计划最后恢复：此时租约与强度都已就位，它接着走不会踩空。
    ref.read(outputPlanProvider.notifier).resume();
    ref.read(pausedOutputProvider.notifier).clear();
  };
});

// ==================================================================
// 对话页实时输出视图
// ==================================================================

/// 对话页「实时输出条」的数据源。
///
/// 为什么在 wiring 层而不是 chat 直接读 `manualControlProvider`：
/// 后者住在 `features/device/providers`，chat 读它就是跨 feature import（红线 1）。
///
/// 字段刻意**不含播放位置**：位置每 100ms 变一次，放进来会让整条
/// 每次 tick 重建。进度条自己订阅（见 `PlaybackProgress` 组件）。
@immutable
class ChatOutputSnapshot {
  const ChatOutputSnapshot({
    required this.strengthA,
    required this.strengthB,
    required this.capA,
    required this.capB,
    required this.isPlaying,
    required this.isPaused,
    this.waveName,
    this.patternId,
  });

  final int strengthA;
  final int strengthB;
  final int capA;
  final int capB;
  final bool isPlaying;
  final bool isPaused;
  final String? waveName;
  final String? patternId;

  /// 有任何输出（强度非零、正在播、或暂停待续）时整条显示。
  bool get hasOutput => strengthA + strengthB > 0 || isPlaying || isPaused;

  bool get hasWaveform => patternId != null;

  @override
  bool operator ==(Object other) =>
      other is ChatOutputSnapshot &&
      other.strengthA == strengthA &&
      other.strengthB == strengthB &&
      other.capA == capA &&
      other.capB == capB &&
      other.isPlaying == isPlaying &&
      other.isPaused == isPaused &&
      other.waveName == waveName &&
      other.patternId == patternId;

  @override
  int get hashCode => Object.hash(
        strengthA,
        strengthB,
        capA,
        capB,
        isPlaying,
        isPaused,
        waveName,
        patternId,
      );
}

final chatOutputProvider = Provider<ChatOutputSnapshot>((ref) {
  final strength = ref.watch(
    manualControlProvider.select((s) => (s.actualA, s.actualB, s.capA, s.capB)),
  );
  final playback = ref.watch(
    wavePlaybackProvider.select((s) => (s.name, s.isPlaying, s.isPaused, s.patternId)),
  );
  return ChatOutputSnapshot(
    strengthA: strength.$1,
    strengthB: strength.$2,
    capA: strength.$3,
    capB: strength.$4,
    isPlaying: playback.$2,
    isPaused: playback.$3,
    waveName: playback.$1,
    patternId: playback.$4,
  );
});

/// 当前播放中的波形对象。只在**波形换了**时重建，不随帧变化。
final chatWavePatternProvider = Provider<WavePattern?>((ref) {
  final patternId = ref.watch(wavePlaybackProvider.select((s) => s.patternId));
  if (patternId == null) return null;
  return ref.read(wavePlaybackProvider.notifier).player?.pattern;
});

/// 播放进度（0–1）。单独成 provider，让只有进度条跟着 10Hz 重建。
final chatPlaybackProgressProvider = Provider<double>((ref) {
  return ref.watch(wavePlaybackProvider.select((s) => s.progress));
});

/// 把某通道的**设备软上限**（BF）改成 [value] 并立即写入设备。
///
/// 为什么需要这个出口：`SafetyConfig.hardMaxStrength*` 与 `BFConfig.softLimit*`
/// 是两件事 ——
/// - 前者是 **App 侧**的夹紧上限（AI 与滑条都被它夹）；
/// - 后者是写进**设备**的硬件软上限（防止物理滚轮把强度推到危险值）。
///
/// 只调前者不调后者，会出现「App 允许 80、强度到 50 就上不去」：
/// 设备端按旧软上限截断了。设置页调高上限后因此要问一句。
final syncSoftLimitToDeviceProvider =
    Provider<Future<Result<void>> Function(ChannelId channel, int value)>((ref) {
  return (channel, value) async {
    ref.read(bfConfigProvider.notifier).setSoftLimit(channel, value);
    // applyBfConfig 内部会「写设备 → 落盘」，失败时返回 Err 由调用方提示。
    return ref.read(deviceRuntimeProvider.notifier).applyBfConfig();
  };
});
