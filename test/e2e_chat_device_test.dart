import 'dart:io';

import 'package:dglab/core/ble/fake_ble_transport.dart';
import 'package:dglab/core/llm/llm_client.dart';
import 'package:dglab/core/llm/llm_model.dart';
import 'package:dglab/core/llm/provider_presets.dart';
import 'package:dglab/core/storage/json_file_store.dart';
import 'package:dglab/core/storage/secure_store.dart';
import 'package:dglab/features/chat/domain/chat_message.dart';
import 'package:dglab/features/chat/providers/chat_providers.dart';
import 'package:dglab/features/device/providers/device_providers.dart';
import 'package:dglab/features/waveform/providers/waveform_providers.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:dglab/providers/llm_providers.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_http_adapter.dart';
import 'support/fake_secure_key_value_store.dart';

/// e2e 全链路（provider 级，无网络无设备）：
///
/// ```text
/// 发消息 → LlmClient(SSE) → 工具循环 → ToolRegistry → 端口
///        → ManualControl / WavePlayback → BleConnectionManager → FakeBleTransport
/// ```
///
/// 验证的不是某个单元，而是「接线」本身：覆盖层、组合根、协议路径上
/// 任何一处断线都会在这里暴露。UI 渲染由各页面 widget 测试覆盖。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tempRoot;
  late FakeBleTransport fakeTransport;
  late FakeHttpAdapter adapter;
  late ProviderContainer container;

  setUp(() async {
    SharedPreferences.setMockInitialValues(<String, Object>{});
    tempRoot = await Directory.systemTemp.createTemp('dglab_e2e_');
    fakeTransport = FakeBleTransport();
    adapter = FakeHttpAdapter();

    container = ProviderContainer.test(
      overrides: [
        bleTransportProvider.overrideWithValue(fakeTransport),
        jsonFileStoreProvider.overrideWithValue(
          JsonFileStore(resolveRoot: () async => tempRoot),
        ),
        secureStoreProvider.overrideWithValue(
          SecureStore(
            backend: FakeSecureKeyValueStore()
              ..values['llm_apikey_p1'] = 'sk-testkey-abcdefghijklmn',
          ),
        ),
        llmClientProvider.overrideWith((ref) {
          final dio = Dio()..httpClientAdapter = adapter;
          return LlmClient(
            dio: dio,
            secureStore: ref.read(secureStoreProvider),
            logger: ref.read(appLoggerProvider),
          );
        }),
      ],
    );
  });

  tearDown(() async {
    container.dispose();
    if (await tempRoot.exists()) await tempRoot.delete(recursive: true);
  });

  /// 配好一家服务商 + 默认模型（e2e 的「设置页」动作等价物）。
  Future<void> setupLlmConfig() async {
    // 与 app 入口同序：先导入内置角色，否则 activeRole 为 null、
    // 工具白名单是空集 —— 那是「忘记启动引导」的复现，不是被测行为。
    await container.read(appBootstrapProvider.future);
    final preset = ProviderPresets.all.firstWhere(
      (candidate) => candidate.hasSeedModels && candidate.supportsModelListing,
    );
    final providers = container.read(llmProvidersProvider.notifier);
    final provider = (await providers.importPreset(preset)).requireValue;
    await providers.saveApiKey(provider.id, 'sk-e2e-key-1234567890');
    await container.read(llmModelsProvider.notifier).upsert(
          LlmModel(
            id: LlmModel.seedId(provider.id, 'test-model'),
            providerId: provider.id,
            modelName: 'test-model',
            isDefault: true,
            maxTokens: 256,
          ).clamped(),
        );
    await container.read(llmConfigBootstrapProvider.future);
  }

  /// 连上假设备（走真实连接序列：写 BF → 归零 → 启动 100ms 循环）。
  Future<void> connectDevice() async {
    final result = await container
        .read(deviceRuntimeProvider.notifier)
        .connect('AA:BB:CC:DD:EE:01', deviceName: '47L121000');
    result.fold((failure) => fail('连接失败：${failure.message}'), (_) {});
  }

  /// 首轮流式返回 device_get_status 工具调用。
  void enqueueStatusToolCall() {
    adapter
      ..enqueue((_, _) => FakeResponses.sseChunks(<String>[
            FakeResponses.dataChunk(<String, dynamic>{
              'choices': <Map<String, dynamic>>[
                <String, dynamic>{
                  'index': 0,
                  'delta': <String, dynamic>{
                    'tool_calls': <Map<String, dynamic>>[
                      <String, dynamic>{
                        'index': 0,
                        'id': 'call_status',
                        'function': <String, dynamic>{
                          'name': 'device_get_status',
                          'arguments': '',
                        },
                      },
                    ],
                  },
                },
              ],
            }),
            FakeResponses.done,
          ]))
      ..enqueue((_, _) => FakeResponses.completion(content: '设备已连接，电量 86%'));
  }

  /// 首轮流式返回 play_waveform 工具调用（A 通道 300ms 平顶波）。
  void enqueuePlayWaveformToolCall() {
    const args =
        '{"waveform":{"kind":"spec","name":"e2e测试波","seed":42,"duration_ms":1000,"channels":{"a":{"silent":false,"strength":{"type":"plateau","value":30},"freq":{"type":"plateau","value":100}},"b":{"silent":true}}}}';
    adapter
      ..enqueue((_, _) => FakeResponses.sseChunks(<String>[
            FakeResponses.dataChunk(<String, dynamic>{
              'choices': <Map<String, dynamic>>[
                <String, dynamic>{
                  'index': 0,
                  'delta': <String, dynamic>{
                    'tool_calls': <Map<String, dynamic>>[
                      <String, dynamic>{
                        'index': 0,
                        'id': 'call_play',
                        'function': <String, dynamic>{
                          'name': 'play_waveform',
                          'arguments': args,
                        },
                      },
                    ],
                  },
                },
              ],
            }),
            FakeResponses.done,
          ]))
      ..enqueue((_, _) => FakeResponses.completion(content: '波形已开始播放'));
  }

  test('状态查询全链路：发消息 → 工具执行 → 结果回填 → 文本收尾', () async {
    await setupLlmConfig();
    await connectDevice();
    enqueueStatusToolCall();

    await container.read(chatMessagesProvider.notifier).send('看看设备状态');

    final messages = container.read(chatMessagesProvider).value ?? const [];
    // 消息序列：user → assistant(tool_calls) → tool → assistant(最终文本)。
    expect(messages, hasLength(4));
    expect(messages[0].role, ChatMessageRole.user);
    expect(messages[1].toolCalls.map((c) => c.name), <String>['device_get_status']);
    expect(messages[2].toolCallId, 'call_status');
    expect(messages[2].content, contains('"connected":true'));
    expect(messages[3].content, '设备已连接，电量 86%');
    expect(
      messages.every((m) => m.status != ChatMessageStatus.streaming),
      isTrue,
      reason: '全部消息都应收口，不再有 streaming 占位',
    );

    // 请求体带工具 schema（陪练搭档 10 个）。
    final firstBody = adapter.bodies.first! as Map<String, dynamic>;
    final tools = firstBody['tools']! as List<dynamic>;
    expect(tools, hasLength(12));

    // 会话已落盘。
    final sessions = await container.read(chatSessionRepositoryProvider).index();
    expect(sessions, hasLength(1));
  });

  test('波形播放全链路：spec 生成 → 安全层 → 真实 B0 帧下发', () async {
    await setupLlmConfig();
    await connectDevice();
    enqueuePlayWaveformToolCall();

    await container.read(chatMessagesProvider.notifier).send('来一段短波形');

    // 播放器已注册（1 秒的波形，断言时必然还在播）。
    final playback = container.read(wavePlaybackProvider);
    expect(playback.hasPattern, isTrue);
    expect(playback.isFinished, isFalse);
    expect(playback.name, 'e2e测试波');

    // 设备真的收到了数据帧（保活帧 + 波形帧都在写）。
    expect(fakeTransport.allWrittenFrames, isNotEmpty);

    final messages = container.read(chatMessagesProvider).value ?? const [];
    expect(messages.last.content, '波形已开始播放');
    expect(messages.any((m) => m.toolCallId != null), isTrue);
  });
}
