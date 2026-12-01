import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dglab/core/ble/ble_constants.dart';
import 'package:dglab/core/ble/ble_transport.dart';
import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/strength_parse_mode.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/core/utils/hex.dart';
import 'package:dglab/features/device/data/device_repository.dart';
import 'package:dglab/features/device/providers/device_providers.dart';
import 'package:dglab/features/device/providers/manual_control_controller.dart';
import 'package:dglab/providers/app_providers.dart';

/// 用「一个 B1 帧的 HEX」模拟设备回报。
///
/// 帧布局来自协议：`B1 | seq | strengthA | strengthB`。
/// `seq = 0` 的含义是「本次变化不是 B0 引起的」——典型情况是用户拨了滚轮。
String b1Hex({required int seq, required int strengthA, required int strengthB}) =>
    HexUtil.toHex(<int>[CoyoteCommand.b1, seq, strengthA, strengthB]);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late FakeBleTransport fake;
  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    fake = FakeBleTransport();
    container = ProviderContainer.test(
      overrides: [bleTransportProvider.overrideWithValue(fake)],
    );
  });

  Future<void> connect() async {
    container.read(deviceRuntimeProvider);
    await container.read(deviceRuntimeProvider.notifier).connect(
          FakeBleTransport.defaultDevices.first.id,
          deviceName: FakeBleTransport.defaultDevices.first.name,
        );
  }

  group('扫描', () {
    test('目标设备与非目标设备分开，轮次递增', () async {
      container.read(deviceScanProvider);
      expect(container.read(deviceScanProvider).neverScanned, isTrue);

      await container.read(deviceScanProvider.notifier).start();

      final state = container.read(deviceScanProvider);
      expect(state.scanCount, 1);
      expect(state.targets.map((d) => d.name), containsAll(<String>['47L121000', '47L120100']));
      expect(state.others.single.name, 'Some Other Speaker');
      expect(state.neverScanned, isFalse);
    });

    test('再次扫描会清掉上一轮结果并递增轮次', () async {
      container.read(deviceScanProvider);
      await container.read(deviceScanProvider.notifier).start();
      await container.read(deviceScanProvider.notifier).start();

      final state = container.read(deviceScanProvider);
      expect(state.scanCount, 2);
      expect(state.devices, isNotEmpty, reason: '假传输层每次扫描都会重新推送设备');
    });

    test('扫描结束后 isScanning 回落', () async {
      container.read(deviceScanProvider);
      await container.read(deviceScanProvider.notifier).start();
      await container.read(deviceScanProvider.notifier).stop();
      await pumpEventQueue();

      expect(container.read(deviceScanProvider).isScanning, isFalse);
      expect(fake.scanCalls, containsAllInOrder(<String>['start', 'stop']));
    });
  });

  group('连接与运行态', () {
    test('连接成功后：状态、软上限、100ms 循环全部就绪', () async {
      await connect();

      final state = container.read(deviceRuntimeProvider);
      expect(state.status, ConnectionStatus.connected);
      expect(state.bfConfigured, isTrue);
      expect(state.softLimitA, ChannelStrengthRange.defaultUserCap);
      expect(state.softLimitB, ChannelStrengthRange.defaultUserCap);
      expect(state.tickLoopRunning, isTrue);
      expect(state.readyForOutput, isTrue);
    });

    test('连接后的固定动作序列：先写 BF、再发归零帧', () async {
      await connect();

      final frames = fake.lastSession.writtenFrames;
      expect(frames.length, greaterThanOrEqualTo(2));
      expect(
        HexUtil.toHex(frames[0]),
        HexUtil.toHex(CoyoteFrameCodec.encodeBF(const BFConfig())),
        reason: '第一帧必须是 BF：软上限写不进去就不该继续工作',
      );
      expect(
        HexUtil.toHex(frames[1]),
        HexUtil.toHex(CoyoteFrameCodec.encodeB0(B0Payload.zeroStrength)),
        reason: '第二帧必须是归零帧，防止设备残留上次的强度',
      );
    });

    test('连接会记住上次设备并落盘', () async {
      await connect();

      final last = container.read(lastDeviceProvider);
      expect(last, isNotNull);
      expect(last!.name, '47L121000');

      final persisted = await DeviceRepository().lastDevice();
      expect(persisted, isNotNull);
      expect(persisted!.id, last.id);
    });

    test('电量回报进入运行态', () async {
      await connect();
      fake.lastSession.emitBattery(77);
      await pumpEventQueue();

      expect(container.read(deviceRuntimeProvider).batteryLevel, 77);
    });

    test('断开后清空软上限与运行态（设备不记忆，App 也不该记）', () async {
      await connect();
      await container.read(deviceRuntimeProvider.notifier).disconnect();

      final state = container.read(deviceRuntimeProvider);
      expect(state.status, ConnectionStatus.idle);
      expect(state.bfConfigured, isFalse);
      expect(state.softLimitA, isNull);
      expect(state.tickLoopRunning, isFalse);
    });

    test('写入 BF 后配置落盘，重新读取能拿到同一个值', () async {
      await connect();

      container.read(bfConfigProvider.notifier).setSoftLimit(ChannelId.a, 120);
      container.read(bfConfigProvider.notifier).setFreqBalance(ChannelId.b, 30);
      final result = await container.read(deviceRuntimeProvider.notifier).applyBfConfig();

      expect(result.isOk, isTrue);
      expect(container.read(deviceRuntimeProvider).softLimitA, 120);

      final reloaded = await DeviceRepository().loadBfConfig();
      expect(reloaded.softLimitA, 120);
      expect(reloaded.freqBalanceB, 30);
    });

    test('自动重连开关会落盘', () async {
      container.read(deviceRuntimeProvider);
      await container.read(deviceRuntimeProvider.notifier).setAutoReconnect(false);

      expect(container.read(deviceRuntimeProvider).autoReconnect, isFalse);
      expect(await DeviceRepository().autoReconnect(), isFalse);
    });

    test('读取本地自动重连开关并应用到管理器', () async {
      SharedPreferences.setMockInitialValues(<String, Object>{'device.autoReconnect': false});
      final local = ProviderContainer.test(
        overrides: [bleTransportProvider.overrideWithValue(FakeBleTransport())],
      );
      local.read(deviceRuntimeProvider);
      await local.read(deviceRuntimeProvider.notifier).restoreAutoReconnect();

      expect(local.read(deviceRuntimeProvider).autoReconnect, isFalse);
      expect(local.read(bleConnectionManagerProvider).autoReconnectEnabled, isFalse);
    });
  });

  group('手动控制', () {
    test('未连接时上限取用户配置，且无法出力', () async {
      container.read(manualControlProvider);
      final state = container.read(manualControlProvider);

      expect(state.capA, ChannelStrengthRange.defaultUserCap);
      expect(state.softLimitKnown, isFalse);
      expect(container.read(deviceRuntimeProvider).readyForOutput, isFalse);
    });

    test('目标值被夹紧到有效上限（min(用户配置, 设备软上限)）', () async {
      await connect();
      container.read(manualControlProvider);

      expect(container.read(manualControlProvider.notifier).setTarget(ChannelId.a, 200), isTrue);
      expect(
        container.read(manualControlProvider).desiredA,
        50,
        reason: '上限 50，要求 200 应被夹到 50 而不是被拒绝',
      );
    });

    test('重复设置同一个值是幂等的', () async {
      await connect();
      container.read(manualControlProvider);

      expect(container.read(manualControlProvider.notifier).setTarget(ChannelId.b, 30), isTrue);
      expect(container.read(manualControlProvider.notifier).setTarget(ChannelId.b, 30), isFalse);
    });

    test('nudge 在目标值上叠加，且到顶后不再变化', () async {
      await connect();
      container.read(manualControlProvider);

      final notifier = container.read(manualControlProvider.notifier);
      notifier.setTarget(ChannelId.a, 20);
      expect(notifier.nudge(ChannelId.a, 5), isTrue);
      expect(container.read(manualControlProvider).desiredA, 25);

      notifier.setTarget(ChannelId.a, 48);
      expect(notifier.nudge(ChannelId.a, 10), isTrue);
      expect(container.read(manualControlProvider).desiredA, 50);

      expect(notifier.nudge(ChannelId.a, 10), isFalse, reason: '已在顶点，不应再变化');
      expect(container.read(manualControlProvider).desiredA, 50);
    });

    test('设备回报 seq=0（滚轮）时接管目标值', () async {
      await connect();
      container.read(manualControlProvider);
      container.read(manualControlProvider.notifier).setTarget(ChannelId.a, 10);

      fake.lastSession.emitNotificationHex(b1Hex(seq: 0, strengthA: 33, strengthB: 7));
      await pumpEventQueue();

      final state = container.read(manualControlProvider);
      expect(state.actualA, 33);
      expect(state.desiredA, 33, reason: '手的操作比 App 存的意图更权威，目标应跟随滚轮');
      expect(state.desiredB, 7);
    });

    test('设备回报 seq≠0 时只更新实际值，不改目标', () async {
      await connect();
      container.read(manualControlProvider);
      container.read(manualControlProvider.notifier).setTarget(ChannelId.a, 40);

      fake.lastSession.emitNotificationHex(b1Hex(seq: 3, strengthA: 40, strengthB: 0));
      await pumpEventQueue();

      final state = container.read(manualControlProvider);
      expect(state.actualA, 40);
      expect(state.desiredA, 40);
    });

    test('急停：置位、清空目标、立即下发归零帧', () async {
      await connect();
      container.read(manualControlProvider);
      container.read(manualControlProvider.notifier).setTarget(ChannelId.a, 40);
      final framesBefore = fake.lastSession.writtenFrames.length;

      await container.read(manualControlProvider.notifier).emergencyStop();

      final state = container.read(manualControlProvider);
      expect(state.isEmergencyStopped, isTrue);
      expect(state.desiredA, 0);
      expect(state.desiredB, 0);

      final frames = fake.lastSession.writtenFrames;
      expect(frames.length, greaterThan(framesBefore), reason: '急停必须立即写一帧，而不是等下一个 tick');
      final last = frames.last;
      expect(last[0], CoyoteCommand.b0);
      expect(
        last[1] & 0x0F,
        StrengthParseMode.pack(StrengthParseMode.absolute, StrengthParseMode.absolute),
        reason: '急停帧用 mode=0b1111（两通道绝对归零）',
      );
      expect(last[2], 0);
      expect(last[3], 0);
    });

    test('解除急停：从 0 重新开始，不恢复急停前的强度', () async {
      await connect();
      container.read(manualControlProvider);
      final notifier = container.read(manualControlProvider.notifier);
      notifier.setTarget(ChannelId.a, 40);

      await notifier.emergencyStop();
      await notifier.resumeFromEmergencyStop();

      final state = container.read(manualControlProvider);
      expect(state.isEmergencyStopped, isFalse);
      expect(state.desiredA, 0, reason: '按停的心智是「停下来」，重新开始应从 0 爬升');
    });

    test('解除急停后安全层重新允许出力，且能再次设目标', () async {
      await connect();
      final notifier = container.read(manualControlProvider.notifier);

      await notifier.emergencyStop();
      expect(container.read(bleConnectionManagerProvider).safety.allowsOutput, isFalse);

      await notifier.resumeFromEmergencyStop();
      expect(container.read(bleConnectionManagerProvider).safety.allowsOutput, isTrue,
          reason: '解除后必须重新允许出力，否则只是「按钮变了个样子」');

      expect(notifier.setTarget(ChannelId.a, 25), isTrue);
      expect(container.read(manualControlProvider).desiredA, 25, reason: '解除后可以重新开始');
    });

    test('安全上限调低后，有效上限随之更新', () async {
      await connect();
      container.read(manualControlProvider);
      expect(container.read(manualControlProvider).capA, 50);

      container.read(safetyConfigProvider.notifier).setMaxFor(ChannelId.a, 30);
      await pumpEventQueue();

      expect(container.read(manualControlProvider).capA, 30);
      expect(
        container.read(bleConnectionManagerProvider).safety.effectiveCap(ChannelId.a),
        30,
        reason: '安全层与 UI 必须看到同一个上限',
      );
    });
  });
}
