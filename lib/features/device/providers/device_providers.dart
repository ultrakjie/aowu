import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ble/ble_transport.dart';
import '../../../core/ble/safety_guard.dart';
import '../../../core/error/app_failure.dart';
import '../../../core/error/result.dart';
import '../../../core/protocol/waveform_models.dart';
import '../../../providers/app_providers.dart';
import '../data/device_repository.dart';
import '../domain/device_runtime_state.dart';
import '../domain/device_scan_state.dart';

/// 设备运行态的只读快照。
///
/// 三条刷新路径，覆盖了「设备状态可能变化」的全部来源：
/// 1. 连接状态变化（连接/断开/重连）；
/// 2. B1 回报与电量回报；
/// 3. 安全层事件（急停，含将来由会话超时自动触发的急停）。
///
/// **刻意没有 10Hz 定时器**：帧计数只在真的有帧写出去之后再刷新，
/// 而不是每秒把设备页重建 10 次。
class DeviceRuntimeController extends Notifier<DeviceRuntimeState> {
  @override
  DeviceRuntimeState build() {
    final manager = ref.watch(bleConnectionManagerProvider);
    final safety = ref.watch(safetyGuardProvider);

    // BF 配置从本地读入一次。放在这里而不是 app 级的 provider 初始化里：
    // 设备页是唯一会用到它的界面，读一次的成本落在真正需要它的时刻。
    unawaited(
      ref.read(bfConfigProvider.notifier).ensureLoaded().then((_) {
        if (ref.mounted) _refresh();
      }),
    );

    final subs = <StreamSubscription<Object?>>[
      manager.statusChanges.listen((_) => _refresh()),
      manager.batteryUpdates.listen((_) => _refresh()),
      manager.strengthUpdates.listen((_) => _refresh()),
    ];

    void onEmergencyEvent(SafetyEvent event) => _refresh();
    safety.addEmergencyListener(onEmergencyEvent);

    // 解除急停**不会**触发 emergencyListener（那一路的语义是「急停发生了」，
    // 用于驱动设备侧归零）。如果只订阅它，设备页会一直停在「已急停」——
    // 用户点了「解除急停」看不到任何变化，就会认为按钮失效。
    void onSafetyStateChanged() => _refresh();
    safety.addStateListener(onSafetyStateChanged);

    ref.onDispose(() {
      for (final sub in subs) {
        unawaited(sub.cancel());
      }
      safety.removeEmergencyListener(onEmergencyEvent);
      safety.removeStateListener(onSafetyStateChanged);
    });

    return _snapshot();
  }

  /// 连接设备。
  ///
  /// [deviceName] 用于持久化「上次连接的设备」，便于下次一键重连。
  Future<Result<void>> connect(String deviceId, {String? deviceName}) async {
    await ref.read(bfConfigProvider.notifier).ensureLoaded();

    final result = await ref.read(bleConnectionManagerProvider).connect(deviceId);
    if (result.isOk) {
      await ref.read(lastDeviceProvider.notifier).remember(
            LastDevice(id: deviceId, name: deviceName ?? '未知设备'),
          );
    }
    _refresh();
    return result;
  }

  /// 连接上次使用过的设备。
  Future<Result<void>> connectLast() async {
    final last = ref.read(lastDeviceProvider);
    if (last == null) {
      return const Result.err(BleFailure('没有可重连的历史设备', kind: BleFailureKind.deviceNotFound));
    }
    return connect(last.id, deviceName: last.name);
  }

  /// 主动断开（不会触发自动重连）。
  Future<void> disconnect() async {
    await ref.read(bleConnectionManagerProvider).disconnect();
    _refresh();
  }

  /// 把当前 BF 配置写入设备，并落盘。
  ///
  /// 两步都要做，缺一不可：
  /// - 写设备 → 立即生效（但设备不回报，我们只能确认「已经写下去」）；
  /// - 落盘 → 下次连接（含自动重连）才能把同一个值重写回去。
  ///
  /// 失败时**不**回滚内存态：内存里的值正是用户的意图，重试一次即可；
  /// 回滚会让用户看到「刚设的值自己变回去了」，比失败提示更难理解。
  Future<Result<void>> applyBfConfig() async {
    final config = ref.read(bfConfigProvider);
    final result = await ref.read(bleConnectionManagerProvider).applyBfConfig(config);
    if (result.isOk) {
      final saved = await ref.read(bfConfigProvider.notifier).persist();
      if (saved.isErr) {
        ref.read(appLoggerProvider).warn('BLE', '软上限已写入设备，但本地保存失败：${saved.failureOrNull?.message}');
      }
    }
    _refresh();
    return result;
  }

