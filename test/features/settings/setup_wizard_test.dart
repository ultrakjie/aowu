import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/storage/secure_store.dart';
import 'package:dglab/core/theme/app_theme.dart';
import 'package:dglab/features/settings/presentation/setup_wizard_page.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../support/fake_secure_key_value_store.dart';

/// 新手配置向导（2026-11）：只测「看得见的引导路径」。
///
/// 自动配置那一步会发真实网络请求，属于真机验收范围；这里验证的是
/// 小白用户最容易卡住的前两屏 —— 能不能找到推荐、选中后能不能进下一步、
/// 本地服务是不是跳过了根本不适用的密钥输入。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    container = ProviderContainer.test(
      overrides: [
        bleTransportProvider.overrideWithValue(FakeBleTransport()),
        secureStoreProvider.overrideWithValue(
          SecureStore(backend: FakeSecureKeyValueStore()),
        ),
      ],
    );
  });

  tearDown(() => container.dispose());

  Future<void> pumpWizard(WidgetTester tester) async {
    await tester.binding.setSurfaceSize(const Size(800, 1800));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: AppTheme.dark,
          home: const SetupWizardPage(),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('首屏给出推荐服务商；未选择时不能进入下一步', (tester) async {
    await pumpWizard(tester);

    expect(find.text('让 AI 帮你生成波形'), findsOneWidget);
    expect(find.text('为你推荐'), findsOneWidget);
    expect(find.text('DeepSeek 深度求索'), findsOneWidget);
    expect(find.text('小米 MiMo'), findsOneWidget);
    expect(find.text('Ollama（本机）'), findsOneWidget);
    expect(find.text('先选一家服务商'), findsOneWidget);

    final next = find.widgetWithText(FilledButton, '下一步');
    expect(tester.widget<FilledButton>(next).enabled, isFalse);
  });

  testWidgets('选中云端服务商 → 下一步进入「粘贴密钥」并给出申请地址', (tester) async {
    await pumpWizard(tester);

    await tester.tap(find.text('DeepSeek 深度求索'));
    await tester.pumpAndSettle();
    expect(find.text('已选择：DeepSeek 深度求索'), findsOneWidget);

    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();

    expect(find.text('把 DeepSeek 深度求索 的密钥贴进来'), findsOneWidget);
    expect(find.text('申请地址'), findsOneWidget);
    expect(find.text('platform.deepseek.com'), findsNothing);
    expect(find.text('https://platform.deepseek.com'), findsOneWidget);
    expect(find.text('自动完成配置'), findsOneWidget);
    expect(find.textContaining('只保存在本机'), findsOneWidget);
  });

  testWidgets('选中本地服务商 → 跳过密钥输入', (tester) async {
    await pumpWizard(tester);

    await tester.tap(find.text('Ollama（本机）'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('下一步'));
    await tester.pumpAndSettle();

    expect(find.text('Ollama（本机） 不需要密钥'), findsOneWidget);
    expect(find.text('自动完成配置'), findsOneWidget);
    // 密钥输入框不应出现（obscure 的 TextField 只属于远程服务商流程）。
    expect(find.text('API Key'), findsNothing);
  });

  testWidgets('搜索能过滤到指定服务商', (tester) async {
    await pumpWizard(tester);

    await tester.enterText(find.byType(TextField).first, 'deepseek');
    await tester.pumpAndSettle();

    expect(find.text('DeepSeek 深度求索'), findsOneWidget);
    expect(find.text('小米 MiMo'), findsNothing);
  });
}
