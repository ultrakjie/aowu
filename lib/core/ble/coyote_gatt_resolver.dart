import 'package:meta/meta.dart';

import 'ble_constants.dart';

/// GATT 表定位：从已发现的服务/特征里找出脉冲主机的读写端口。
///
/// ## 为什么单独抽一个纯模块
///
/// 这段逻辑是**真机上才会出错、且真机上最难排查**的一类：扫码连上之后
/// 「找不到服务/特征」只会给用户一句失败提示，没有上下文。把它从
/// `fbp_ble_transport.dart` 里拆出来（那是我方唯一 import 插件的文件），
/// 就能用普通单元测试把「各种 GATT 表形态」全部覆盖一遍。
///
/// ## 为什么以**特征**为锚点，而不是写死的服务 UUID
///
/// 真机实测出现过「设备就在眼前、协议也对，但服务 UUID 对不上」：
///
/// 1. **UUID 呈现形态不同**。iOS 的 CoreBluetooth 对 16 位标准 UUID 返回短形态
///    `180C`，部分 Android ROM 同样如此；而常量里存的是 128 位全形态
///    `0000180c-0000-1000-8000-00805f9b34fb`。用字符串直接相等比较必然失败
///    —— 症状就是连上了却报「未找到脉冲主机服务」。
/// 2. **特征不一定挂在标准服务下**。固件把 `0x150A` / `0x150B` 放进自定义服务
///    （如 `0000ffe0-...`）是合法且常见的做法。
///
/// 而协议真正依赖的东西只有两件：**帧从哪个特征写出去、B1 从哪个特征上来**。
/// 以特征为锚点反查服务，恰好对这两件事的表述最直接，也不受服务 UUID 形态影响。
///
/// ## 不做的事
///
/// **没有匹配到 `0x150A` / `0x150B` 时，绝不退而求其次地「随便找个可写特征」**。
/// 往一个未知特征写 20 字节的 B0 帧，后果完全不可预知（那是安全红线 4 的边界）。
/// 这种情况下宁可失败，并把看到的 GATT 表原文回传给用户。
abstract final class CoyoteGattResolver {
  /// 标准 SIG 16 位 UUID 展开成 128 位后的固定尾部
  /// （`0000xxxx` + 本串 = 完整 128 位，共 32 个十六进制字符）。
  static const String _sigTail = '00001000800000805f9b34fb';

  /// 把任意形态的 UUID 归一成「无连字符、无 0x 前缀、全小写」的十六进制串。
  static String normalize(String uuid) {
    var text = uuid.trim().toLowerCase();
    if (text.startsWith('0x')) text = text.substring(2);
    return text.replaceAll('-', '');
  }

  /// 两个 UUID 是否指同一个东西，容忍 16 位短形态与 128 位全形态混用。
  ///
  /// 非标准（非 SIG）的 128 位 UUID 只做原样比较 —— 它们没有短形态。
  static bool sameUuid(String a, String b) {
    final na = normalize(a);
    final nb = normalize(b);
    if (na == nb) return true;
    final sa = _shortFormOf(na);
    final sb = _shortFormOf(nb);
    return sa != null && sb != null && sa == sb;
  }

  /// 归一成 8 位十六进制短形态；非标准 UUID 返回 null。
  static String? _shortFormOf(String normalized) {
    // iOS 的 CBUUID.description 对 16 位 UUID 直接给 '180C'（4 个字符）。
    if (normalized.length == 4) return '0000$normalized';
    if (normalized.length == 8) return normalized;
    if (normalized.length == 32 && normalized.endsWith(_sigTail)) {
      return normalized.substring(0, 8);
    }
    return null;
  }

  /// 适合塞进日志与提示的紧凑写法：标准 UUID 显示为 `180c`，其余截断显示。
  static String abbreviate(String uuid) {
    final short = _shortFormOf(normalize(uuid));
    if (short != null) {
      // `0000180c` → `180c`；非 0x0000 段的 32 位短形态保持 8 位。
      return short.startsWith('0000') ? short.substring(4) : short;
    }
    final normalized = normalize(uuid);
    if (normalized.length <= 12) return normalized;
    return '${normalized.substring(0, 8)}…';
  }

  /// 在一个服务表里定位脉冲主机的写/通知特征。
  ///
  /// 匹配优先级：
  /// 1. 标准服务 [CoyoteUuids.service] 内同时含写与通知特征 —— 最明确，直接采纳；
  /// 2. 任意服务内同时含写与通知特征 —— 按 GATT 表顺序取第一个；
  /// 3. 写与通知分散在两个不同服务内 —— 罕见（BLE 允许），作最后兜底。
  ///
  /// 都没命中返回 `null`，由调用方给出带 GATT 表原文的失败提示。
  static CoyoteGattPort? resolve(List<GattServiceView> services) {
    final standardIndex = _indexOfService(services, CoyoteUuids.service);
    if (standardIndex >= 0) {
      final service = services[standardIndex];
      final write = _indexOfCharacteristic(service, CoyoteUuids.charWrite);
      final notify = _indexOfCharacteristic(service, CoyoteUuids.charNotify);
      if (write >= 0 && notify >= 0) {
        return CoyoteGattPort(
          write: GattAttributeLocation(standardIndex, write),
          notify: GattAttributeLocation(standardIndex, notify),
          onStandardService: true,
        );
      }
    }

    GattAttributeLocation? looseWrite;
    GattAttributeLocation? looseNotify;

    for (var i = 0; i < services.length; i++) {
      final service = services[i];
      final write = _indexOfCharacteristic(service, CoyoteUuids.charWrite);
      final notify = _indexOfCharacteristic(service, CoyoteUuids.charNotify);

      // 同一服务内齐全：优先于「分散在两处」。
      if (write >= 0 && notify >= 0) {
        return CoyoteGattPort(
          write: GattAttributeLocation(i, write),
          notify: GattAttributeLocation(i, notify),
          onStandardService: false,
        );
      }

      if (write >= 0) looseWrite ??= GattAttributeLocation(i, write);
      if (notify >= 0) looseNotify ??= GattAttributeLocation(i, notify);
    }

    if (looseWrite != null && looseNotify != null) {
      return CoyoteGattPort(
        write: looseWrite,
        notify: looseNotify,
        onStandardService: false,
      );
    }
    return null;
  }

