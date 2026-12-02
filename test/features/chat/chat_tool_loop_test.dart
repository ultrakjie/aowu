import 'package:dglab/core/llm/chat_completion.dart' as llm;
import 'package:dglab/core/llm/llm_client.dart';
import 'package:dglab/core/llm/llm_model.dart';
import 'package:dglab/core/llm/llm_provider.dart';
import 'package:dglab/core/llm/tool_names.dart';
import 'package:dglab/core/llm/tool_registry.dart';
import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/storage/secure_store.dart';
import 'package:dglab/features/chat/domain/chat_tool_loop.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_http_adapter.dart';
import '../../support/fake_secure_key_value_store.dart';

/// [ChatToolLoop] 的多轮循环测试：**全链路走真实的 LlmClient + Dio 拦截器**
/// （FakeHttpAdapter 供响应），只假网络与设备端口。
void main() {
  late FakeHttpAdapter adapter;
  late LlmClient client;
  late _FakeDevicePort device;
  late ToolRegistry registry;
  late ToolContext ctx;

  const provider = LlmProvider(
    id: 'p1',
    name: '测试服务商',
    baseUrl: 'https://api.test.com/v1',
  );

  LlmModel model({bool supportsTools = true}) => LlmModel(
        id: 'model_1',
        providerId: 'p1',
        modelName: 'test-model',
        supportsTools: supportsTools,
      );

  /// 首轮流式响应：一次 device_get_status 工具调用。
  ResponseBody sseToolCall({String id = 'call_1', String name = ToolNames.deviceGetStatus}) =>
      FakeResponses.sseChunks(<String>[
        FakeResponses.dataChunk(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 0,
              'delta': <String, dynamic>{
                'tool_calls': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'index': 0,
                    'id': id,
                    'function': <String, dynamic>{'name': name, 'arguments': ''},
                  },
                ],
              },
            },
          ],
        }),
        FakeResponses.dataChunk(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{
              'index': 0,
              'delta': <String, dynamic>{
                'tool_calls': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'index': 0,
                    'function': <String, dynamic>{'arguments': '{}'},
                  },
                ],
              },
            },
          ],
        }),
        FakeResponses.dataChunk(<String, dynamic>{
          'choices': <Map<String, dynamic>>[
            <String, dynamic>{'index': 0, 'delta': <String, dynamic>{}, 'finish_reason': 'tool_calls'},
          ],
        }),
        FakeResponses.done,
      ]);

  setUp(() {
    adapter = FakeHttpAdapter();
    final logger = AppLogger();
    final dio = Dio()..httpClientAdapter = adapter;
    // AuthInterceptor 需要 providerId 对应的密钥，否则本机直接拦下。
    final backend = FakeSecureKeyValueStore()
      ..values['llm_apikey_p1'] = 'sk-testkey-abcdefghijklmn';
    client = LlmClient(
      dio: dio,
      secureStore: SecureStore(backend: backend, logger: logger),
      logger: logger,
    );
    device = _FakeDevicePort();
    registry = ToolRegistry.defaultRegistry();
    ctx = ToolContext(device: device, wave: _NoopWavePort());
  });

  List<llm.ChatMessage> baseMessages() => const <llm.ChatMessage>[
        llm.ChatMessage.system('你是测试助手'),
        llm.ChatMessage.user('看看设备状态'),
      ];

  group('协议模式', () {
    test('工具调用一轮：执行 → 回填 → 次轮文本收尾，回调顺序正确', () async {
      adapter
        ..enqueue((_, _) => sseToolCall())
        ..enqueue((_, _) => FakeResponses.completion(content: '设备一切正常'));

      final events = <String>[];
      final toolResults = <String>[];
      final finalText = await ChatToolLoop().run(
        baseMessages: baseMessages(),
        model: model(),
        provider: provider,
        client: client,
        registry: registry,
        toolContext: ctx,
        allowedTools: ToolNames.all.toSet(),
        onTextDelta: (_) => events.add('delta'),
        onAssistantWithToolCalls: (calls) => events.add('calls:${calls.length}'),
        onToolResult: (toolCallId, result) {
          events.add('tool');
          toolResults.add(result.toJson()['ok'].toString());
        },
        onFinalText: (text) => events.add('final:$text'),
      );

      expect(finalText, '设备一切正常');
      expect(events, <String>['calls:1', 'tool', 'final:设备一切正常']);
      expect(toolResults, <String>['true']);
      expect(device.calls, <String>['status']);

      // 次轮请求：assistant(tool_calls) + role:tool 成对出现（协议红线）。
      final secondBody = adapter.bodies[1]! as Map<String, dynamic>;
      final messages = secondBody['messages']! as List<dynamic>;
      final withCalls = messages.where((m) => (m as Map<String, dynamic>)['tool_calls'] != null);
      final toolMessages = messages.where((m) => (m as Map<String, dynamic>)['role'] == 'tool');
      expect(withCalls.length, 1);
      expect(toolMessages.length, 1);
      expect(
        (toolMessages.first as Map<String, dynamic>)['tool_call_id'],
        'call_1',
      );
    });

    test('args 非法 JSON → 回填 invalid_json，不触达端口', () async {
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
                          'id': 'call_bad',
                          'function': <String, dynamic>{
                            'name': ToolNames.setStrength,
                            'arguments': '{broken',
                          },
                        },
                      ],
                    },
                  },
                ],
              }),
              FakeResponses.done,
            ]))
        ..enqueue((_, _) => FakeResponses.completion(content: '已修正'));

      final results = <String>[];
      await ChatToolLoop().run(
        baseMessages: baseMessages(),
        model: model(),
        provider: provider,
        client: client,
        registry: registry,
        toolContext: ctx,
        allowedTools: ToolNames.all.toSet(),
        onTextDelta: (_) {},
        onAssistantWithToolCalls: (_) {},
        onToolResult: (id, result) => results.add((result as ToolFail).code),
        onFinalText: (_) {},
      );

      expect(results, <String>['invalid_json']);
      expect(device.calls, isEmpty, reason: '参数都没解析出来，绝不能执行');
    });

    test('maxRounds：模型连续要工具 → 收尾轮不带 tools 且带 system 提示', () async {
      // 每一轮（非流式）都返回 tool_calls。
      adapter.always(
        () => FakeResponses.completion(
          toolCalls: <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'call_loop',
              'type': 'function',
              'function': <String, dynamic>{
                'name': ToolNames.deviceGetStatus,
                'arguments': '{}',
              },
            },
          ],
          finishReason: 'tool_calls',
        ),
      );

      await ChatToolLoop().run(
        baseMessages: baseMessages(),
        model: model(),
        provider: provider,
        client: client,
        registry: registry,
        toolContext: ctx,
        allowedTools: ToolNames.all.toSet(),
        onTextDelta: (_) {},
        onAssistantWithToolCalls: (_) {},
        onToolResult: (_, _) {},
        onFinalText: (_) {},
      );

      // rounds 0..maxRounds 共 maxRounds+1 轮，每轮 1 次请求 = 7 次
      // （round0 流式，其余非流式；收尾轮不带 tools）。
      expect(adapter.requestCount, ChatToolLoop.maxRounds + 1);
      final lastBody = adapter.bodies.last! as Map<String, dynamic>;
      expect(lastBody.containsKey('tools'), isFalse, reason: '收尾轮不再给工具');
      final lastMessages = lastBody['messages']! as List<dynamic>;
      expect(
        (lastMessages.last as Map<String, dynamic>)['content'],
        contains('已达工具调用上限'),
      );
    });

    test('allowed 白名单外的真实工具 → forbidden 回填', () async {
      adapter
        ..enqueue((_, _) => FakeResponses.completion(
              toolCalls: <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'call_x',
                  'type': 'function',
                  'function': <String, dynamic>{
                    'name': ToolNames.setStrength,
                    'arguments': '{"channel":"a","mode":"set","value":10}',
                  },
                },
              ],
              finishReason: 'tool_calls',
            ))
        ..enqueue((_, _) => FakeResponses.completion(content: '了解'));

      final codes = <String>[];
      await ChatToolLoop().run(
        baseMessages: baseMessages(),
        model: model(),
        provider: provider,
        client: client,
        registry: registry,
        toolContext: ctx,
        allowedTools: <String>{ToolNames.deviceGetStatus},
        onTextDelta: (_) {},
        onAssistantWithToolCalls: (_) {},
        onToolResult: (_, result) => codes.add((result as ToolFail).code),
        onFinalText: (_) {},
      );

      expect(codes, <String>['forbidden']);
      expect(device.calls, isEmpty);
    });

    test('用户取消：剩余工具队列清空，直接返回 null', () async {
      final cancelToken = CancelToken();
      adapter.enqueue((_, _) => FakeResponses.completion(
              toolCalls: <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'call_1',
                  'type': 'function',
                  'function': <String, dynamic>{
                    'name': ToolNames.deviceGetStatus,
                    'arguments': '{}',
                  },
                },
                <String, dynamic>{
                  'id': 'call_2',
                  'type': 'function',
                  'function': <String, dynamic>{
                    'name': ToolNames.listBuiltinWaveforms,
                    'arguments': '{}',
                  },
                },
              ],
              finishReason: 'tool_calls',
            ));

      final outcome = await ChatToolLoop().run(
        baseMessages: baseMessages(),
        model: model(),
        provider: provider,
        client: client,
        registry: registry,
        toolContext: ctx,
        allowedTools: ToolNames.all.toSet(),
        onTextDelta: (_) {},
        onAssistantWithToolCalls: (_) {},
        onToolResult: (id, _) {
          // 第一个工具执行完立刻点停止。
          if (id == 'call_1') cancelToken.cancel();
        },
        onFinalText: (_) {},
        cancelToken: cancelToken,
      );

      expect(outcome, isNull);
      expect(device.calls, hasLength(1), reason: '第二个工具不应执行');
      expect(adapter.requestCount, 1, reason: '不应再发起下一轮请求');
    });

    test('二次确认：用户拒绝 → user_declined 回填，端口不触达', () async {
      adapter
        ..enqueue((_, _) => FakeResponses.completion(
              toolCalls: <Map<String, dynamic>>[
                <String, dynamic>{
                  'id': 'call_s',
                  'type': 'function',
                  'function': <String, dynamic>{
                    'name': ToolNames.setStrength,
                    'arguments': '{"channel":"a","mode":"set","value":40}',
                  },
                },
              ],
              finishReason: 'tool_calls',
            ))
        ..enqueue((_, _) => FakeResponses.completion(content: '好的，不强加'));

      final codes = <String>[];
      await ChatToolLoop().run(
        baseMessages: baseMessages(),
        model: model(),
        provider: provider,
        client: client,
        registry: registry,
        toolContext: ctx,
        allowedTools: ToolNames.all.toSet(),
        onTextDelta: (_) {},
        onAssistantWithToolCalls: (_) {},
        onToolResult: (_, result) => codes.add((result as ToolFail).code),
        onFinalText: (_) {},
        confirmRequest: (_) async => false,
        shouldConfirm: (_, _) => true,
      );

      expect(codes, <String>['user_declined']);
      expect(device.calls, isEmpty);
    });
  });

  group('降级模式（supportsTools == false）', () {
    test('正文 JSON 代码块 → 提取执行 → 结果以 user 消息回喂', () async {
      adapter
        ..enqueue((_, _) => FakeResponses.sseChunks(<String>[
              FakeResponses.dataChunk(<String, dynamic>{
                'choices': <Map<String, dynamic>>[
                  <String, dynamic>{
                    'index': 0,
                    'delta': <String, dynamic>{
                      'content': '好的，我来查看。\n```json\n{"tool":"device_get_status","args":{}}\n```',
                    },
                  },
                ],
              }),
              FakeResponses.done,
            ]))
        ..enqueue((_, _) => FakeResponses.completion(content: '设备已连接，电量 86%'));

      final finalText = await ChatToolLoop().run(
        baseMessages: baseMessages(),
        model: model(supportsTools: false),
        provider: provider,
        client: client,
        registry: registry,
        toolContext: ctx,
        allowedTools: ToolNames.all.toSet(),
        onTextDelta: (_) {},
        onAssistantWithToolCalls: (calls) {
          expect(calls, hasLength(1));
          expect(calls.first.name, ToolNames.deviceGetStatus);
        },
        onToolResult: (_, result) => expect(result.toJson()['ok'], isTrue),
        onFinalText: (_) {},
      );

      expect(finalText, '设备已连接，电量 86%');
      expect(device.calls, <String>['status']);

      // 降级模式请求**不带 tools**；结果以 user 消息回喂。
      final secondBody = adapter.bodies[1]! as Map<String, dynamic>;
      expect(secondBody.containsKey('tools'), isFalse);
      final messages = secondBody['messages']! as List<dynamic>;
      final last = messages.last! as Map<String, dynamic>;
      expect(last['role'], 'user');
      expect(last['content'] as String, contains('工具执行结果'));
    });

    test('正文没有工具调用 → 纯文本直接收尾', () async {
      adapter.enqueue(
        (_, _) => FakeResponses.sseChunks(<String>[
          FakeResponses.dataChunk(<String, dynamic>{
            'choices': <Map<String, dynamic>>[
              <String, dynamic>{
                'index': 0,
                'delta': <String, dynamic>{'content': '你好呀'},
              },
            ],
          }),
          FakeResponses.done,
        ]),
      );

      final finalText = await ChatToolLoop().run(
        baseMessages: baseMessages(),
        model: model(supportsTools: false),
        provider: provider,
        client: client,
        registry: registry,
        toolContext: ctx,
        allowedTools: ToolNames.all.toSet(),
        onTextDelta: (_) {},
        onAssistantWithToolCalls: (_) => fail('不应有工具调用'),
        onToolResult: (_, _) => fail('不应有工具结果'),
        onFinalText: (text) => expect(text, '你好呀'),
      );

      expect(finalText, '你好呀');
    });
  });
}

