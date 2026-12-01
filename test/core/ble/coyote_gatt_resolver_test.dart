import 'package:dglab/core/ble/ble_constants.dart';
import 'package:dglab/core/ble/coyote_gatt_resolver.dart';
import 'package:flutter_test/flutter_test.dart';

/// 构造一个特征视图。默认什么都不支持，属性按需开。
GattCharacteristicView char(
  String uuid, {
  bool write = false,
  bool notify = false,
  bool read = false,
}) =>
    GattCharacteristicView(uuid: uuid, canRead: read, canWrite: write, canNotify: notify);

GattServiceView svc(String uuid, List<GattCharacteristicView> characteristics) =>
    GattServiceView(uuid: uuid, characteristics: characteristics);

/// 脉冲主机的两个关键特征，放在指定 UUID 的服务下。
GattServiceView coyoteService(String serviceUuid, {bool writeFirst = true}) => svc(
      serviceUuid,
      writeFirst
          ? [char(CoyoteUuids.charWrite, write: true), char(CoyoteUuids.charNotify, notify: true)]
          : [char(CoyoteUuids.charNotify, notify: true), char(CoyoteUuids.charWrite, write: true)],
    );

/// 一个与脉冲主机无关的普通服务（用 Nordic UART 的自定义 128 位 UUID）。
GattServiceView unrelatedService() => svc(
      '6e400001-b5a3-f393-e0a9-e50e24dcca9e',
      [char('6e400002-b5a3-f393-e0a9-e50e24dcca9e', write: true)],
    );

/// 断言定位成功并取出结果，省掉每处 `!`。
CoyoteGattPort resolved(List<GattServiceView> services) {
  final port = CoyoteGattResolver.resolve(services);
  expect(port, isNotNull, reason: '应当定位到端口，实际为 null');
  return port!;
}

