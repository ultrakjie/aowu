import 'package:shared_preferences/shared_preferences.dart';

import '../../../core/error/app_failure.dart';
import '../../../core/error/result.dart';
import '../../../core/protocol/coyote_frame_codec.dart';
import '../../../core/utils/json_coerce.dart';

/// 上次连接过的设备。
class LastDevice {
  const LastDevice({required this.id, required this.name});

  final String id;
  final String name;

  @override
  bool operator ==(Object other) => other is LastDevice && other.id == id && other.name == name;

  @override
  int get hashCode => Object.hash(id, name);

  @override
  String toString() => 'LastDevice($name / $id)';
}

/// 设备相关的本地持久化。
///
/// 存三样东西：上次连接的设备、用户配置的 BF（软上限 + 平衡参数）、自动重连开关。
/// 都属于「换一台手机就该重配」的设备侧配置，因此放在设备 feature 的 data 层，
/// 而不是 `core/storage`（那里放的是通用能力，P4 落地）。
///
/// ## 为什么 BF 配置要持久化
///
/// 设备**不记忆**软上限吗？——不，恰恰相反：设备记得，但我们**读不到**。
/// 协议没有「读取当前软上限」的指令。因此 App 侧必须自己存一份，
/// 才能在每次重连时把「用户想要的那个值」重写回去（写入即生效、无返回）。
/// 存不下来的后果是：重装 App 后软上限会退回默认 50，而用户以为自己设过 100。
class DeviceRepository {
  DeviceRepository({SharedPreferences? prefs}) : _injected = prefs;

  static const String _keyLastDeviceId = 'device.last.id';
  static const String _keyLastDeviceName = 'device.last.name';
  static const String _keyBfConfig = 'device.bf';
  static const String _keyAutoReconnect = 'device.autoReconnect';

  final SharedPreferences? _injected;
  SharedPreferences? _cache;

  Future<SharedPreferences> get _prefs async => _cache ??= _injected ?? await SharedPreferences.getInstance();

  // ------------------------------------------------------------ 最近设备

  /// 读取上次连接的设备。未存过或数据损坏时返回 null（静默降级，不是错误）。
  Future<LastDevice?> lastDevice() async {
    try {
      final prefs = await _prefs;
      final id = prefs.getString(_keyLastDeviceId);
      final name = prefs.getString(_keyLastDeviceName);
      if (id == null || id.isEmpty) return null;
      return LastDevice(id: id, name: name ?? '未知设备');
    } on Object {
      return null;
    }
  }

  Future<void> saveLastDevice(LastDevice device) async {
    try {
      final prefs = await _prefs;
      await prefs.setString(_keyLastDeviceId, device.id);
      await prefs.setString(_keyLastDeviceName, device.name);
    } on Object {
      // 存不上不影响功能，只是下次启动不能自动重连 —— 不值得打断用户。
    }
  }

  Future<void> clearLastDevice() async {
    try {
      final prefs = await _prefs;
      await prefs.remove(_keyLastDeviceId);
      await prefs.remove(_keyLastDeviceName);
    } on Object {
      // 同上。
    }
  }

  // ------------------------------------------------------------ BF 配置

  /// 读取 BF 配置。任何异常/脏数据都回落到默认配置。
  Future<BFConfig> loadBfConfig() async {
    try {
      final prefs = await _prefs;
      final raw = prefs.getString(_keyBfConfig);
      if (raw == null || raw.isEmpty) return const BFConfig();
      final decoded = JsonCoerce.asMap(JsonCoerce.decode(raw)) ?? const <String, dynamic>{};
      return _bfFromJson(decoded);
    } on Object {
      return const BFConfig();
    }
  }

  Future<Result<void>> saveBfConfig(BFConfig config) async {
    try {
      final prefs = await _prefs;
      await prefs.setString(_keyBfConfig, JsonCoerce.encode(_bfToJson(config)));
      return const Result.ok(null);
    } on Object catch (error) {
      return Result.err(StorageFailure('软上限配置保存失败：$error', key: _keyBfConfig, cause: error));
    }
  }

  // ------------------------------------------------------------ 自动重连

  /// 自动重连开关。默认**开**：协议要求每次重连重写 BF，而自动重连正是
  /// 「用户不动手也能恢复安全配置」的唯一路径。
  Future<bool> autoReconnect() async {
    try {
      final prefs = await _prefs;
      return prefs.getBool(_keyAutoReconnect) ?? true;
    } on Object {
      return true;
    }
  }

  Future<void> setAutoReconnect(bool value) async {
    try {
      final prefs = await _prefs;
      await prefs.setBool(_keyAutoReconnect, value);
    } on Object {
      // 忽略：下次启动退回默认（开），方向是安全的。
    }
  }

  Map<String, dynamic> _bfToJson(BFConfig c) => <String, dynamic>{
        'softLimitA': c.softLimitA,
        'softLimitB': c.softLimitB,
        'freqBalanceA': c.freqBalanceA,
        'freqBalanceB': c.freqBalanceB,
        'strengthBalanceA': c.strengthBalanceA,
        'strengthBalanceB': c.strengthBalanceB,
      };

  BFConfig _bfFromJson(Map<String, dynamic> json) => BFConfig(
        softLimitA: JsonCoerce.asIntOr(json['softLimitA'], 50).clamp(0, 200),
        softLimitB: JsonCoerce.asIntOr(json['softLimitB'], 50).clamp(0, 200),
        freqBalanceA: JsonCoerce.asIntOr(json['freqBalanceA'], 0).clamp(0, 255),
        freqBalanceB: JsonCoerce.asIntOr(json['freqBalanceB'], 0).clamp(0, 255),
        strengthBalanceA: JsonCoerce.asIntOr(json['strengthBalanceA'], 0).clamp(0, 255),
        strengthBalanceB: JsonCoerce.asIntOr(json['strengthBalanceB'], 0).clamp(0, 255),
      );
}
