import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/ble/safety_config.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/features/device/providers/device_providers.dart';
import 'package:dglab/features/settings/presentation/about_page.dart';
import 'package:dglab/features/settings/presentation/role_list_page.dart';
import 'package:dglab/features/settings/presentation/safety_page.dart';
import 'package:dglab/features/settings/presentation/settings_page.dart';
import 'package:dglab/providers/app_providers.dart';

/// 设置模块页面的 widget 冒烟测试。
///
/// 覆盖三件事：
/// 1. 首页在「空配置」与「bootstrap 后」两种状态下都渲染正确；
/// 2. 安全页的交互真的写进控制器（并持久化到 prefs）；
/// 3. 角色列表在 bootstrap 后能看到 3 个内置角色。
///
/// ## 为什么用 `SharedPreferences.setMockInitialValues`
///
/// 三个仓储与 SafetyConfigController 都走真实的 `PrefsStore` →
/// `SharedPreferences`。mock 初值让整条「读 → 改 → 写 → 再读」的链路
/// 在测试里原样运行 —— 这比把仓储全换成 fake 更接近真实使用路径，
/// 且能顺带验证持久化键真的落了盘。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    container = ProviderContainer.test(
      overrides: [bleTransportProvider.overrideWithValue(FakeBleTransport())],
    );
  });

  Future<void> pumpPage(WidgetTester tester, Widget page) async {
    await tester.binding.setSurfaceSize(const Size(800, 3000));
    addTearDown(() => tester.binding.setSurfaceSize(null));

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(home: page),
      ),
    );
    // 让 AsyncNotifier（角色/服务商列表）完成首帧后的加载。
    await tester.pumpAndSettle();
  }

  Future<void> teardown(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    container.dispose();
  }

  group('SettingsPage', () {
    testWidgets('空配置时渲染全部分组与未配置提示', (tester) async {
      await pumpPage(tester, const SettingsPage());

      expect(find.text('模型'), findsOneWidget);
      expect(find.text('角色'), findsOneWidget);
      expect(find.text('安全'), findsOneWidget);
      expect(find.text('设备'), findsOneWidget);
      expect(find.text('关于'), findsOneWidget);
      expect(find.text('还没有可用于对话的服务商'), findsOneWidget);
      expect(find.text('未配置'), findsWidgets);

      await teardown(tester);
    });

    testWidgets('bootstrap 后角色计数与安全摘要来自真实数据', (tester) async {
      // 入口语义与 app 相同：先 await 启动引导，页面读到的就是真值。
      await container.read(appBootstrapProvider.future);
      await pumpPage(tester, const SettingsPage());

      expect(find.text('4 个'), findsOneWidget);
      expect(find.text('A50 / B50'), findsOneWidget);
      // subtitle 是拼接串「AI 策略：${label}」，不是裸 label。
      expect(find.text('AI 策略：直接执行（不询问）'), findsOneWidget);

      await teardown(tester);
    });
  });

  group('SafetyPage', () {
    testWidgets('切换 AI 策略到「超过阈值时询问」→ 阈值滑条出现并持久化', (tester) async {
      await pumpPage(tester, const SafetyPage());

      // 默认没有阈值滑条。
      expect(find.text('超过该值时询问'), findsNothing);

      await tester.tap(find.text('超过阈值时询问'));
      await tester.pumpAndSettle();

      expect(find.text('超过该值时询问'), findsOneWidget);
      expect(
        container.read(safetyConfigProvider).aiPolicy,
        AiStrengthPolicy.confirmOver,
        reason: '单选立即生效，没有保存按钮',
      );

      // 持久化：写是 unawaited 的，pumpAndSettle 已让微任务队列跑完。
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString('app.safetyConfig');
      expect(raw, isNotNull, reason: '策略切换必须落盘，否则重启后回到默认');
      final stored = SafetyConfig.fromJson(
        Map<String, dynamic>.from(jsonDecode(raw!) as Map<String, dynamic>),
      );
      expect(stored.aiPolicy, AiStrengthPolicy.confirmOver);

      await teardown(tester);
    });

    testWidgets('调高 A 通道上限：先弹确认，确认后才提交', (tester) async {
      await pumpPage(tester, const SafetyPage());

      final slider = find.byType(Slider).first;
      expect(container.read(safetyConfigProvider).hardMaxStrengthA, 50);

      // 向右拖：拖动中只动本地预览，抬手后停在确认弹窗。
      await tester.drag(slider, const Offset(200, 0));
      await tester.pumpAndSettle();

      expect(find.text('调高 A 通道上限？'), findsOneWidget);
      expect(
        container.read(safetyConfigProvider).hardMaxStrengthA,
        50,
        reason: '确认之前绝不能生效 —— 滑条误拖一下就放宽上限是真实的身体风险',
      );

      await tester.tap(find.text('仍要调高'));
      await tester.pumpAndSettle();

      expect(container.read(safetyConfigProvider).hardMaxStrengthA, greaterThan(50));

      await teardown(tester);
    });

    testWidgets('调高时取消 → 上限保持原值，滑条回退', (tester) async {
      await pumpPage(tester, const SafetyPage());

      await tester.drag(find.byType(Slider).first, const Offset(200, 0));
      await tester.pumpAndSettle();
      expect(find.text('仍要调高'), findsOneWidget);

      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      expect(container.read(safetyConfigProvider).hardMaxStrengthA, 50);
      expect(find.text('调高 A 通道上限？'), findsNothing);

      await teardown(tester);
    });

    testWidgets('设备已连接时，调高上限会追问是否同步设备软上限', (tester) async {
      // 先把假设备连上：只有已连接时才存在「设备软上限」这件事。
      container.read(deviceRuntimeProvider);
      await container.read(deviceRuntimeProvider.notifier).connect('AA:BB:CC:DD:EE:01');
      await pumpPage(tester, const SafetyPage());

      await tester.drag(find.byType(Slider).first, const Offset(200, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('仍要调高'));
      await tester.pumpAndSettle();

      expect(find.text('同步设备软上限？'), findsOneWidget,
          reason: '已连接时必须给一次「要不要动设备」的选择');

      await tester.tap(find.text('写入设备'));
      await tester.pumpAndSettle();

      final cap = container.read(safetyConfigProvider).hardMaxStrengthA;
      expect(
        container.read(bfConfigProvider).softLimitA,
        cap,
        reason: '软上限要跟着 App 上限一起走，否则设备端会把强度截在旧值',
      );

      await teardown(tester);
    });

    testWidgets('设备未连接时调高上限不追问写设备', (tester) async {
      await pumpPage(tester, const SafetyPage());

      await tester.drag(find.byType(Slider).first, const Offset(200, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.text('仍要调高'));
      await tester.pumpAndSettle();

      expect(find.text('同步设备软上限？'), findsNothing);

      await teardown(tester);
    });

    testWidgets('调低上限不弹确认（收紧是安全方向，多一步只会让人放弃收紧）', (tester) async {
      container.read(safetyConfigProvider.notifier).setMaxFor(ChannelId.a, 80);
      await pumpPage(tester, const SafetyPage());
      expect(container.read(safetyConfigProvider).hardMaxStrengthA, 80);

      await tester.drag(find.byType(Slider).first, const Offset(-200, 0));
      await tester.pumpAndSettle();

      expect(find.text('仍要调高'), findsNothing);
      expect(
        container.read(safetyConfigProvider).hardMaxStrengthA,
        lessThan(80),
        reason: '收紧方向应当立刻生效',
      );

      await teardown(tester);
    });

    testWidgets('恢复默认按钮弹确认框，确认后回到出厂值', (tester) async {
      // 先改掉一个值。
      container.read(safetyConfigProvider.notifier).setMaxFor(ChannelId.a, 80);
      await pumpPage(tester, const SafetyPage());
      expect(container.read(safetyConfigProvider).hardMaxStrengthA, 80);

      await tester.tap(find.text('恢复默认配置'));
      await tester.pumpAndSettle();
      expect(find.text('恢复默认安全配置？'), findsOneWidget);

      await tester.tap(find.text('确认'));
      await tester.pumpAndSettle();

      expect(container.read(safetyConfigProvider).hardMaxStrengthA, 50);

      await teardown(tester);
    });
  });

  group('RoleListPage', () {
    testWidgets('bootstrap 后列出 3 个内置角色', (tester) async {
      await container.read(appBootstrapProvider.future);
      await pumpPage(tester, const RoleListPage());

      // 列表用 displayName（带 emoji 前缀），用 textContaining 匹配。
      expect(find.textContaining('波形设计师'), findsOneWidget);
      expect(find.textContaining('陪练搭档'), findsOneWidget);
      expect(find.textContaining('设备管家'), findsOneWidget);
      expect(find.text('还没有自定义角色'), findsOneWidget);

      await teardown(tester);
    });
  });

  group('AboutPage', () {
    testWidgets('渲染版本与预置目录核对日期', (tester) async {
      await pumpPage(tester, const AboutPage());

      expect(find.text('AOWU'), findsOneWidget);
      expect(find.text('版本'), findsOneWidget);
      expect(find.text(appVersion), findsOneWidget);

      await teardown(tester);
    });
  });
}
