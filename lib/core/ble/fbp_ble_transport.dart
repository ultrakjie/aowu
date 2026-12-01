import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_blue_plus/flutter_blue_plus.dart';

import '../error/app_failure.dart';
import '../error/result.dart';
import '../logging/app_logger.dart';
import '../logging/log_entry.dart';
import 'ble_constants.dart';
import 'ble_transport.dart';
import 'coyote_gatt_resolver.dart';

/// `flutter_blue_plus` 实现的真机传输层。
///
/// 这一层是**唯一**允许 import `flutter_blue_plus` 的地方（架构红线 2）。
/// 它只做平台适配：服务/特征定位、订阅、读写、异常归一化；
/// 所有协议语义（帧长、取值域、序列号握手）都在 `core/protocol` 与调用方完成。
/// 定位规则本身在 [CoyoteGattResolver]（纯逻辑、有测试），这里只负责把插件的
/// 服务表映射成视图、再把命中的下标换回真实特征对象。
///
/// ## 三个刻意的取舍
///
/// **1. 扫描不用服务 UUID 过滤。**
/// 服务过滤要求设备在广播包里声明 0x180C，而脉冲主机的广播内容里未必包含它
/// （很多此类设备只在连接后的 GATT 表里暴露服务）。用过滤器的典型症状是
/// 「扫描三秒什么都没有」，很难排查。因此这里扫全量、在 Dart 侧按名称筛。
///
/// **2. 连接后按「特征」而不是「写死的服务 UUID」定位端口。**
/// 真机实测出现过「设备就在眼前、协议也对，但服务 UUID 对不上」：iOS 的
/// CoreBluetooth 对 16 位 UUID 返回短形态 `180C`，部分 Android ROM 亦然，
/// 与常量里的 128 位全形态做字符串相等必然失败；固件把 `0x150A`/`0x150B`
/// 放进自定义服务也完全合法。因此改由 [CoyoteGattResolver] 以特征为锚点反查，
/// 并对 UUID 形态差异做归一。
///
/// **3. 不协商 MTU。**
/// B0 恰好 20 字节，正好等于 BLE 默认 ATT 载荷（MTU 23 − 3 字节头）。
/// 而 `requestMtu` 在部分 Android 蓝牙栈上会引起连接参数抖动甚至掉线，
/// 收益为零、风险非零 —— 所以不做。将来若需要发送更长载荷（如固件升级）
/// 再单独协商。
class FbpBleTransport implements BleTransport {
  FbpBleTransport({
    this.license = BleLicenseMode.nonprofit,
    this.logger,
    this.connectTimeout = const Duration(seconds: 15),
    this.writeTimeout = const Duration(seconds: 5),
    this.adapterProbeTimeout = const Duration(seconds: 2),
    this.gattDiscoveryRetryDelay = const Duration(milliseconds: 300),
  });

  /// 插件许可档位。默认非营利；**商业分发前必须改为 [BleLicenseMode.commercial]**
  /// 并购买授权，否则违反 `flutter_blue_plus` 的许可条款。
  final BleLicenseMode license;

  /// 可选日志。只用于**定位类**信息（实际命中的服务/特征、失败时的 GATT 表原文）——
  /// 这类信息在真机上出问题时是唯一的排查依据，而连接失败本身只会给用户一句提示。
  final AppLogger? logger;

  final Duration connectTimeout;
  final Duration writeTimeout;

  /// 读取蓝牙适配器状态的等待上限。超时后仍继续尝试扫描 ——
  /// 宁可让 `startScan` 自己去报错，也不要在这里挂死。
  final Duration adapterProbeTimeout;

  /// 首次 `discoverServices()` 返回空表时的重试间隔（只重试一次）。
  final Duration gattDiscoveryRetryDelay;

  /// 映射到插件自己的许可枚举。这是本文件里唯一需要知道插件枚举形态的地方。
  License get _pluginLicense =>
      license == BleLicenseMode.commercial ? License.commercial : License.nonprofit;