class _FakeDevicePort implements DeviceControlPort {
  final List<String> calls = <String>[];

  @override
  ToolResult status() {
    calls.add('status');
    return ToolResult.ok(<String, dynamic>{'connected': true, 'battery': 86});
  }

  @override
  Future<ToolResult> setStrength({
    required String channel,
    required String mode,
    required int value,
  }) async {
    calls.add('setStrength');
    return ToolResult.ok(<String, dynamic>{'applied': true});
  }

  @override
  Future<ToolResult> stopWaveform({required String channel}) async {
    calls.add('stopWaveform');
    return ToolResult.ok(<String, dynamic>{'stopped': true});
  }

  @override
  Future<ToolResult> emergencyStop() async {
    calls.add('emergencyStop');
    return ToolResult.ok(<String, dynamic>{'stopped': true});
  }

  @override
  Future<ToolResult> setSoftLimit({
    required String channel,
    required int value,
    required String reason,
  }) async {
    calls.add('setSoftLimit');
    return ToolResult.ok(<String, dynamic>{'applied': true});
  }
}

class _NoopWavePort implements WaveformControlPort {
  @override
  ToolResult builtinList() => ToolResult.ok(<String, dynamic>{'items': <Object>[]});

  @override
  Future<ToolResult> playSpec(Map<String, dynamic> waveformJson, {Duration? holdFor}) async =>
      ToolResult.ok(<String, dynamic>{'waveformId': 'wf'});

  @override
  Future<ToolResult> playRaw(Map<String, dynamic> args, {Duration? holdFor}) async =>
      ToolResult.ok(<String, dynamic>{'waveformId': 'wf'});

  @override
  Future<ToolResult> renewPlayback({Duration? request}) async =>
      ToolResult.ok(<String, dynamic>{'granted_seconds': request?.inSeconds ?? 30});

  @override
  ToolResult savedList() => ToolResult.ok(<String, dynamic>{
        'count': 0,
        'items': const <Object>[],
      });

  @override
  Future<ToolResult> playSaved({required String waveformId, Duration? holdFor}) async =>
      ToolResult.fail('waveform_not_found', 'fake: 没有保存的波形');
}
