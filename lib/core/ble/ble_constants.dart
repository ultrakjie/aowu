/// 郊狼脉冲主机 V3 的 GATT 常量与协议数值域。
///
/// 全部数值均取自协议文档，**不要凭记忆改写**。改动前先核对文档。
abstract final class CoyoteUuids {
  /// 128 位 UUID 的公共后缀。
  static const String baseSuffix = '-0000-1000-8000-00805f9b34fb';

  /// 脉冲主机主服务 0x180C —— 所有指令的入口与出口。
  static const String service = '0000180c$baseSuffix';

  /// 写特性 0x150A，最长 20 字节，所有指令在此写入。
  static const String charWrite = '0000150a$baseSuffix';

  /// 通知特性 0x150B，最长 20 字节，所有回应在此返回。
  static const String charNotify = '0000150b$baseSuffix';

  /// 设备信息服务 0x180A。
  static const String batteryService = '0000180a$baseSuffix';

  /// 电量特性 0x1500，1 字节，READ / NOTIFY。
  static const String charBattery = '00001500$baseSuffix';
}

/// 广播名称。
abstract final class CoyoteDeviceNames {
  /// 脉冲主机 3.0
  static const String host3 = '47L121000';

  /// 无线传感器
  static const String sensor = '47L120100';

  /// 需要扫描并连接的目标设备集合。
  static const Set<String> targets = {host3, sensor};
}

/// 指令头。
abstract final class CoyoteCommand {
  /// 下发：通道强度变化 + 通道波形数据，20 字节，每 100ms 一次。
  static const int b0 = 0xB0;

  /// 回报：当前实际强度，4 字节，经 0x150B Notify 返回。
  static const int b1 = 0xB1;

  /// 下发：通道强度软上限 + 波形频率平衡参数 + 波形强度平衡参数，7 字节。
  ///
  /// ⚠️ 写入即生效且**无返回值**，因此每次重连后都必须重新写入，否则会残留旧的软上限。
  static const int bf = 0xBF;
}

/// 帧长（字节）。
abstract final class CoyoteFrameLength {
  static const int b0 = 20;
  static const int b1 = 4;
  static const int bf = 7;
  static const int battery = 1;

  /// BLE 写入特性的最大载荷长度。
  static const int maxWritePayload = 20;
}

/// 通道强度值域。设备物理可达 0–200。
abstract final class ChannelStrengthRange {
  static const int min = 0;
  static const int max = 200;

  /// 应用侧默认上限。用户在设置页可自行配置（1–200）。
  ///
  /// 该值同时用于：① SafetyGuard 夹紧；② 写入设备的 BF 软上限。
  /// 两者同源，因此拨动物理滚轮也无法突破用户设定的上限。
  static const int defaultUserCap = 50;

  /// 用户可配置的上限范围。
  static const int userCapMin = 1;
  static const int userCapMax = 200;
}

/// 波形频率值域（设备侧编码值）。
abstract final class WaveFreqRange {
  static const int min = 10;
  static const int max = 240;

  /// 程序侧可用的「人读」频率范围，编码前需经 FreqCompressor 压缩。
  static const int humanMin = 10;
  static const int humanMax = 1000;
}

/// 波形强度值域（相对值，无实际单位）。
abstract final class WaveStrengthRange {
  static const int min = 0;
  static const int max = 100;
}

/// 波形频率平衡参数 / 波形强度平衡参数的值域。
abstract final class BalanceRange {
  static const int min = 0;
  static const int max = 255;
}

/// 100ms 输出窗口内的波形段数（每段 25ms）。
abstract final class WaveSegmentsPerFrame {
  static const int count = 4;

  /// 单段时长
  static const Duration segmentDuration = Duration(milliseconds: 25);

  /// 单帧时长，也是 B0 的写入周期
  static const Duration frameDuration = Duration(milliseconds: 100);
}