  final StreamController<List<BleDeviceInfo>> _scanResults = StreamController<List<BleDeviceInfo>>.broadcast();
  StreamSubscription<List<ScanResult>>? _scanSub;

  @override
  Stream<List<BleDeviceInfo>> get scanResults => _scanResults.stream;

  @override
  Future<Result<void>> startScan({Duration timeout = const Duration(seconds: 15)}) async {
    try {
      final adapterState = await FlutterBluePlus.adapterState
          .first
          .timeout(adapterProbeTimeout, onTimeout: () => BluetoothAdapterState.unknown);

      if (adapterState == BluetoothAdapterState.off) {
        return const Result.err(BleFailure('蓝牙未开启，请在系统设置中打开蓝牙', kind: BleFailureKind.adapterOff));
      }

      _scanSub ??= FlutterBluePlus.scanResults.listen(_onScanResults);

      // 重复 startScan 在 flutter_blue_plus 上是安全的（它会重启扫描）。
      await FlutterBluePlus.startScan(timeout: timeout);
      return const Result.ok(null);
    } catch (error) {
      return Result.err(_mapFailure(error, fallbackKind: BleFailureKind.unknown, action: '启动扫描'));
    }
  }

  @override
  Future<void> stopScan() async {
    try {
      await FlutterBluePlus.stopScan();
    } catch (_) {
      // 停止失败无需上抛：扫描超时后平台大多已自行停止。
    }
    await _scanSub?.cancel();
    _scanSub = null;
  }

  @override
  Future<Result<CoyoteSession>> connect(String deviceId) async {
    try {
      final device = BluetoothDevice.fromId(deviceId);

      // `mtu` 必须显式传 null：flutter_blue_plus 2.x 的 connect() 默认会请求 MTU 512，
      // 而 B0 恰好 20 字节 —— 正好等于 BLE 默认 ATT 载荷上限（MTU 23 − 3 字节头）。
      // 协商更大 MTU 收益为零，却可能在部分 Android 蓝牙栈上引起连接参数抖动。
      // 另外插件内 `mtu` 与 `autoConnect` 互斥（有 assert），不碰它最省心。
      await device.connect(license: _pluginLicense, mtu: null, timeout: connectTimeout);

      final services = await _discoverServices(device);
      if (services.isEmpty) {
        await _safeDisconnect(device);
        logger?.error(LogTags.ble, '设备未返回任何 GATT 服务');
        return const Result.err(
          ProtocolFailure(
            '设备没有返回任何 GATT 服务（discoverServices 为空）—— '
            '请重启脉冲主机后重试，并确认它没有被官方 App 占用',
          ),
        );
      }

      final views = services.map(_toView).toList(growable: false);
      final port = CoyoteGattResolver.resolve(views);
      if (port == null) {
        await _safeDisconnect(device);
        final dump = CoyoteGattResolver.describe(views);
        logger?.error(LogTags.ble, '未找到脉冲主机的读写特征', detail: dump);
        return Result.err(
          ProtocolFailure(
            '未找到脉冲主机的读写特征'
            '（写 0x${CoyoteGattResolver.abbreviate(CoyoteUuids.charWrite).toUpperCase()} / '
            '通知 0x${CoyoteGattResolver.abbreviate(CoyoteUuids.charNotify).toUpperCase()}）。'
            '已发现的 GATT：$dump',
          ),
        );
      }

      final writeChar = _characteristicAt(services, port.write);
      final notifyChar = _characteristicAt(services, port.notify);
      if (writeChar == null || notifyChar == null) {
        // 下标是刚刚按同一张表算出来的，理论上到不了这里；
        // 真到了说明服务表在两次读取之间被重置过，按失败处理即可。
        await _safeDisconnect(device);
        return const Result.err(ProtocolFailure('GATT 服务表在定位过程中发生变化，请重试'));
      }

      logger?.info(
        LogTags.ble,
        '脉冲主机端口：写 ${CoyoteGattResolver.abbreviate(writeChar.uuid.str)}'
        ' @ 服务 ${_serviceLabelOf(views, port.write)}，'
        '通知 ${CoyoteGattResolver.abbreviate(notifyChar.uuid.str)}'
        ' @ 服务 ${_serviceLabelOf(views, port.notify)}'
        '${port.onStandardService ? '' : '（非标准服务，按特征反查命中）'}',
        detail: port.sameService ? null : CoyoteGattResolver.describe(views),
      );

      // 通知订阅**必须**成功：收不到 B1 就无法完成强度握手，
      // 整个强度链路会退化成「发出去了但不知道有没有生效」。
      await notifyChar.setNotifyValue(true);

      final batteryLocation = CoyoteGattResolver.resolveBattery(views);
      final batteryChar =
          batteryLocation == null ? null : _characteristicAt(services, batteryLocation);
      if (batteryChar != null) {
        await batteryChar.setNotifyValue(true);
      }

      return Result.ok(
        FbpCoyoteSession(
          device: device,
          write: writeChar,
          notify: notifyChar,
          battery: batteryChar,
          writeTimeout: writeTimeout,
        ),
      );
    } catch (error) {
      return Result.err(_mapFailure(error, fallbackKind: BleFailureKind.connectFailed, action: '连接设备'));
    }
  }

