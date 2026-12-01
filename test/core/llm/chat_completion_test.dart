import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/llm/chat_completion.dart';
import 'package:flutter_test/flutter_test.dart';

/// LLM 传输层的值对象。
///
/// 重点在两处「与协议细节强绑定、写错就上真机才发现」的地方：
/// ① `toJson` 的**条件字段**（`top_p=0` 不能发、无 tools 时不能发 tool_choice）；
/// ② 工具调用的 `arguments` 必须是**原始字符串**（模型给出的 JSON 常常是坏的，
///    在这里就解析会把「可回填的错误」变成「不可解释的崩溃」）。
void main() {
  group('MessageRole', () {
    test('线上字面量与大小写容错', () {
      expect(MessageRole.system.wireName, 'system');
      expect(MessageRole.tool.wireName, 'tool');
      expect(MessageRole.fromWire('USER'), MessageRole.user);
      expect(MessageRole.fromWire(' Assistant '), MessageRole.assistant);
      expect(MessageRole.fromWire('nobody'), isNull);
      expect(MessageRole.fromWire(null), isNull);
    });
  });

  group('ToolCallRequest', () {
    test('解析 OpenAI 的 function 嵌套形态', () {
      final call = ToolCallRequest.fromJson(const <String, dynamic>{
        'id': 'call_1',
        'type': 'function',
        'function': <String, dynamic>{
          'name': 'set_strength',
          'arguments': '{"channel":"a","value":30}',
        },
      });

      expect(call.id, 'call_1');
      expect(call.name, 'set_strength');
      expect(call.decodedArguments, <String, dynamic>{'channel': 'a', 'value': 30});
      expect(call.hasValidArguments, isTrue);
    });

    test('兼容把 function 摊平到顶层的服务商', () {
      final call = ToolCallRequest.fromJson(const <String, dynamic>{
        'id': 'call_2',
        'name': 'stop_waveform',
        'arguments': '{}',
      });
      expect(call.name, 'stop_waveform');
      expect(call.decodedArguments, isEmpty);
    });

    test('空 arguments 视为「无参」，而不是错误', () {
      const call = ToolCallRequest(id: 'c', name: 'emergency_stop');
      expect(call.arguments, isEmpty);
      expect(call.decodedArguments, isEmpty);
      expect(call.hasValidArguments, isTrue, reason: '无参工具不该被判成参数非法');
    });

    test('模型给出的坏 JSON 保留原文，只把「能否解析」暴露出来', () {
      const call = ToolCallRequest(id: 'c', name: 'set_strength', arguments: '{"value":30,}');
      expect(call.hasValidArguments, isFalse);
      expect(call.decodedArguments, isNull);
      expect(
        call.arguments,
        '{"value":30,}',
        reason: '原文必须原样保留 —— 工具层要把这段坏 JSON 回填给模型让它自己改',
      );
    });

    test('toJson 使用协议要求的嵌套结构', () {
      const call = ToolCallRequest(id: 'c1', name: 'play_waveform', arguments: '{"name":"雨"}');
      expect(call.toJson(), <String, dynamic>{
        'id': 'c1',
        'type': 'function',
        'function': <String, dynamic>{'name': 'play_waveform', 'arguments': '{"name":"雨"}'},
      });
    });
  });

  group('ChatMessage', () {
    test('toJson：system / user 只带 role 与 content', () {
      expect(ChatMessage.system('你是助手').toJson(),
          <String, dynamic>{'role': 'system', 'content': '你是助手'});
      expect(ChatMessage.user('你好').toJson(), <String, dynamic>{'role': 'user', 'content': '你好'});
    });

    test('toJson：带工具调用的 assistant 不写 content（空串会让部分服务商 400）', () {
      final message = ChatMessage.assistantWithTools(<ToolCallRequest>[
        const ToolCallRequest(id: 'c1', name: 'device_get_status', arguments: '{}'),
      ]);

      final json = message.toJson();
      expect(json.containsKey('content'), isFalse);
      expect(json['role'], 'assistant');
      expect((json['tool_calls']! as List).single, <String, dynamic>{
        'id': 'c1',
        'type': 'function',
        'function': <String, dynamic>{'name': 'device_get_status', 'arguments': '{}'},
      });
    });

    test('toJson：工具结果必须带 tool_call_id', () {
      final message = ChatMessage.toolResult(toolCallId: 'c1', content: '{"ok":true}');
      expect(message.toJson(), <String, dynamic>{
        'role': 'tool',
        'content': '{"ok":true}',
        'tool_call_id': 'c1',
      });
    });

    test('fromJson：容忍多模态数组形态的内容（回放历史会话时才遇到）', () {
      final message = ChatMessage.fromJson(const <String, dynamic>{
        'role': 'user',
        'content': <Object>[
          {'type': 'text', 'text': '前半'},
          {'type': 'image_url', 'image_url': <String, dynamic>{'url': 'http://x'}},
          {'type': 'text', 'text': '后半'},
        ],
      });
      expect(message.content, '前半后半');
    });

    test('fromJson → toJson 往返一致', () {
      const original = ChatMessage(
        role: MessageRole.assistant,
        content: null,
        toolCalls: <ToolCallRequest>[
          ToolCallRequest(id: 'c1', name: 'set_strength', arguments: '{"value":30}'),
          ToolCallRequest(id: 'c2', name: 'stop_waveform', arguments: '{}'),
        ],
      );

      final restored = ChatMessage.fromJson(original.toJson());
      expect(restored, original);
      expect(restored.toJson(), original.toJson());
    });

    test('copyWith 能真正清空 content（哨兵值，不是「不改」）', () {
      const message = ChatMessage(role: MessageRole.assistant, content: '有内容');
      expect(message.copyWith(content: null).content, isNull);
      expect(message.copyWith().content, '有内容');
    });

    test('值相等包含工具调用列表', () {
      const a = ChatMessage(
        role: MessageRole.assistant,
        toolCalls: <ToolCallRequest>[ToolCallRequest(id: 'c', name: 'n', arguments: '{}')],
      );
      const b = ChatMessage(
        role: MessageRole.assistant,
        toolCalls: <ToolCallRequest>[ToolCallRequest(id: 'c', name: 'n', arguments: '{}')],
      );
      expect(a, b);
      expect(a.hashCode, b.hashCode);
      expect(a, isNot(b.copyWith(content: 'x')));
    });
  });

  group('TokenUsage', () {
    test('两套字段名都认', () {
      final openai = TokenUsage.fromJson(const <String, dynamic>{
        'prompt_tokens': 12,
        'completion_tokens': 7,
        'total_tokens': 19,
      });
      expect(openai, const TokenUsage(promptTokens: 12, completionTokens: 7, totalTokens: 19));

      final anthropicStyle = TokenUsage.fromJson(const <String, dynamic>{
        'input_tokens': 12,
        'output_tokens': 7,
      });
      expect(
        anthropicStyle,
        const TokenUsage(promptTokens: 12, completionTokens: 7, totalTokens: 19),
        reason: '没有 total 时用 prompt + completion 兜底',
      );
    });

    test('缺失或非法时返回 null（由调用方回落 zero）', () {
      expect(TokenUsage.fromJson(null), isNull);
      expect(TokenUsage.fromJson('不是对象'), isNull);
    });

    test('可累加（多轮工具循环里统计总用量）', () {
      const a = TokenUsage(promptTokens: 10, completionTokens: 5, totalTokens: 15);
      const b = TokenUsage(promptTokens: 20, completionTokens: 8, totalTokens: 28);
      expect(a + b, const TokenUsage(promptTokens: 30, completionTokens: 13, totalTokens: 43));
    });
  });

  group('ChatCompletionRequest.toJson', () {
    const base = ChatCompletionRequest(
      model: 'deepseek-chat',
      messages: <ChatMessage>[ChatMessage.user('你好')],
    );

    test('非流式不写 stream，也不写未设置的采样参数', () {
      final json = base.toJson();
      expect(json.keys, containsAll(<String>['model', 'messages']));
      expect(json.containsKey('stream'), isFalse);
      expect(json.containsKey('temperature'), isFalse);
      expect(json.containsKey('max_tokens'), isFalse);
      expect(json.containsKey('tools'), isFalse);
    });

    test('top_p 为 0 时不发送（发 0 会让模型只出最高概率 token）', () {
      expect(base.copyWith(topP: 0).toJson().containsKey('top_p'), isFalse);
      expect(base.copyWith(topP: 0.9).toJson()['top_p'], 0.9);
    });

    test('没有 tools 时不发送 tool_choice（多数服务商会直接 400）', () {
      final json = base.copyWith(toolChoice: 'auto').toJson();
      expect(json.containsKey('tool_choice'), isFalse);
      expect(json.containsKey('tools'), isFalse);
    });

    test('有 tools 时才带上 tools 与 tool_choice', () {
      final json = base
          .copyWith(
            tools: const <Map<String, dynamic>>[
              <String, dynamic>{'type': 'function', 'function': <String, dynamic>{'name': 'x'}},
            ],
            toolChoice: 'required',
          )
          .toJson();
      expect(json['tools'], isA<List<Object?>>());
      expect(json['tool_choice'], 'required');
    });

    test('extra 透传服务商特有字段', () {
      final json = base.copyWith(extra: const <String, dynamic>{'enable_search': true}).toJson();
      expect(json['enable_search'], isTrue);
    });
  });

  group('ChatCompletionResponse.parse', () {
    test('文本响应', () {
      final result = ChatCompletionResponse.parse(const <String, dynamic>{
        'id': 'chatcmpl-1',
        'model': 'deepseek-chat',
        'choices': <Object>[
          <String, dynamic>{
            'index': 0,
            'message': <String, dynamic>{'role': 'assistant', 'content': '你好呀'},
            'finish_reason': 'stop',
          },
        ],
        'usage': <String, dynamic>{'prompt_tokens': 5, 'completion_tokens': 3, 'total_tokens': 8},
      });

      expect(result.isOk, isTrue);
      final response = result.valueOrNull!;
      expect(response.message.content, '你好呀');
      expect(response.message.role, MessageRole.assistant);
      expect(response.finishReason, 'stop');
      expect(response.wantsToolCalls, isFalse);
      expect(response.usage.totalTokens, 8);
    });

    test('工具调用响应：content 可为 null，工具参数保持原始字符串', () {
      final result = ChatCompletionResponse.parse(const <String, dynamic>{
        'choices': <Object>[
          <String, dynamic>{
            'message': <String, dynamic>{
              'role': 'assistant',
              'content': null,
              'tool_calls': <Object>[
                <String, dynamic>{
                  'id': 'call_1',
                  'type': 'function',
                  'function': <String, dynamic>{
                    'name': 'play_waveform',
                    'arguments': '{"waveform":"rain","duration_ms":20000}',
                  },
                },
              ],
            },
            'finish_reason': 'tool_calls',
          },
        ],
      });

      expect(result.isOk, isTrue);
      final response = result.valueOrNull!;
      expect(response.wantsToolCalls, isTrue);
      expect(response.message.toolCalls.single.name, 'play_waveform');
      expect(response.message.toolCalls.single.decodedArguments!['waveform'], 'rain');
      expect(response.message.content, isNull);
      expect(response.usage, TokenUsage.zero, reason: '没给 usage 时回落 zero，不抛');
    });

    test('被字符串包一层的 JSON 也能解析', () {
      final result = ChatCompletionResponse.parse(
        '{"choices":[{"message":{"role":"assistant","content":"ok"}}]}',
      );
      expect(result.valueOrNull!.message.content, 'ok');
    });

    test('200 响应体里塞 error 对象时被识别为失败', () {
      final result = ChatCompletionResponse.parse(const <String, dynamic>{
        'error': <String, dynamic>{'message': 'invalid api key', 'code': 'invalid_api_key'},
      });
      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('invalid api key'));
      expect((result.failureOrNull! as LlmFailure).kind, LlmFailureKind.badRequest);
    });

    test('缺 choices / 缺 message / 非 JSON 都返回带 kind 的失败而不是抛异常', () {
      final noChoices = ChatCompletionResponse.parse(const <String, dynamic>{'id': 'x'});
      expect(noChoices.isErr, isTrue);
      expect((noChoices.failureOrNull! as LlmFailure).kind, LlmFailureKind.malformedResponse);

      final noMessage =
          ChatCompletionResponse.parse(const <String, dynamic>{'choices': <Object>[<String, dynamic>{}]});
      expect(noMessage.isErr, isTrue);

      final notJson = ChatCompletionResponse.parse('{ 坏 JSON');
      expect(notJson.isErr, isTrue);
    });
  });

  group('ToolCallAccumulator', () {
    test('并行工具调用的交错分片按 index 正确归位', () {
      final acc = ToolCallAccumulator();

      // #0 首片，紧接着 #1 首片，然后两个交替续片 —— 这是真实交错形态
      acc.merge(index: 0, id: 'call_a', name: 'device_get_status', argumentsDelta: '{"s');
      acc.merge(index: 1, id: 'call_b', name: 'set_strength', argumentsDelta: '{"chan');
      acc.merge(index: 0, argumentsDelta: 'tatus":true}');
      acc.merge(index: 1, argumentsDelta: 'nel":"b","value":40}');

      final calls = acc.build();
      expect(calls, hasLength(2));
      expect(calls[0].name, 'device_get_status');
      expect(calls[0].arguments, '{"status":true}');
      expect(calls[0].decodedArguments, <String, dynamic>{'status': true});
      expect(calls[1].name, 'set_strength');
      expect(calls[1].arguments, '{"channel":"b","value":40}');
      expect(calls[1].id, 'call_b');
      expect(calls[1].decodedArguments!['value'], 40);
    });

    test('id 与 name 只在首片出现也能拼完整', () {
      final acc = ToolCallAccumulator();
      acc.merge(index: 0, id: 'call_x', name: 'play_waveform_raw');
      acc.merge(index: 0, argumentsDelta: '{"segments":');
      acc.merge(index: 0, argumentsDelta: '[{"f":30,"s":50}]}');

      final calls = acc.build();
      expect(calls.single.id, 'call_x');
      expect(calls.single.name, 'play_waveform_raw');
      expect(calls.single.hasValidArguments, isTrue);
    });

    test('既没有 index 也没有 id 的续片归到当前调用，不会被拆成两条', () {
      final acc = ToolCallAccumulator();
      acc.merge(index: 0, id: 'call_x', name: 'set_strength');
      acc.merge(argumentsDelta: '{"channel"');
      acc.merge(argumentsDelta: ':  "a"}');

      expect(acc.build(), hasLength(1));
      expect(acc.build().single.arguments, '{"channel":  "a"}');
    });

    test('新 id 但省略 index → 新开一条（而不是并进上一条）', () {
      final acc = ToolCallAccumulator();
      acc.merge(id: 'call_a', name: 'first');
      acc.merge(id: 'call_b', name: 'second');

      final calls = acc.build();
      expect(calls, hasLength(2));
      expect(calls.map((c) => c.name), <String>['first', 'second']);
    });

    test('同一 id 再次出现时回到原槽位', () {
      final acc = ToolCallAccumulator();
      acc.merge(id: 'call_a', name: 'first');
      acc.merge(id: 'call_b', name: 'second');
      acc.merge(id: 'call_a', argumentsDelta: '{"x":1}');

      final calls = acc.build();
      expect(calls, hasLength(2));
      expect(calls[0].name, 'first');
      expect(calls[0].arguments, '{"x":1}');
      expect(calls[1].arguments, isEmpty);
    });

    test('按 index 升序输出，与模型下发顺序一致', () {
      final acc = ToolCallAccumulator();
      acc.merge(index: 2, id: 'c', name: 'third');
      acc.merge(index: 0, id: 'a', name: 'first');
      acc.merge(index: 1, id: 'b', name: 'second');

      expect(acc.build().map((c) => c.name), <String>['first', 'second', 'third']);
    });

    test('空累积器与 clear', () {
      final acc = ToolCallAccumulator();
      expect(acc.isEmpty, isTrue);
      expect(acc.build(), isEmpty);

      acc.merge(index: 0, id: 'c', name: 'n');
      expect(acc.isEmpty, isFalse);
      expect(acc.length, 1);

      acc.clear();
      expect(acc.isEmpty, isTrue);
    });
  });
}
