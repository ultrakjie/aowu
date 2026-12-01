import 'package:meta/meta.dart';

import '../../../core/ble/ble_constants.dart';
import '../../../core/ble/ble_transport.dart';
import '../../../core/error/app_failure.dart';

/// 扫描状态。
///
/// ## 为什么需要 [scanCount] 而不是只用一个 `isScanning`
///
/// 「扫描结束但列表为空」有两种完全不同的含义：
/// 1. 还没扫过 → 应该显示「点下方按钮开始扫描」；
/// 2. 扫过一轮没找到 → 应该显示「未发现设备」并给出排查建议
///    （设备是否开机 / 是否已被其它手机连接 / 蓝牙权限）。
///
/// 只看 `isScanning == false` 分不出这两者，UI 就必然要说错话。
@immutable
class DeviceScanState {
  const DeviceScanState({
    this.isScanning = false,
    this.devices = const <BleDeviceInfo>[],
    this.scanCount = 0,
    this.lastFailure,
  });

  final bool isScanning;

  /// 最近一轮扫描看到的全部设备（含非目标设备）。
  final List<BleDeviceInfo> devices;

  /// 已完成的扫描轮次。
  final int scanCount;

  /// 最近一次扫描的错误（权限、蓝牙未开）。
  final AppFailure? lastFailure;

  /// 是否从未扫描过。
  bool get neverScanned => scanCount == 0 && !isScanning;

  /// 扫描过但没有结果。
  bool get scannedButEmpty => scanCount > 0 && devices.isEmpty;

  /// 只保留目标设备（郊狼主机 / 无线传感器）。
  List<BleDeviceInfo> get targets =>
      devices.where((d) => isTargetDeviceName(d.name)).toList(growable: false);

  /// 非目标设备。
  List<BleDeviceInfo> get others =>
      devices.where((d) => !isTargetDeviceName(d.name)).toList(growable: false);

  DeviceScanState copyWith({
    bool? isScanning,
    List<BleDeviceInfo>? devices,
    int? scanCount,
    AppFailure? lastFailure,
    bool clearFailure = false,
  }) =>
      DeviceScanState(
        isScanning: isScanning ?? this.isScanning,
        devices: devices ?? this.devices,
        scanCount: scanCount ?? this.scanCount,
        lastFailure: clearFailure ? null : (lastFailure ?? this.lastFailure),
      );

  @override
  bool operator ==(Object other) =>
      other is DeviceScanState &&
      other.isScanning == isScanning &&
      other.scanCount == scanCount &&
      other.lastFailure == lastFailure &&
      _sameDevices(other.devices, devices);

  static bool _sameDevices(List<BleDeviceInfo> a, List<BleDeviceInfo> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(isScanning, scanCount, lastFailure, Object.hashAll(devices));

  @override
  String toString() => 'DeviceScanState(scanning: $isScanning, devices: ${devices.length}, rounds: $scanCount)';
}

/// 广播名是否属于本应用的目标设备。
///
/// 放在 domain 而不是 UI 里：扫描页的「非目标设备」降权显示、连接前的一次
/// 二次确认、以及将来的「自动重连只连目标设备」都要用它。
bool isTargetDeviceName(String name) => CoyoteDeviceNames.targets.contains(name);