  void _onScanResults(List<ScanResult> results) {
    if (_scanResults.isClosed) return;

    final mapped = <BleDeviceInfo>[];
    for (final result in results) {
      final name = _advertisedNameOf(result);
      // 无名设备在列表里只会是噪音，用户也无法据此判断选哪个。
      if (name.isEmpty) continue;
      mapped.add(
        BleDeviceInfo(
          id: result.device.remoteId.str,
          name: name,
          rssi: result.rssi,
          serviceUuids: result.advertisementData.serviceUuids.map((guid) => guid.str).toList(),
        ),
      );
    }

    mapped.sort((a, b) {
      // 已知目标设备永远排在最前 —— 用户扫这个列表的唯一目的就是找它们。
      final aTarget = CoyoteDeviceNames.targets.contains(a.name) ? 0 : 1;
      final bTarget = CoyoteDeviceNames.targets.contains(b.name) ? 0 : 1;
      if (aTarget != bTarget) return aTarget.compareTo(bTarget);
      return (b.rssi ?? -127).compareTo(a.rssi ?? -127);
    });

    _scanResults.add(mapped);
  }

  /// 广播名。Android 上 `platformName` 通常由广播包填充；
  /// iOS 上 `platformName` 要到连接后才可见，因此必须回落到 `advName`。
  String _advertisedNameOf(ScanResult result) {
    final advName = result.advertisementData.advName;
    if (advName.isNotEmpty) return advName;
    return result.device.platformName;
  }

  /// 发现 GATT 服务表，**空表时重试一次**。
  ///
  /// 少数 Android 机型在连接刚建立时会返回空表（GATT 缓存与时序问题），
  /// 而「返回了空表」与「设备确实没有脉冲主机特征」是两件完全不同的事 ——
  /// 前者重试即可，后者才需要用户介入。用一次失败把两者混为一谈的话，
  /// 排查会从最容易的那一步就走错方向。重试成本只有一个连接间隔。
  Future<List<BluetoothService>> _discoverServices(BluetoothDevice device) async {
    var services = await device.discoverServices();
    if (services.isNotEmpty) return services;
    await Future<void>.delayed(gattDiscoveryRetryDelay);
    services = await device.discoverServices();
    return services;
  }

  /// 映射成纯数据视图交给 [CoyoteGattResolver] 匹配。
  ///
  /// **顺序与 `services` 严格一致**，因此解析结果里的下标可以直接用来取回插件对象，
  /// 不需要任何反查或类型转换。
  GattServiceView _toView(BluetoothService service) => GattServiceView(
        uuid: service.uuid.str,
        characteristics: service.characteristics
            .map(
              (c) => GattCharacteristicView(
                uuid: c.uuid.str,
                canRead: c.properties.read,
                canWrite: c.properties.write,
                canWriteWithoutResponse: c.properties.writeWithoutResponse,
                canNotify: c.properties.notify,
              ),
            )
            .toList(growable: false),
      );