  /// 电量特征（`0x1500`）。它只是展示信息，不参与连接成败，因此独立解析、
  /// 找不到就返回 `null`。与写/通知特征不同，它对所在服务没有要求。
  static GattAttributeLocation? resolveBattery(List<GattServiceView> services) {
    for (var i = 0; i < services.length; i++) {
      final index = _indexOfCharacteristic(services[i], CoyoteUuids.charBattery);
      if (index >= 0) return GattAttributeLocation(i, index);
    }
    return null;
  }

  /// 把 GATT 表压成**单行**摘要，用于失败提示与日志。
  ///
  /// 单行是刻意的：这条信息最终要经过 `SnackBar` / 日志面板展示，
  /// 换行只会让它更难读。因此对服务数与每服务的特征数都做了截断。
  static String describe(
    List<GattServiceView> services, {
    int maxServices = 4,
    int maxCharsPerService = 6,
  }) {
    if (services.isEmpty) return '（设备未返回任何服务）';

    final parts = <String>[];
    for (final service in services.take(maxServices)) {
      final chars = service.characteristics
          .take(maxCharsPerService)
          .map((c) => '${abbreviate(c.uuid)}:${c.propertyFlags}')
          .join('|');
      parts.add('${abbreviate(service.uuid)}[$chars]');
    }
    if (services.length > maxServices) {
      parts.add('…共 ${services.length} 个服务');
    }
    return parts.join(' ');
  }

  static int _indexOfService(List<GattServiceView> services, String uuid) {
    for (var i = 0; i < services.length; i++) {
      if (sameUuid(services[i].uuid, uuid)) return i;
    }
    return -1;
  }

  static int _indexOfCharacteristic(GattServiceView service, String uuid) {
    for (var i = 0; i < service.characteristics.length; i++) {
      if (sameUuid(service.characteristics[i].uuid, uuid)) return i;
    }
    return -1;
  }
}

/// 一个已发现特征的纯数据视图 —— 只保留定位所需的字段，
/// 从而让 [CoyoteGattResolver] 完全不认识 `flutter_blue_plus` 的类型。
@immutable
class GattCharacteristicView {
  const GattCharacteristicView({
    required this.uuid,
    this.canRead = false,
    this.canWrite = false,
    this.canWriteWithoutResponse = false,
    this.canNotify = false,
  });

  final String uuid;
  final bool canRead;
  final bool canWrite;
  final bool canWriteWithoutResponse;
  final bool canNotify;

  bool get isWritable => canWrite || canWriteWithoutResponse;

  /// 紧凑属性标记，仅用于诊断输出：`r` / `w` / `n`，都没有时为 `-`。
  String get propertyFlags {
    final flags = StringBuffer();
    if (canRead) flags.write('r');
    if (isWritable) flags.write('w');
    if (canNotify) flags.write('n');
    return flags.isEmpty ? '-' : flags.toString();
  }

  @override
  String toString() => 'GattCharacteristicView(${CoyoteGattResolver.abbreviate(uuid)}:$propertyFlags)';
}

/// 一个已发现服务的纯数据视图。
@immutable
class GattServiceView {
  const GattServiceView({required this.uuid, required this.characteristics});

  final String uuid;
  final List<GattCharacteristicView> characteristics;

  @override
  String toString() => 'GattServiceView(${CoyoteGattResolver.abbreviate(uuid)}, '
      '${characteristics.length} chars)';
}

/// 「服务下标 + 该服务内特征下标」。用下标而不是对象引用，
/// 是为了让调用方拿回真实插件对象时不需要任何反查或类型转换。
@immutable
class GattAttributeLocation {
  const GattAttributeLocation(this.serviceIndex, this.characteristicIndex);

  final int serviceIndex;
  final int characteristicIndex;

  @override
  bool operator ==(Object other) =>
      other is GattAttributeLocation &&
      other.serviceIndex == serviceIndex &&
      other.characteristicIndex == characteristicIndex;

  @override
  int get hashCode => Object.hash(serviceIndex, characteristicIndex);

  @override
  String toString() => '($serviceIndex, $characteristicIndex)';
}

/// 定位到的脉冲主机端口。
@immutable
class CoyoteGattPort {
  const CoyoteGattPort({
    required this.write,
    required this.notify,
    required this.onStandardService,
  });

  /// `0x150A` 写特征所在位置。
  final GattAttributeLocation write;

  /// `0x150B` 通知特征所在位置。
  final GattAttributeLocation notify;

  /// 是否命中标准服务 `0x180C`。为 `false` 说明是按特征反查出来的 ——
  /// 这属于「能用但不标准」的情况，值得在日志里留一条，便于日后与固件版本对照。
  final bool onStandardService;

  bool get sameService => write.serviceIndex == notify.serviceIndex;

  @override
  bool operator ==(Object other) =>
      other is CoyoteGattPort &&
      other.write == write &&
      other.notify == notify &&
      other.onStandardService == onStandardService;

  @override
  int get hashCode => Object.hash(write, notify, onStandardService);

  @override
  String toString() => 'CoyoteGattPort(write: $write, notify: $notify, '
      'standard: $onStandardService)';
}
