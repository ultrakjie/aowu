import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/features/device/providers/device_providers.dart';
import 'package:dglab/features/device/providers/manual_control_controller.dart';
import 'package:dglab/features/waveform/data/builtin_waveforms.dart';
import 'package:dglab/features/waveform/domain/waveform_synthesizer.dart';
import 'package:dglab/features/waveform/providers/waveform_providers.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:dglab/providers/output_notification_sync.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Android 常驻输出通知的同步逻辑（2026-12-02）。
///
/// 守住三条：
/// 1. **连上就启动** —— 前台服务是后台保活的前提，漏了它锁屏几分钟输出就断；
/// 2. **断开要停** —— 否则通知常驻，用户以为还在输出；
/// 3. **内容真的变了才更新** —— 通知每秒刷十次会被系统限流。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('aowu/output_notification');
  late List<MethodCall> calls;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    calls = <MethodCall>[];
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      return true;
    });
  });

  tearDown(() {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  ProviderContainer makeContainer() {
    final container = ProviderContainer.test(
      overrides: [bleTransportProvider.overrideWithValue(FakeBleTransport())],
    );
    addTearDown(container.dispose);
    // 模拟 app.dart 的保活 watch。
    final sub = container.listen(outputNotificationSyncProvider, (_, _) {});
    addTearDown(sub.close);
    return container;
  }

  test('未连接时不启动通知', () async {
    makeContainer();
    await pumpEventQueue(times: 10);

    expect(calls.where((c) => c.method == 'start'), isEmpty);
  });

  test('连接后启动前台服务，断开后停止', () async {
    final container = makeContainer();
    await pumpEventQueue(times: 10);

    await container.read(deviceRuntimeProvider.notifier).connect('AA:BB:CC:DD:EE:01');
    await pumpEventQueue(times: 30);

    final start = calls.where((c) => c.method == 'start').toList();
    expect(start, isNotEmpty, reason: '连接后必须启动前台服务，否则后台会被系统回收');
    expect((start.last.arguments as Map)['text'], contains('A 0'));

    await container.read(deviceRuntimeProvider.notifier).disconnect();
    await pumpEventQueue(times: 30);

    expect(calls.where((c) => c.method == 'stop'), isNotEmpty,
        reason: '断开要移除常驻通知，否则用户以为还在输出');
  });

  test('播放状态变化后通知内容被更新（1Hz 节流）', () async {
    final container = makeContainer();
    await pumpEventQueue(times: 10);
    await container.read(deviceRuntimeProvider.notifier).connect('AA:BB:CC:DD:EE:01');
    await pumpEventQueue(times: 30);

    calls.clear();

    container.read(wavePlaybackProvider.notifier).play(
          WaveformSynthesizer.fromBuiltin(BuiltinWaveform.values.first).pattern,
        );

    // ticker 是 1Hz：等过一个周期即可看到更新。
    await Future<void>.delayed(const Duration(milliseconds: 1300));

    final updates = calls.where((c) => c.method == 'update').toList();
    expect(updates, isNotEmpty);
    expect((updates.last.arguments as Map)['text'], contains('播放中'));
    expect((updates.last.arguments as Map)['title'], 'AOWU · 正在输出');
  });

  test('急停后通知标题切到「已急停」', () async {
    final container = makeContainer();
    await pumpEventQueue(times: 10);
    await container.read(deviceRuntimeProvider.notifier).connect('AA:BB:CC:DD:EE:01');
    await pumpEventQueue(times: 30);

    calls.clear();
    await container.read(manualControlProvider.notifier).emergencyStop(reason: '测试');

    await Future<void>.delayed(const Duration(milliseconds: 1300));

    final updates = calls.where((c) => c.method == 'update').toList();
    expect(updates, isNotEmpty);
    expect((updates.last.arguments as Map)['title'], 'AOWU · 已急停');
  });
}