  BluetoothCharacteristic? _characteristicAt(
    List<BluetoothService> services,
    GattAttributeLocation location,
  ) {
    if (location.serviceIndex < 0 || location.serviceIndex >= services.length) return null;
    final characteristics = services[location.serviceIndex].characteristics;
    if (location.characteristicIndex < 0 || location.characteristicIndex >= characteristics.length) {
      return null;
    }
    return characteristics[location.characteristicIndex];
  }

  String _serviceLabelOf(List<GattServiceView> views, GattAttributeLocation location) =>
      CoyoteGattResolver.abbreviate(views[location.serviceIndex].uuid);

  Future<void> _safeDisconnect(BluetoothDevice device) async {
    try {
      await device.disconnect();
    } catch (_) {
      // 连接已经异常时，断开失败没有进一步可做的动作。
    }
  }

  /// 把平台异常归并成 [AppFailure]。
  ///
  /// 刻意只匹配 `toString()` 而不读 `FlutterBluePlusException` 的字段：
  /// 该类的字段名在插件大版本间变动过，而这里的判断条件（权限、未开启、超时）
  /// 都足够直观，字符串匹配反而是更稳定的契约。
  AppFailure _mapFailure(Object error, {required BleFailureKind fallbackKind, required String action}) {
    if (error is TimeoutException) {
      return BleFailure('$action超时，请确认设备在范围内且已开机', kind: BleFailureKind.connectFailed, cause: error);
    }

    final text = error.toString();
    final lower = text.toLowerCase();

    if (lower.contains('permission') || lower.contains('denied')) {
      return BleFailure('缺少蓝牙权限：请在系统设置中授予「附近的设备」权限', kind: BleFailureKind.permissionDenied, cause: error);
    }
    if (lower.contains('turn on') || lower.contains('turned off') || lower.contains('adapter')) {
      return BleFailure('蓝牙未开启，请在系统设置中打开蓝牙', kind: BleFailureKind.adapterOff, cause: error);
    }
    if (lower.contains('not found') || lower.contains('no device') || lower.contains('connect failed')) {
      return BleFailure('$action失败：设备不在范围内或已被其它手机连接', kind: BleFailureKind.connectFailed, cause: error);
    }

    return BleFailure('$action失败：$text', kind: fallbackKind, cause: error);
  }

  Future<void> dispose() async {
    await stopScan();
    if (!_scanResults.isClosed) await _scanResults.close();
  }
}

/// `flutter_blue_plus` 实现的会话。
///
/// 三条流都做了「关闭后不再 add」的保护：`dispose()` 与设备侧的断开事件
/// 是两条独立的路径，谁先到都有可能，不加保护会抛 `StateError`。
class FbpCoyoteSession implements CoyoteSession {
  /// 形参声明成 `this._device`：字段保持私有，而 Dart 会把这类命名形参
  /// 暴露为**去掉下划线的公开名**（即 `device:`），因此调用方读起来是自然的，
  /// 也不需要在字段私有性和可读性之间二选一。
  FbpCoyoteSession({
    required this._device,
    required this._write,
    required this._notify,
    this._battery,
    this._writeTimeout = const Duration(seconds: 5),
  }) {
    _listen();
  }

  final BluetoothDevice _device;
  final BluetoothCharacteristic _write;
  final BluetoothCharacteristic _notify;
  final BluetoothCharacteristic? _battery;
  final Duration _writeTimeout;

  final StreamController<Uint8List> _notificationController = StreamController<Uint8List>.broadcast();
  final StreamController<int> _batteryController = StreamController<int>.broadcast();
  final StreamController<bool> _connectionController = StreamController<bool>.broadcast();

  final List<StreamSubscription<dynamic>> _subs = <StreamSubscription<dynamic>>[];

  bool _disposed = false;
  bool _everConnected = false;

  @override
  String get deviceId => _device.remoteId.str;

  @override
  Stream<Uint8List> get notifications => _notificationController.stream;

  @override
  Stream<int> get battery => _batteryController.stream;

  @override
  Stream<bool> get connectionState => _connectionController.stream;

