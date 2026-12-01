import 'dart:typed_data';

import '../error/result.dart';

/// 一次扫描发现的设备。
class BleDeviceInfo {
  const BleDeviceInfo({
    required this.id,
    required this.name,
    this.rssi,
    this.serviceUuids = const <String>[],
  });

  /// 平台侧设备标识（Android 为 MAC，iOS 为系统生成的 UUID）。
  final String id;

  /// 广播名称。脉冲主机为 `47L121000`。
  final String name;

  /// 信号强度（dBm），可能为 null。
  final int? rssi;

  final List<String> serviceUuids;

  @override
  bool operator ==(Object other) => other is BleDeviceInfo && other.id == id;

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'BleDeviceInfo($name / $id / ${rssi ?? '-'}dBm)';
}

/// 连接生命周期状态。
enum ConnectionStatus {
  /// 未连接、未扫描
  idle,

  /// 扫描中
  scanning,

  /// 正在建立连接
  connecting,

  /// 已连接且 Notify 已订阅、BF 已写入
  connected,

  /// 断线后自动重连中
  reconnecting,

  /// 连接失败且不再重试
  failed;

  bool get isConnected => this == ConnectionStatus.connected;

  bool get isBusy => this == ConnectionStatus.scanning || this == ConnectionStatus.connecting || this == ConnectionStatus.reconnecting;
}

/// 一个已建立的设备会话：可写、可订阅。
///
/// 抽象出这一层的目的：让 `flutter_blue_plus` 不出现在 `core/protocol`、domain 与测试中。
/// 没有它，「协议编解码 → 帧合成 → 发送」这条主链路只能靠真机手测。
abstract interface class CoyoteSession {
  String get deviceId;

  /// 0x150B 通知流（B1 回报）。
  Stream<Uint8List> get notifications;

  /// 0x1500 电量流（百分比）。
  Stream<int> get battery;

  /// 连接状态流，false 表示已断开。
  Stream<bool> get connectionState;

  /// 写入 0x150A。**只允许 B0FrameComposer 调用**。
  Future<Result<void>> write(Uint8List frame);

  Future<void> dispose();
}

/// 蓝牙传输层接口。
abstract interface class BleTransport {
  /// 扫描结果流（每次推送当前完整列表或增量，由实现决定，UI 只做展示）。
  Stream<List<BleDeviceInfo>> get scanResults;

  /// 开始扫描。超时后自动停止。
  Future<Result<void>> startScan({Duration timeout = const Duration(seconds: 15)});

  Future<void> stopScan();

  /// 连接设备。成功返回的会话必须已完成 Notify 订阅。
  Future<Result<CoyoteSession>> connect(String deviceId);
}

/// `flutter_blue_plus` 的使用许可档位。
///
/// 该库自 2.x 起把许可声明做成了**必填的 API 参数**：非营利（个人 / 非营利组织 /
/// 教育机构）与商业用途是两档，商业用途需要付费授权。把它定义在这里而不是直接
/// 用插件自带的 `License` 枚举，是为了让 `flutter_blue_plus` 只出现在
/// `fbp_ble_transport.dart` 一个文件里（架构红线 2）。
///
/// ⚠️ **发布前必须确认档位**：以商业目的分发本应用即属于 [commercial]。
enum BleLicenseMode {
  /// 个人使用、非营利组织、教育机构。
  nonprofit,

  /// 任何商业用途、营利性组织。需要购买授权。
  commercial,
}
