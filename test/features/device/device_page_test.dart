import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dglab/core/ble/ble_constants.dart';
import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/protocol/coyote_frame_codec.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/features/device/presentation/device_log_page.dart';
import 'package:dglab/features/device/presentation/device_page.dart';
import 'package:dglab/features/device/providers/device_providers.dart';
import 'package:dglab/features/device/providers/manual_control_controller.dart';
import 'package:dglab/providers/app_providers.dart';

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

  /// 把设备页挂进测试树。
  ///
  /// 用 `UncontrolledProviderScope` 而不是 `ProviderScope`：测试需要拿到同一个
  /// container 来验证「页面销毁后 provider 是否还活着」——这是 P2 的高危点之一。
  ///
  /// ## 为什么要把视口拉高
  ///
  /// 设备页是一个很长的 `ListView`，而 `ListView` 的子项是**懒构建**的：
  /// 默认 800×600 的视口下，第 4 张卡片往后的内容压根不会被创建，
  /// `find.text('手动强度')` 之类断言会以「找不到」告终 —— 但这不是功能坏了，
  /// 是测试压根没把那一屏画出来。拉高视口让整页一次构建完，
  /// 「渲染出全部功能区」才是真的在验证功能。
  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    await tester.binding.setSurfaceSize(const Size(800, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: page),
      ),
    );
  }

  /// 先卸载组件树再释放容器。
  ///
  /// 顺序不能反：容器释放后再让组件树卸载，会有一批正在监听的 `ConsumerWidget`
  /// 去读已释放的 provider。同时它也让「pending timer」检查在测试结束前通过 ——
  /// 容器释放会停掉 100ms 帧循环。
  Future<void> teardown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  }

  Future<void> connect() async {
    container.read(deviceRuntimeProvider);
    await container
        .read(deviceRuntimeProvider.notifier)
        .connect('AA:BB:CC:DD:EE:01', deviceName: '47L121000');
  }

  group('DevicePage', () {
    testWidgets('未连接时渲染出全部功能区，并给出未连接提示', (tester) async {
      await pumpPage(tester, const DevicePage());

      expect(find.text('设备'), findsWidgets);
      expect(find.text('连接'), findsOneWidget);
      expect(find.text('紧急停止'), findsOneWidget);
      expect(find.text('一键急停'), findsOneWidget);
      expect(find.text('连接状态'), findsOneWidget);
      expect(find.text('手动强度'), findsOneWidget);
      expect(find.text('设备软上限（BF 帧）'), findsOneWidget);
      expect(find.text('BLE 日志'), findsOneWidget);
      expect(find.text('未连接设备，强度控制不可用。'), findsOneWidget);

      await teardown(tester);
    });

    testWidgets('连接后滑条上限等于有效上限，且可以按档调节强度', (tester) async {
      await connect();
      await pumpPage(tester, const DevicePage());

      // 默认上限 50，且软上限已写入设备 → 有效上限 50。
      expect(find.text('0 / 50'), findsWidgets);
      expect(find.text('未连接设备，强度控制不可用。'), findsNothing);

      await tester.tap(find.text('+10').first);
      await tester.pump();
      expect(container.read(manualControlProvider).desiredA, 10);

      await teardown(tester);
    });

    testWidgets('点一键急停会立即向设备写入归零帧', (tester) async {
      await connect();
      container.read(manualControlProvider.notifier).setTarget(ChannelId.a, 30);
      await pumpPage(tester, const DevicePage());

      final before = fake.lastSession.writtenFrames.length;
      await tester.tap(find.text('一键急停'));
      await tester.pump();

      expect(container.read(manualControlProvider).isEmergencyStopped, isTrue);
      expect(fake.lastSession.writtenFrames.length, greaterThan(before));
      expect(find.text('解除急停'), findsOneWidget);

      await teardown(tester);
    });

    testWidgets('点解除急停后按钮与状态立即恢复（不能一直停在「已急停」）', (tester) async {
      await connect();
      container.read(manualControlProvider.notifier).setTarget(ChannelId.a, 30);
      await pumpPage(tester, const DevicePage());

      await tester.tap(find.text('一键急停'));
      await tester.pumpAndSettle();
      expect(find.text('解除急停'), findsOneWidget);

      // 回归点：安全层的「解除」早先不发通知，deviceRuntimeProvider 不刷新，
      // 于是用户点了按钮、界面纹丝不动 —— 看起来就是按钮失效。
      await tester.tap(find.text('解除急停'));
      await tester.pumpAndSettle();

      expect(container.read(manualControlProvider).isEmergencyStopped, isFalse);
      expect(container.read(deviceRuntimeProvider).isEmergencyStopped, isFalse);
      expect(find.text('一键急停'), findsOneWidget);
      expect(find.text('已急停'), findsNothing);
      expect(container.read(manualControlProvider).desiredA, 0, reason: '解除后从 0 重新开始');

      await teardown(tester);
    });

    testWidgets('急停期间滑条被禁用并给出原因', (tester) async {
      await connect();
      await container.read(manualControlProvider.notifier).emergencyStop();
      await pumpPage(tester, const DevicePage());

      final sliders = tester.widgetList<Slider>(find.byType(Slider)).toList();
      expect(sliders, isNotEmpty);
      expect(sliders.every((s) => s.onChanged == null), isTrue);
      expect(find.textContaining('急停中'), findsWidgets);

      await teardown(tester);
    });

    testWidgets('软上限输入框只改预览，不点写入就不碰设备', (tester) async {
      await connect();
      await pumpPage(tester, const DevicePage());

      // ⚠️ 断言必须**只统计 BF 帧**，不能统计 `writtenFrames.length`。
      // 连接成功后 100ms 帧循环就在跑，它每 tick 都会写一条 B0 保活帧
      // （这是协议要求：设备靠持续的 B0 维持输出）。下面 `pump(400ms)`
      // 会推进 4 个 tick，总帧数必然 +4 —— 那 4 条与本次输入毫无关系。
      // 只有 BF 帧的增减才代表「软上限被写给了设备」。
      int bfFrames() => fake.lastSession.writtenFrames
          .where((frame) => frame.isNotEmpty && frame.first == CoyoteCommand.bf)
          .length;

      final bfBefore = bfFrames();

      // 输入「120」的过程中会经过 1 和 12。BF 无返回值，写错要重连才能确认，
      // 因此这一步必须一个 BF 帧都不发。
      await tester.enterText(find.byType(TextField).first, '120');
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));

      expect(
        bfFrames(),
        bfBefore,
        reason: '输入过程中不得向设备写 BF 帧（输入框只是预览，写入要靠「写入设备」按钮）',
      );

      await teardown(tester);
    });

    testWidgets('页面销毁后连接管理器与 100ms 循环仍然存活（P2 高危点 2）', (tester) async {
      await connect();
      await pumpPage(tester, const DevicePage());

      final managerBefore = container.read(bleConnectionManagerProvider);
      expect(managerBefore.isTickLoopRunning, isTrue);

      // 用一个空组件替换整棵树 —— 等价于用户切走设备页。
      await tester.pumpWidget(const SizedBox());
      await tester.pump();

      final managerAfter = container.read(bleConnectionManagerProvider);
      expect(
        identical(managerBefore, managerAfter),
        isTrue,
        reason: 'BleConnectionManager 必须由 app 级 keepAlive provider 持有，不能被页面带走',
      );
      expect(
        managerAfter.isTickLoopRunning,
        isTrue,
        reason: '切走页面后 100ms 帧循环必须继续，否则设备会停在最后一个强度上',
      );

      container.dispose();
    });

    testWidgets('连接徽标显示状态与电量', (tester) async {
      await connect();
      fake.lastSession.emitBattery(64);
      await pumpPage(tester, const DevicePage());
      await tester.pump();

      expect(find.text('已连接'), findsWidgets);
      // '64%' 会出现在两处：AppBar 的连接徽标、状态卡的电量行。
      // 这里分别锁定，避免「徽标没显示电量」被状态卡那一处掩盖过去。
      expect(
        find.descendant(of: find.byType(AppBar), matching: find.text('64%')),
        findsOneWidget,
        reason: 'AppBar 徽标要显示电量',
      );
      expect(find.text('64%'), findsNWidgets(2), reason: 'AppBar 徽标 + 状态卡电量行');

      await teardown(tester);
    });
  });

  group('DeviceLogPage', () {
    testWidgets('展示日志缓冲内容，并可清空', (tester) async {
      final logger = container.read(appLoggerProvider);
      logger.info('BLE', '已连接 AA:BB:CC:DD:EE:01');
      logger.error('SAFETY', '急停归零帧已立即下发');

      await pumpPage(tester, const DeviceLogPage());

      expect(find.textContaining('已连接 AA:BB:CC:DD:EE:01'), findsOneWidget);
      expect(find.textContaining('急停归零帧已立即下发'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.delete_outline));
      await tester.pump();

      expect(find.textContaining('已连接 AA:BB:CC:DD:EE:01'), findsNothing);

      await teardown(tester);
    });

    testWidgets('按标签筛选只保留该标签的日志', (tester) async {
      final logger = container.read(appLoggerProvider);
      logger.info('BLE', '扫描开始');
      logger.error('SAFETY', '软上限写入失败');

      await pumpPage(tester, const DeviceLogPage());
      expect(find.textContaining('扫描开始'), findsOneWidget);

      await tester.tap(find.text('SAFETY'));
      await tester.pump();

      expect(find.textContaining('扫描开始'), findsNothing);
      expect(find.textContaining('软上限写入失败'), findsOneWidget);

      await teardown(tester);
    });
  });

  group('接线一致性', () {
    test('默认 BF 软上限与用户安全上限同源', () {
      // 这不是巧合而是设计：软上限默认值取 `ChannelStrengthRange.defaultUserCap`，
      // 与 `SafetyConfig` 的默认上限一致。两者不同源时，用户会看到
      // 「滑条能拖到 50，但设备只到 30」这类难以自查的现象。
      const bf = BFConfig();
      expect(bf.softLimitA, ChannelStrengthRange.defaultUserCap);
      expect(bf.softLimitB, ChannelStrengthRange.defaultUserCap);

      container.dispose();
    });
  });
}