  Future<void> setAutoReconnect(bool on) async {
    ref.read(bleConnectionManagerProvider).setAutoReconnect(on);
    state = state.copyWith(autoReconnect: on);
    await ref.read(deviceRepositoryProvider).setAutoReconnect(on);
  }

  /// 读取本地保存的自动重连开关并应用到管理器。
  Future<void> restoreAutoReconnect() async {
    final on = await ref.read(deviceRepositoryProvider).autoReconnect();
    ref.read(bleConnectionManagerProvider).setAutoReconnect(on);
    state = state.copyWith(autoReconnect: on);
  }

  void _refresh() {
    if (!ref.mounted) return;
    state = _snapshot();
  }

  DeviceRuntimeState _snapshot() {
    final manager = ref.read(bleConnectionManagerProvider);
    final safety = ref.read(safetyGuardProvider);
    return DeviceRuntimeState(
      status: manager.status,
      deviceId: manager.connectedDeviceId,
      batteryLevel: manager.batteryLevel,
      bfConfigured: manager.bfConfigured,
      softLimitA: safety.softLimitOf(ChannelId.a),
      softLimitB: safety.softLimitOf(ChannelId.b),
      isEmergencyStopped: safety.isEmergencyStopped,
      reconnectAttempt: manager.reconnectAttempt,
      autoReconnect: manager.autoReconnectEnabled,
      framesWritten: manager.framesWritten,
      skippedWrites: manager.skippedWrites,
      writeFailures: manager.writeFailures,
      droppedTicks: manager.droppedTicks,
      jitterMs: manager.tickJitterMs,
      tickLoopRunning: manager.isTickLoopRunning,
    );
  }
}

/// 设备运行态。
final deviceRuntimeProvider = NotifierProvider<DeviceRuntimeController, DeviceRuntimeState>(
  DeviceRuntimeController.new,
  retry: (_, _) => null,
);

/// 扫描状态。
class DeviceScanController extends Notifier<DeviceScanState> {
  @override
  DeviceScanState build() {
    final manager = ref.watch(bleConnectionManagerProvider);

    final subs = <StreamSubscription<Object?>>[
      manager.scanResults.listen((devices) {
        if (!ref.mounted) return;
        state = state.copyWith(devices: devices);
      }),
      // `isScanning` 是管理器说了算，不由本控制器自己记账 ——
      // 扫描会因超时、连接、错误等三种原因结束，分散记账必然漏掉一种。
      manager.statusChanges.listen((status) {
        if (!ref.mounted) return;
        state = state.copyWith(isScanning: status == ConnectionStatus.scanning);
      }),
    ];
    ref.onDispose(() {
      for (final sub in subs) {
        unawaited(sub.cancel());
      }
    });
    return const DeviceScanState();
  }

  Future<Result<void>> start({Duration timeout = const Duration(seconds: 15)}) async {
    state = state.copyWith(
      isScanning: true,
      scanCount: state.scanCount + 1,
      devices: const <BleDeviceInfo>[],
      clearFailure: true,
    );
    final result = await ref.read(bleConnectionManagerProvider).startScan(timeout: timeout);
    if (!ref.mounted) return result;
    if (result.isErr) {
      state = state.copyWith(isScanning: false, lastFailure: result.failureOrNull);
    }
    return result;
  }

  Future<void> stop() async {
    await ref.read(bleConnectionManagerProvider).stopScan();
    if (ref.mounted) state = state.copyWith(isScanning: false);
  }
}

final deviceScanProvider = NotifierProvider<DeviceScanController, DeviceScanState>(
  DeviceScanController.new,
  retry: (_, _) => null,
);

/// 上次连接过的设备（用于一键重连）。
class LastDeviceController extends Notifier<LastDevice?> {
  @override
  LastDevice? build() {
    var disposed = false;
    ref.onDispose(() => disposed = true);
    unawaited(
      ref.read(deviceRepositoryProvider).lastDevice().then((device) {
        if (disposed || device == null) return;
        state = device;
      }),
    );
    return null;
  }

  Future<void> remember(LastDevice device) async {
    state = device;
    await ref.read(deviceRepositoryProvider).saveLastDevice(device);
  }

  Future<void> forget() async {
    state = null;
    await ref.read(deviceRepositoryProvider).clearLastDevice();
  }
}

final lastDeviceProvider = NotifierProvider<LastDeviceController, LastDevice?>(
  LastDeviceController.new,
  retry: (_, _) => null,
);
