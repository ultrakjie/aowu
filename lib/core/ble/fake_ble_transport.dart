import 'dart:async';
import 'dart:typed_data';

import '../error/app_failure.dart';
import '../error/result.dart';
import '../utils/hex.dart';
import 'ble_constants.dart';
import 'ble_transport.dart';

/// 可编程的假蓝牙传输层。
///
/// 两个用途：
/// 1. **单元 / 集成测试**：无需真机即可驱动完整的「对话 → 工具 → 帧 → 设备」链路。
/// 2. **演示模式**：没有设备时也能预览 UI 与 AI 闭环，设置页可开关。
///
/// 它会记录所有写入的帧，测试可直接对帧内容做断言。
class FakeBleTransport implements BleTransport {
  FakeBleTransport({this.devices = defaultDevices, this.connectDelay = Duration.zero, this.writeDelay = Duration.zero});

  static const List<BleDeviceInfo> defaultDevices = [
    BleDeviceInfo(id: 'AA:BB:CC:DD:EE:01', name: CoyoteDeviceNames.host3, rssi: -52),
    BleDeviceInfo(id: 'AA:BB:CC:DD:EE:02', name: CoyoteDeviceNames.sensor, rssi: -70),
    BleDeviceInfo(id: 'AA:BB:CC:DD:EE:03', name: 'Some Other Speaker', rssi: -88),
  ];

  /// 扫描时对外暴露的设备列表。
  List<BleDeviceInfo> devices;

  /// 模拟连接耗时，用于测试 loading 态。
  Duration connectDelay;

  /// 模拟写入耗时。设为 `Duration(milliseconds: 12)` 可复现真实链路抖动。
  Duration writeDelay;

  /// 连接时直接失败，用于测试错误分支。
  AppFailure? connectFailure;

  final _scanController = StreamController<List<BleDeviceInfo>>.broadcast();
  final List<String> scanCalls = <String>[];
  bool isScanning = false;

  @override
  Stream<List<BleDeviceInfo>> get scanResults => _scanController.stream;

  @override
  Future<Result<void>> startScan({Duration timeout = const Duration(seconds: 15)}) async {
    isScanning = true;
    scanCalls.add('start');
    _scanController.add(List.unmodifiable(devices));
    return const Result.ok(null);
  }

  @override
  Future<void> stopScan() async {
    isScanning = false;
    scanCalls.add('stop');
  }

  @override
  Future<Result<CoyoteSession>> connect(String deviceId) async {
    if (connectDelay > Duration.zero) {
      await Future<void>.delayed(connectDelay);
    }
    final failure = connectFailure;
    if (failure != null) {
      return Result.err(failure);
    }
    final session = FakeCoyoteSession(deviceId: deviceId, writeDelay: writeDelay);
    _sessions.add(session);
    return Result.ok(session);
  }

  final List<FakeCoyoteSession> _sessions = <FakeCoyoteSession>[];

  /// 最近一次连接的会话。测试用它注入 B1 / 电量。
  FakeCoyoteSession get lastSession {
    if (_sessions.isEmpty) {
      throw StateError('尚未建立任何会话，请先调用 connect()');
    }
    return _sessions.last;
  }

  List<FakeCoyoteSession> get sessions => List.unmodifiable(_sessions);

  /// 所有会话写入过的帧（按时间顺序）。
  List<Uint8List> get allWrittenFrames => [for (final s in _sessions) ...s.writtenFrames];

  /// 所有写入帧的 HEX 表示，便于直接断言。
  List<String> get allWrittenHex => [for (final f in allWrittenFrames) HexUtil.toHex(f)];

  Future<void> dispose() async {
    for (final session in _sessions) {
      await session.dispose();
    }
    _sessions.clear();
    await _scanController.close();
  }
}

/// 假会话：记录写入、可注入通知。
class FakeCoyoteSession implements CoyoteSession {
  FakeCoyoteSession({required this.deviceId, this.writeDelay = Duration.zero});

  @override
  final String deviceId;

  final Duration writeDelay;

  /// 全部写入的帧（按顺序）。
  final List<Uint8List> writtenFrames = <Uint8List>[];

  /// 写入失败注入点：设为非 null 后，后续写入全部失败。
  AppFailure? writeFailure;

  final _notificationController = StreamController<Uint8List>.broadcast();
  final _batteryController = StreamController<int>.broadcast();
  final _connectionController = StreamController<bool>.broadcast();

  bool disposed = false;

  @override
  Stream<Uint8List> get notifications => _notificationController.stream;

  @override
  Stream<int> get battery => _batteryController.stream;

  @override
  Stream<bool> get connectionState => _connectionController.stream;

  @override
  Future<Result<void>> write(Uint8List frame) async {
    if (disposed) {
      return const Result.err(BleFailure('会话已释放', kind: BleFailureKind.disconnected));
    }
    final failure = writeFailure;
    if (failure != null) {
      return Result.err(failure);
    }
    if (writeDelay > Duration.zero) {
      await Future<void>.delayed(writeDelay);
    }
    writtenFrames.add(Uint8List.fromList(frame));
    return const Result.ok(null);
  }

  /// 模拟设备上报 B1（例如强度被修改，或用户拨动了滚轮）。
  void emitNotification(Uint8List data) {
    if (!_notificationController.isClosed) {
      _notificationController.add(data);
    }
  }

  /// 模拟设备上报 B1（便捷重载，接受 HEX 字符串）。
  void emitNotificationHex(String hex) => emitNotification(HexUtil.fromHex(hex));

  void emitBattery(int level) {
    if (!_batteryController.isClosed) {
      _batteryController.add(level);
    }
  }

  /// 模拟断线。
  void emitDisconnected() {
    if (!_connectionController.isClosed) {
      _connectionController.add(false);
    }
  }

  /// 清空已记录的帧，便于分段断言。
  void clearWrittenFrames() => writtenFrames.clear();

  @override
  Future<void> dispose() async {
    disposed = true;
    await _notificationController.close();
    await _batteryController.close();
    await _connectionController.close();
  }
}
