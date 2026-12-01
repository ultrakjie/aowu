import 'package:meta/meta.dart';

import '../../../core/ble/ble_transport.dart';

/// 设备运行时的**只读快照**。
///
/// ## 为什么把这么多字段打包成一个值对象
///
/// 它们全都在同一批事件上一起变化（连接状态变化、B1 回报、BF 写入、急停）。
/// 若拆成七、八个独立 provider，UI 就得 watch 七、八个 —— 而 Riverpod 3.x
/// 每个 provider 都按 `==` 过滤通知，拆开并不会减少重建次数，
/// 只会让「同一帧里读到的值来自不同时刻」这种不一致有可乘之机。
///
/// 打包之后还有一个好处：`==` 的实现就是「整份快照没变 → 不重建」，
/// 而 10Hz 的帧计数变化只在**真的变了**的时候才通知。
///
/// ⚠️ 注意 `tickLoopRunning` / `framesWritten` 这类计数字段：它们的刷新节拍
/// 来自 B1 与状态变化，**不是** 10Hz 轮询 —— 设备页不需要为「帧计数 +1」而每秒重建 10 次。
@immutable
class DeviceRuntimeState {
  const DeviceRuntimeState({
    this.status = ConnectionStatus.idle,
    this.deviceId,
    this.batteryLevel,
    this.bfConfigured = false,
    this.softLimitA,
    this.softLimitB,
    this.isEmergencyStopped = false,
    this.reconnectAttempt = 0,
    this.autoReconnect = true,
    this.framesWritten = 0,
    this.skippedWrites = 0,
    this.writeFailures = 0,
    this.droppedTicks = 0,
    this.jitterMs = 0,
    this.tickLoopRunning = false,
  });

  final ConnectionStatus status;

  /// 已连接（或正在重连）的设备 id。
  final String? deviceId;

  /// 电量百分比；null = 未知。
  final int? batteryLevel;

  /// BF 软上限是否已写入本次连接。**每次重连都会置回 false**。
  final bool bfConfigured;

  /// 已写入设备的软上限（来自本次连接的成功写入）。null = 未知。
  final int? softLimitA;
  final int? softLimitB;

  final bool isEmergencyStopped;

  /// 当前是第几次自动重连尝试（0 = 未在重连）。
  final int reconnectAttempt;

  final bool autoReconnect;

  final int framesWritten;
  final int skippedWrites;
  final int writeFailures;
  final int droppedTicks;

  /// 100ms 调度的抖动（ms）。
  final double jitterMs;

  final bool tickLoopRunning;

  bool get isConnected => status == ConnectionStatus.connected;

  /// 软上限是否确实写入过。未写入时设备的物理滚轮可能突破用户设定的上限。
  bool get softLimitKnown => softLimitA != null && softLimitB != null;

  /// 是否一切就绪、可以开始手动调强度。
  ///
  /// 条件是「已连接」而不是「已连接且 BF 已写」：`connect()` 的契约是
  /// **BF 写失败即判定连接失败**，因此 `connected` 已经蕴含 `bfConfigured`。
  /// 这里仍然把 `bfConfigured` 单列出来，是为了在 UI 上把它显示成一条独立事实，
  /// 让「重连后为什么强度是 0」这类问题一眼可见。
  bool get readyForOutput => isConnected && bfConfigured && !isEmergencyStopped;

  DeviceRuntimeState copyWith({
    ConnectionStatus? status,
    String? deviceId,
    int? batteryLevel,
    bool? bfConfigured,
    int? softLimitA,
    int? softLimitB,
    bool? isEmergencyStopped,
    int? reconnectAttempt,
    bool? autoReconnect,
    int? framesWritten,
    int? skippedWrites,
    int? writeFailures,
    int? droppedTicks,
    double? jitterMs,
    bool? tickLoopRunning,
    bool clearDeviceId = false,
    bool clearBattery = false,
    bool clearSoftLimit = false,
  }) =>
      DeviceRuntimeState(
        status: status ?? this.status,
        deviceId: clearDeviceId ? null : (deviceId ?? this.deviceId),
        batteryLevel: clearBattery ? null : (batteryLevel ?? this.batteryLevel),
        bfConfigured: bfConfigured ?? this.bfConfigured,
        softLimitA: clearSoftLimit ? null : (softLimitA ?? this.softLimitA),
        softLimitB: clearSoftLimit ? null : (softLimitB ?? this.softLimitB),
        isEmergencyStopped: isEmergencyStopped ?? this.isEmergencyStopped,
        reconnectAttempt: reconnectAttempt ?? this.reconnectAttempt,
        autoReconnect: autoReconnect ?? this.autoReconnect,
        framesWritten: framesWritten ?? this.framesWritten,
        skippedWrites: skippedWrites ?? this.skippedWrites,
        writeFailures: writeFailures ?? this.writeFailures,
        droppedTicks: droppedTicks ?? this.droppedTicks,
        jitterMs: jitterMs ?? this.jitterMs,
        tickLoopRunning: tickLoopRunning ?? this.tickLoopRunning,
      );

  @override
  bool operator ==(Object other) =>
      other is DeviceRuntimeState &&
      other.status == status &&
      other.deviceId == deviceId &&
      other.batteryLevel == batteryLevel &&
      other.bfConfigured == bfConfigured &&
      other.softLimitA == softLimitA &&
      other.softLimitB == softLimitB &&
      other.isEmergencyStopped == isEmergencyStopped &&
      other.reconnectAttempt == reconnectAttempt &&
      other.autoReconnect == autoReconnect &&
      other.framesWritten == framesWritten &&
      other.skippedWrites == skippedWrites &&
      other.writeFailures == writeFailures &&
      other.droppedTicks == droppedTicks &&
      other.jitterMs == jitterMs &&
      other.tickLoopRunning == tickLoopRunning;

  @override
  int get hashCode => Object.hash(
        status,
        deviceId,
        batteryLevel,
        bfConfigured,
        softLimitA,
        softLimitB,
        isEmergencyStopped,
        reconnectAttempt,
        autoReconnect,
        framesWritten,
        skippedWrites,
        writeFailures,
        droppedTicks,
        jitterMs,
        tickLoopRunning,
      );

  @override
  String toString() => 'DeviceRuntimeState(${status.name}, device: $deviceId, '
      'battery: ${batteryLevel ?? '-'}, bf: $bfConfigured, frames: $framesWritten)';
}
