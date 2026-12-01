import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/features/device/providers/manual_control_controller.dart';
import 'package:dglab/features/waveform/data/builtin_waveforms.dart';
import 'package:dglab/features/waveform/domain/waveform_synthesizer.dart';
import 'package:dglab/features/waveform/providers/waveform_providers.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:dglab/providers/device_link_providers.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 对话页「暂停 / 继续」的动作链路（2026-11-28）。
///
/// 这里要守住两条：
/// 1. 暂停必须**记住**强度与波形，否则「继续」只能恢复一半；
/// 2. 暂停必须**把输出归零**，否则按钮的承诺（停下来）没兑现。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    container = ProviderContainer.test(
      overrides: [bleTransportProvider.overrideWithValue(FakeBleTransport())],
    );
  });

  tearDown(() => container.dispose());

  WavePattern sample() => WaveformSynthesizer.fromBuiltin(BuiltinWaveform.values.first).pattern;

  test('暂停：记住强度与波形，并把输出归零', () async {
    container.read(manualControlProvider.notifier).setTarget(ChannelId.a, 30);
    container.read(wavePlaybackProvider.notifier).play(sample());

    expect(container.read(pausedOutputProvider), isNull, reason: '开始播放时没有暂停快照');

    await container.read(pauseOutputActionProvider)();

    final paused = container.read(pausedOutputProvider);
    expect(paused, isNotNull);
    expect(paused!.a, 30, reason: '要记住暂停前的强度目标');
    expect(paused.patternId, isNotNull, reason: '也要记住正在播的波形');
    expect(container.read(manualControlProvider).desiredA, 0, reason: '暂停必须归零');
    expect(container.read(wavePlaybackProvider).isPaused, isTrue);
  });

  test('继续：恢复强度、接上波形、清掉快照', () async {
    container.read(manualControlProvider.notifier).setTarget(ChannelId.a, 30);
    container.read(wavePlaybackProvider.notifier).play(sample());
    await container.read(pauseOutputActionProvider)();

    await container.read(resumeOutputActionProvider)();

    expect(container.read(manualControlProvider).desiredA, 30, reason: '回到暂停前的目标');
    expect(container.read(wavePlaybackProvider).isPaused, isFalse);
    expect(container.read(pausedOutputProvider), isNull, reason: '恢复后快照要清掉');
  });

  test('没有任何输出时暂停是空操作（不会留下假快照）', () async {
    await container.read(pauseOutputActionProvider)();
    expect(container.read(pausedOutputProvider), isNull);
  });

  test('没有快照时继续是空操作', () async {
    await container.read(resumeOutputActionProvider)();
    expect(container.read(manualControlProvider).desiredA, 0);
  });
}