  /// B0 是 10Hz 的高频小帧，优先走「无响应写」：
  /// 有响应写会把每个连接间隔串行化成一个来回，白白拉低吞吐。
  /// 特性不支持时才回落到有响应写。
  bool get _preferWithoutResponse => _write.properties.writeWithoutResponse;

  void _listen() {
    final notifySub = _notify.onValueReceived.listen((value) {
      if (_disposed || _notificationController.isClosed) return;
      _notificationController.add(Uint8List.fromList(value));
    });
    _device.cancelWhenDisconnected(notifySub);
    _subs.add(notifySub);

    final battery = _battery;
    if (battery != null) {
      // 先订阅再主动读一次：设备页需要**立即**看到电量，
      // 而电量特性的 notify 通常只在变化时才推送。
      final batterySub = battery.onValueReceived.listen((value) {
        if (_disposed || _batteryController.isClosed) return;
        if (value.isEmpty) return;
        _batteryController.add(value.first.clamp(0, 100));
      });
      _device.cancelWhenDisconnected(batterySub);
      _subs.add(batterySub);
      unawaited(_readBatteryOnce(battery));
    }

    final connectionSub = _device.connectionState.listen((state) {
      if (_disposed || _connectionController.isClosed) return;
      if (state == BluetoothConnectionState.connected) {
        _everConnected = true;
        _connectionController.add(true);
        return;
      }
      // 部分平台上 `connectionState` 在订阅瞬间会先推一个 disconnected，
      // 那是「还没有连接」而不是「刚刚断开」。用户切断它会让管理器立刻重连，
      // 因此只承认「连接过之后的断开」。
      if (!_everConnected) return;
      _connectionController.add(false);
    });
    _subs.add(connectionSub);

    // 服务表被重置（设备侧固件重载 GATT）后，手中的 characteristic 全部失效。
    // 最安全的处置是当作断线走完整的重连流程 —— 顺便把 BF 软上限重新写一遍，
    // 因为重置很可能也把设备配置清掉了。
    final resetSub = _device.onServicesReset.listen((_) {
      if (_disposed || _connectionController.isClosed) return;
      _connectionController.add(false);
    });
    _subs.add(resetSub);
  }

  Future<void> _readBatteryOnce(BluetoothCharacteristic battery) async {
    try {
      final value = await battery.read();
      if (_disposed || _batteryController.isClosed) return;
      if (value.isEmpty) return;
      _batteryController.add(value.first.clamp(0, 100));
    } catch (_) {
      // 电量是可选的展示信息，读不到不该影响连接的可信度。
    }
  }

  @override
  Future<Result<void>> write(Uint8List frame) async {
    if (_disposed) {
      return const Result.err(BleFailure('会话已释放', kind: BleFailureKind.disconnected));
    }
    if (frame.length > CoyoteFrameLength.maxWritePayload) {
      return Result.err(
        ProtocolFailure(
          '帧长 ${frame.length} 超过写入特性上限 ${CoyoteFrameLength.maxWritePayload}',
          expectedLength: CoyoteFrameLength.maxWritePayload,
          actualLength: frame.length,
        ),
      );
    }

    try {
      // 注意 `timeout` 是**秒数（int）**，不是 Duration —— 与 `connect()` 的签名不同，
      // 插件里这两个 API 的时间参数类型并不一致。
      await _write.write(frame, withoutResponse: _preferWithoutResponse, timeout: _writeTimeout.inSeconds);
      return const Result.ok(null);
    } catch (error) {
      final text = error.toString();
      final kind = text.toLowerCase().contains('disconnect')
          ? BleFailureKind.disconnected
          : BleFailureKind.writeFailed;
      return Result.err(BleFailure('写入失败：$text', kind: kind, cause: error));
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;

    for (final sub in _subs) {
      await sub.cancel();
    }
    _subs.clear();

    try {
      await _device.disconnect();
    } catch (_) {
      // 会话都已经要销毁了，断开失败不再上抛。
    }

    await _notificationController.close();
    await _batteryController.close();
    await _connectionController.close();
  }
}