void main() {
  group('UUID 归一与等价比较', () {
    test('16 位短形态与 128 位全形态视为同一个 UUID', () {
      // iOS 的 CoreBluetooth 对 16 位标准 UUID 返回的就是这种短形态。
      expect(CoyoteGattResolver.sameUuid('180C', CoyoteUuids.service), isTrue);
      expect(CoyoteGattResolver.sameUuid('0x180c', CoyoteUuids.service), isTrue);
      expect(
        CoyoteGattResolver.sameUuid('0000180C-0000-1000-8000-00805F9B34FB', CoyoteUuids.service),
        isTrue,
      );
      expect(CoyoteGattResolver.sameUuid('150a', CoyoteUuids.charWrite), isTrue);
      expect(CoyoteGattResolver.sameUuid('150B', CoyoteUuids.charNotify), isTrue);
    });

    test('不同的 UUID 不相等', () {
      expect(CoyoteGattResolver.sameUuid(CoyoteUuids.charWrite, CoyoteUuids.charNotify), isFalse);
      expect(CoyoteGattResolver.sameUuid('180c', '180a'), isFalse);
    });

    test('非标准 128 位 UUID 不会被折叠成短形态', () {
      // 折叠只对「0000xxxx-0000-1000-8000-00805f9b34fb」这一族成立。
      // 若把 Nordic UART 的 UUID 也当短形态比，就会把不相干的设备认成脉冲主机。
      const nordic = '6e400001-b5a3-f393-e0a9-e50e24dcca9e';
      expect(CoyoteGattResolver.sameUuid(nordic, '6e400001'), isFalse);
      expect(CoyoteGattResolver.sameUuid(nordic, nordic.toUpperCase()), isTrue);
    });

    test('abbreviate 产出适合放进日志的短名', () {
      expect(CoyoteGattResolver.abbreviate(CoyoteUuids.service), '180c');
      expect(CoyoteGattResolver.abbreviate('150B'), '150b');
      expect(CoyoteGattResolver.abbreviate('6e400001-b5a3-f393-e0a9-e50e24dcca9e'), '6e400001…');
    });
  });

  group('端口定位', () {
    test('标准服务内同时含写与通知特征时命中，并标记为标准服务', () {
      final port = resolved([coyoteService(CoyoteUuids.service)]);

      expect(port.write, const GattAttributeLocation(0, 0));
      expect(port.notify, const GattAttributeLocation(0, 1));
      expect(port.onStandardService, isTrue);
      expect(port.sameService, isTrue);
    });

    test('特征挂在自定义服务下也能命中（真机回归）', () {
      // 真机报「未找到脉冲主机服务」的最典型形态：0x180C 压根不存在，
      // 但特征确实在。旧实现按服务 UUID 找服务，第一段匹配就断了。
      final port = resolved([
        svc(CoyoteUuids.batteryService, [char('2a19', read: true, notify: true)]),
        coyoteService('0000ffe0-0000-1000-8000-00805f9b34fb'),
      ]);

      expect(port.write.serviceIndex, 1);
      expect(port.notify.serviceIndex, 1);
      expect(port.onStandardService, isFalse, reason: '应如实标注这不是标准服务');
    });

    test('UUID 为短形态（iOS 风格）时同样能命中', () {
      final port = resolved([
        svc('180C', [char('150A', write: true), char('150B', notify: true)]),
      ]);

      expect(port.write, const GattAttributeLocation(0, 0));
      expect(port.notify, const GattAttributeLocation(0, 1));
      expect(port.onStandardService, isTrue);
    });

    test('标准服务存在但缺通知特征时，回退到另一个齐全的服务', () {
      final port = resolved([
        svc(CoyoteUuids.service, [char(CoyoteUuids.charWrite, write: true)]),
        coyoteService('0000ffe0-0000-1000-8000-00805f9b34fb'),
      ]);

      expect(port.write.serviceIndex, 1);
      expect(port.notify.serviceIndex, 1);
      expect(port.onStandardService, isFalse);
    });

    test('标准服务与自定义服务都齐全时优先标准服务', () {
      final port = resolved([
        coyoteService('0000ffe0-0000-1000-8000-00805f9b34fb'),
        coyoteService(CoyoteUuids.service),
      ]);

      expect(port.write.serviceIndex, 1);
      expect(port.onStandardService, isTrue);
    });

    test('写与通知分散在两个服务内时兜底命中', () {
      final port = resolved([
        svc('0000ffe0-0000-1000-8000-00805f9b34fb', [char(CoyoteUuids.charWrite, write: true)]),
        svc('0000ffe1-0000-1000-8000-00805f9b34fb', [char(CoyoteUuids.charNotify, notify: true)]),
      ]);

      expect(port.write.serviceIndex, 0);
      expect(port.notify.serviceIndex, 1);
      expect(port.sameService, isFalse, reason: '跨服务端口要能表达出来，日志才有诊断价值');
    });

    test('特征顺序不固定也能按 UUID 定位到正确下标', () {
      final port = resolved([
        svc(CoyoteUuids.service, [
          char('2a00', read: true),
          char(CoyoteUuids.charNotify, notify: true),
          char('2a01', read: true),
          char(CoyoteUuids.charWrite, write: true),
        ]),
      ]);

      expect(port.write.characteristicIndex, 3);
      expect(port.notify.characteristicIndex, 1);
    });

    test('只有写特征、没有通知特征时返回 null', () {
      final port = CoyoteGattResolver.resolve([
        svc(CoyoteUuids.service, [char(CoyoteUuids.charWrite, write: true)]),
      ]);

      expect(port, isNull, reason: '收不到 B1 就无法完成强度握手，不能算定位成功');
    });

    test('绝不退让给「随便一个可写特征」', () {
      // 往未知特征写 20 字节 B0 帧的后果不可预知（安全红线 4）。
      // 因此即使服务表里有别的可写特征，也必须判定为失败。
      final port = CoyoteGattResolver.resolve([unrelatedService()]);

      expect(port, isNull);
    });

    test('空服务表返回 null', () {
      expect(CoyoteGattResolver.resolve(const []), isNull);
    });
  });

  group('电量特征', () {
    test('0x1500 挂在哪个服务下都能找到', () {
      final location = CoyoteGattResolver.resolveBattery([
        coyoteService(CoyoteUuids.service),
        svc(CoyoteUuids.batteryService, [char('2a19', read: true), char(CoyoteUuids.charBattery, read: true, notify: true)]),
      ]);

      expect(location, const GattAttributeLocation(1, 1));
    });

    test('没有电量特征时返回 null 而不是失败', () {
      expect(
        CoyoteGattResolver.resolveBattery([coyoteService(CoyoteUuids.service)]),
        isNull,
        reason: '电量只是展示信息，缺了不影响连接可信度',
      );
    });
  });

  group('GATT 表摘要', () {
    test('压成单行，含服务短名、特征短名与属性标记', () {
      final dump = CoyoteGattResolver.describe([
        svc('180A', [char('2A19', read: true, notify: true)]),
        coyoteService(CoyoteUuids.service, writeFirst: false),
      ]);

      expect(dump, contains('180a[2a19:rn]'));
      expect(dump, contains('180c[150b:n|150a:w]'));
      expect(dump.contains('\n'), isFalse, reason: '这条信息要过 SnackBar 与日志面板，必须是单行');
    });

    test('服务数超限时截断并标注总数', () {
      final services = List<GattServiceView>.generate(
        7,
        (i) => svc('0000ffe$i-0000-1000-8000-00805f9b34fb', [char('2a00', read: true)]),
      );

      final dump = CoyoteGattResolver.describe(services, maxServices: 3);

      expect(dump, contains('…共 7 个服务'));
      expect(dump, isNot(contains('ffe6')), reason: '超出部分不展开');
    });

    test('空表给出明确说明', () {
      expect(CoyoteGattResolver.describe(const []), contains('未返回任何服务'));
    });

    test('特征属性缺失时标记为「-」而不是空', () {
      expect(char('2a00').propertyFlags, '-');
      expect(char('2a00', write: true).propertyFlags, 'w');
      expect(char('2a00', read: true, write: true, notify: true).propertyFlags, 'rwn');
    });
  });
}
