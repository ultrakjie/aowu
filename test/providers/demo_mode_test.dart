import 'package:dglab/features/device/providers/device_providers.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:dglab/providers/device_link_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 演示模式（2026-12-01）：开启后必须**自动连上假设备**。
///
/// 回归背景：切演示模式会让 `bleConnectionManagerProvider` 重建（transport 变了），
/// 新管理器是未连接状态。若没人去连那台假设备，`isConnected` 永远是 false，
/// 对话页里每一个工具都会返回「设备未连接」—— 用户看到的就是
/// 「演示模式根本没法用」。这不是缺一个便利操作，是缺一条主链路。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
  });

  test('开启演示模式后自动连上模拟设备', () async {
    final container = ProviderContainer.test();
    addTearDown(container.dispose);

    // 必须保持订阅：只 `read` 一次的话 provider 会被回收，
    // 后续「transport 变化 → 管理器重建」这条链根本不会发生。
    final sub = container.listen(deviceLinkProvider, (_, _) {});
    addTearDown(sub.close);

    // 先建立一次运行态（真机模式、未连接）。
    expect(container.read(deviceLinkProvider).isConnected, isFalse);

    container.read(demoModeProvider.notifier).set(true);
    // 自动连接是「读 BF 配置 → connect」的异步链，跑完事件队列即可。
    await pumpEventQueue(times: 30);

    expect(
      container.read(deviceLinkProvider).isConnected,
      isTrue,
      reason: '演示模式必须自动连接，否则所有工具都会回「设备未连接」',
    );
    expect(container.read(deviceRuntimeProvider).bfConfigured, isTrue,
        reason: '连上后软上限应已写入假设备');
  });

  test('关闭演示模式后回到未连接，不会偷偷自动连真机', () async {
    final container = ProviderContainer.test();
    addTearDown(container.dispose);

    final sub = container.listen(deviceLinkProvider, (_, _) {});
    addTearDown(sub.close);

    container.read(demoModeProvider.notifier).set(true);
    await pumpEventQueue(times: 30);
    expect(container.read(deviceLinkProvider).isConnected, isTrue);

    container.read(demoModeProvider.notifier).set(false);
    await pumpEventQueue(times: 30);

    expect(
      container.read(deviceLinkProvider).isConnected,
      isFalse,
      reason: '真机必须由用户显式选择设备再连，不能拿上次的 id 盲连',
    );
  });

  test('演示模式持久化后重启仍是演示模式', () async {
    final first = ProviderContainer.test();
    first.read(demoModeProvider.notifier).set(true);
    await pumpEventQueue();
    first.dispose();

    final second = ProviderContainer.test();
    addTearDown(second.dispose);
    expect(second.read(demoModeProvider), isFalse, reason: 'build 同步返回默认值');

    await second.read(demoModeProvider.notifier).ensureLoaded();
    expect(second.read(demoModeProvider), isTrue, reason: '开关必须落盘');
  });
}
