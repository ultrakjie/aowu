import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/features/device/providers/device_providers.dart';
import 'package:dglab/features/waveform/providers/waveform_providers.dart';
import 'package:dglab/providers/ai_waveforms.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:dglab/providers/tool_ports.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// 「波形生成与设备解耦」的行为测试（2026-10-08 新需求）：
///
/// - **未连接**：play_waveform 照常生成波形（预览模式），注册进
///   AI 波形注册表，不播放，结果带 preview:true；
/// - **已连接**：照常播放，结果不带 preview；
/// - 「保存到我的波形」按 id 去重。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    container = ProviderContainer.test(
      overrides: [
        bleTransportProvider.overrideWithValue(FakeBleTransport()),
      ],
    );
  });

  tearDown(() => container.dispose());

  const spec = <String, dynamic>{
    'kind': 'spec',
    'name': '预览测试波',
    'seed': 42,
    'duration_ms': 200,
    'channels': <String, dynamic>{
      'a': <String, dynamic>{
        'silent': false,
        'strength': <String, dynamic>{'type': 'plateau', 'value': 30},
        'freq': <String, dynamic>{'type': 'plateau', 'value': 100},
      },
      'b': <String, dynamic>{'silent': true},
    },
  };

  test('未连接：生成波形（预览模式），不播放，注册进注册表', () async {
    final ctx = container.read(toolContextProvider);
    final result = await ctx.wave.playSpec(spec);

    final json = result.toJson();
    expect(json['ok'], isTrue, reason: '未连接不该失败，而是生成预览');
    expect(json['preview'], isTrue);
    expect(json['name'], '预览测试波');
    expect(json['note'], contains('未连接'));

    // 波形进了会话注册表（气泡预览卡按 id 取）。
    final id = json['waveformId']! as String;
    final pattern = container.read(aiWaveformsProvider)[id];
    expect(pattern, isNotNull);
    expect(pattern!.frames, isNotEmpty);

    // 没有播放（设备未连接）。
    expect(container.read(wavePlaybackProvider).hasPattern, isFalse);
  });

  test('已连接：照常播放，结果不带 preview', () async {
    await container
        .read(deviceRuntimeProvider.notifier)
        .connect('AA:BB:CC:DD:EE:01', deviceName: '47L121000');

    final ctx = container.read(toolContextProvider);
    final result = await ctx.wave.playSpec(spec);

    final json = result.toJson();
    expect(json['ok'], isTrue);
    expect(json.containsKey('preview'), isFalse);
    expect(container.read(wavePlaybackProvider).hasPattern, isTrue);
    expect(container.read(wavePlaybackProvider).name, '预览测试波');
  });

  test('保存到我的波形：按 id 去重，已保存集合同步', () async {
    final ctx = container.read(toolContextProvider);
    final result = await ctx.wave.playSpec(spec);
    final id = result.toJson()['waveformId']! as String;
    final pattern = container.read(aiWaveformsProvider)[id]!;

    final save = container.read(saveToLibraryActionProvider);
    expect(await save(pattern), isTrue, reason: '首次保存应成功');
    expect(await save(pattern), isFalse, reason: '重复保存应返回 false（库中已有）');
    expect(container.read(savedWaveformIdsProvider), contains(id));
  });

  test('未连接时安全层按用户配置上限削减峰值（预览也走安全层）', () async {
    final ctx = container.read(toolContextProvider);
    final result = await ctx.wave.playSpec(<String, dynamic>{
      ...spec,
      'channels': <String, dynamic>{
        'a': <String, dynamic>{
          'silent': false,
          // 峰值 100 > 默认用户上限 50 → 应被等比例削减。
          'strength': <String, dynamic>{'type': 'plateau', 'value': 100},
          'freq': <String, dynamic>{'type': 'plateau', 'value': 100},
        },
        'b': <String, dynamic>{'silent': true},
      },
    });

    final json = result.toJson();
    expect(json['ok'], isTrue);
    expect(json['clamped'], isTrue);
    expect(json['peakStrengthA'], lessThanOrEqualTo(50));
  });
}
