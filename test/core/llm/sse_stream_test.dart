import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/llm/chat_completion.dart';
import 'package:dglab/core/llm/sse_stream.dart';
import 'package:flutter_test/flutter_test.dart';

/// SSE 分片解析与流式事件翻译。
///
/// 这一层是**真机上最容易出玄学故障的地方**：本地 `http` 一次给整段响应，
/// 线上会被 TCP 切成任意边界。若没有「跨 chunk 半行」的用例守着，
/// 症状会是「偶发 timeout / 偶发 JSON 解析失败」，且只在弱网出现。
void main() {
  /// 把一段完整 SSE 文本按指定长度切成块，逐块喂进去 —— 用来模拟真实分片。
  List<StreamEvent> feedInSlices(ChatSseParser parser, String text, int sliceSize) {
    final events = <StreamEvent>[];
    for (var i = 0; i < text.length; i += sliceSize) {
      final end = (i + sliceSize) > text.length ? text.length : i + sliceSize;
      events.addAll(parser.addChunk(text.substring(i, end)));
    }
    events.addAll(parser.finish());
    return events;
  }

  /// 一段真实形态的 OpenAI 兼容流：文本增量 + 结束 + [DONE]。
  const textStream = 'data: {"choices":[{"index":0,"delta":{"role":"assistant","content":"你"}}]}\n\n'
      'data: {"choices":[{"index":0,"delta":{"content":"好"}}]}\n\n'
      'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n\n'
      'data: [DONE]\n\n';

  group('SseDecoder', () {
    test('一行一个载荷，空行与非数据行被忽略', () {
      final decoder = SseDecoder();
      final payloads = decoder.addChunk(
        ': 心跳注释\n'
        'event: message\n'
        'id: 42\n'
        '\n'
        'data: {"a":1}\n'
        '\n',
      );
      expect(payloads, <String>['{"a":1}']);
      expect(decoder.hasPending, isFalse);
    });

    test('跨 chunk 的半行：切在 JSON 中间也能拼回完整载荷', () {
      final decoder = SseDecoder();

      expect(decoder.addChunk('data: {"choices":[{"delta":{"con'), isEmpty);
      expect(decoder.addChunk('tent":"你好"}}]}\n'), <String>['{"choices":[{"delta":{"content":"你好"}}]}']);

      expect(decoder.hasPending, isFalse);
    });

    test('一次 chunk 里含多条载荷', () {
      final decoder = SseDecoder();
      final payloads = decoder.addChunk('data: {"i":1}\ndata: [DONE]\n');
      expect(payloads, <String>['{"i":1}', '[DONE]']);
    });

    test('只剥一个前导空格（载荷自身的空格要保留）', () {
      final decoder = SseDecoder();
      expect(decoder.addChunk('data: {"t":"  前导空格"}\n'), <String>['{"t":"  前导空格"}']);
      expect(decoder.addChunk('data:{"t":"无空格"}\n'), <String>['{"t":"无空格"}']);
    });

    test('CRLF 换行同样处理', () {
      final decoder = SseDecoder();
      expect(decoder.addChunk('data: {"a":1}\r\n'), <String>['{"a":1}']);
    });

    test('没有换行结尾的残行要等 flush 才吐出（流被截断时的兜底）', () {
      final decoder = SseDecoder();
      expect(decoder.addChunk('data: {"a":1}'), isEmpty);
      expect(decoder.hasPending, isTrue);
      expect(decoder.flush(), <String>['{"a":1}']);
      expect(decoder.hasPending, isFalse);
      expect(decoder.flush(), isEmpty);
    });

    test('空 chunk 是安全的 no-op', () {
      final decoder = SseDecoder();
      expect(decoder.addChunk(''), isEmpty);
      expect(decoder.hasPending, isFalse);
    });
  });

  group('ChatStreamParser：文本', () {
    test('逐个 delta 产出 TextDelta', () {
      final parser = ChatStreamParser();
      expect(
        parser.push('{"choices":[{"delta":{"content":"你"}}]}'),
        <StreamEvent>[const TextDelta('你')],
      );
      expect(
        parser.push('{"choices":[{"delta":{"content":"好"}}]}'),
        <StreamEvent>[const TextDelta('好')],
      );
      expect(parser.isFinished, isFalse);
    });

    test('空 content 与缺 delta 的块不产出事件（真实流里很常见）', () {
      final parser = ChatStreamParser();
      expect(parser.push('{"choices":[{"delta":{"content":""}}]}'), isEmpty);
      expect(parser.push('{"choices":[{"delta":{"role":"assistant"}}]}'), isEmpty);
      expect(parser.push('{"choices":[]}'), isEmpty);
    });

    test('reasoning_content 单独成事件，不与正文混在一起', () {
      final parser = ChatStreamParser();
      final events = parser.push(
        '{"choices":[{"delta":{"reasoning_content":"先想一下","content":"答案"}}]}',
      );
      expect(events, <StreamEvent>[
        const ReasoningDelta('先想一下'),
        const TextDelta('答案'),
      ]);
    });

    test('同一块里既有正文又有 finish_reason：正文先出，结束事件等 [DONE]', () {
      final parser = ChatStreamParser();
      final events = parser.push('{"choices":[{"delta":{"content":"尾"},"finish_reason":"stop"}]}');
      expect(events, <StreamEvent>[const TextDelta('尾')]);
      expect(parser.finishReason, 'stop');
      expect(parser.isFinished, isFalse, reason: 'usage 可能还在后面的分片里');

      expect(parser.push('[DONE]'), <StreamEvent>[const StreamFinished(finishReason: 'stop')]);
      expect(parser.isFinished, isTrue);
    });
  });

  group('ChatStreamParser：结束与用量', () {
    test('只带 usage、choices 为空的分片被静默接受', () {
      final parser = ChatStreamParser();
      expect(
        parser.push('{"choices":[],"usage":{"prompt_tokens":10,"completion_tokens":5,"total_tokens":15}}'),
        isEmpty,
      );

      final events = parser.push('[DONE]');
      expect(events, <StreamEvent>[
        const StreamFinished(usage: TokenUsage(promptTokens: 10, completionTokens: 5, totalTokens: 15)),
      ]);
      expect(parser.usage.totalTokens, 15);
    });

    test('没有 [DONE] 时靠 finish() 收尾', () {
      final parser = ChatStreamParser();
      parser.push('{"choices":[{"delta":{"content":"hi"},"finish_reason":"stop"}]}');

      final events = parser.finish();
      expect(events, <StreamEvent>[const StreamFinished(finishReason: 'stop')]);
      expect(parser.isFinished, isTrue);
    });

    test('finish 幂等：收尾后再喂任何东西都不产出事件', () {
      final parser = ChatStreamParser();
      parser.push('{"choices":[{"delta":{"content":"hi"}}]}');
      expect(parser.finish(), hasLength(1));
      expect(parser.finish(), isEmpty);
      expect(parser.push('[DONE]'), isEmpty);
      expect(parser.push('{"choices":[{"delta":{"content":"多出来的"}}]}'), isEmpty);
    });

    test('一个事件都没收到就结束 → 明确的失败而不是空成功', () {
      final parser = ChatStreamParser();
      final events = parser.finish();
      expect(events, hasLength(1));
      final error = events.single as StreamError;
      expect(error.failure, isA<LlmFailure>());
      expect((error.failure as LlmFailure).kind, LlmFailureKind.malformedResponse);
    });
  });

  group('ChatStreamParser：错误', () {
    test('非法 JSON 片段 → StreamError 并终止', () {
      final parser = ChatStreamParser();
      final events = parser.push('{"choices":[{"delta":');
      expect(events, hasLength(1));
      final error = events.single as StreamError;
      expect((error.failure as LlmFailure).kind, LlmFailureKind.malformedResponse);
      expect(parser.isFinished, isTrue, reason: '坏片段之后不该继续解析，避免刷屏');
    });

    test('data 里带 error 对象 → 取服务商的中文/英文原文', () {
      final parser = ChatStreamParser();
      final events = parser.push(
        '{"error":{"message":"Rate limit reached","type":"rate_limit_error"}}',
      );
      final error = events.single as StreamError;
      expect(error.failure.message, contains('Rate limit'));
      expect((error.failure as LlmFailure).kind, LlmFailureKind.badRequest);
    });

    test('[DONE] 之后的残留数据被忽略', () {
      final parser = ChatStreamParser();
      parser.push('{"choices":[{"delta":{"content":"ok"}}]}');
      parser.push('[DONE]');
      expect(parser.push('data: {"choices":[{"delta":{"content":"zombie"}}]}'), isEmpty);
    });
  });

  group('ChatStreamParser：工具调用', () {
    test('分片拼接后得到完整调用（id/name 只在首片）', () {
      final parser = ChatStreamParser();

      parser.push(
        '{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_1",'
        '"type":"function","function":{"name":"play_waveform","arguments":""}}]}}]}',
      );
      parser.push('{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"nam"}}]}}]}');
      parser.push('{"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"e\\":\\"rain\\"}"}}]}}]}');
      parser.push('{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}');
      final events = parser.push('[DONE]');

      expect(events, <StreamEvent>[
        const StreamFinished(finishReason: 'tool_calls'),
      ]);
      expect(parser.toolCalls, hasLength(1));
      expect(parser.toolCalls.single.id, 'call_1');
      expect(parser.toolCalls.single.name, 'play_waveform');
      expect(parser.toolCalls.single.decodedArguments, <String, dynamic>{'name': 'rain'});
      expect((events.single as StreamFinished).wantsToolCalls, isTrue);
    });

    test('并行工具调用的交错分片在流结束后正确聚合', () {
      final parser = ChatStreamParser();

      parser.push('{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"a","function":{"name":"device_get_status","arguments":"{}"}}]}}]}');
      parser.push('{"choices":[{"delta":{"tool_calls":[{"index":1,"id":"b","function":{"name":"set_strength","arguments":"{\\"value\\":"}}]}}]}');
      parser.push('{"choices":[{"delta":{"tool_calls":[{"index":1,"function":{"arguments":"50}"}}]}}]}');

      final calls = parser.toolCalls;
      expect(calls, hasLength(2));
      expect(calls[0].name, 'device_get_status');
      expect(calls[1].name, 'set_strength');
      expect(calls[1].decodedArguments!['value'], 50);
    });
  });

  group('ChatSseParser：端到端（模拟真实分片）', () {
    test('任意切分下文本与结束事件都一致', () {
      for (final sliceSize in <int>[1, 3, 7, 13, 64, 1000]) {
        final parser = ChatSseParser();
        final events = feedInSlices(parser, textStream, sliceSize);

        final text = events.whereType<TextDelta>().map((e) => e.text).join();
        expect(text, '你好', reason: '按 $sliceSize 字节切分时文本被拆坏了');

        final finished = events.whereType<StreamFinished>().toList();
        expect(finished, hasLength(1), reason: '按 $sliceSize 字节切分时结束事件数量不对');
        expect(finished.single.finishReason, 'stop');
        expect(parser.isFinished, isTrue);
      }
    });

    test('工具调用流在最小切片（1 字符）下也能聚合正确', () {
      const toolStream =
          'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call_z","type":"function",'
          '"function":{"name":"play_waveform","arguments":""}}]}}]}\n\n'
          'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"{\\"waveform\\":\\"tide\\","}}]}}]}\n\n'
          'data: {"choices":[{"delta":{"tool_calls":[{"index":0,"function":{"arguments":"\\"duration_ms\\":20000}"}}]}}]}\n\n'
          'data: {"choices":[{"delta":{},"finish_reason":"tool_calls"}]}\n\n'
          'data: [DONE]\n\n';

      final parser = ChatSseParser();
      final events = feedInSlices(parser, toolStream, 1);

      expect(events.whereType<TextDelta>(), isEmpty);
      expect(parser.toolCalls, hasLength(1));
      expect(parser.toolCalls.single.id, 'call_z');
      expect(
        parser.toolCalls.single.decodedArguments,
        <String, dynamic>{'waveform': 'tide', 'duration_ms': 20000},
      );
      expect((events.last as StreamFinished).wantsToolCalls, isTrue);
    });

    test('流被截断（没有 [DONE]、最后一条也没有换行结尾）时仍能读出尾部内容', () {
      final parser = ChatSseParser();
      final events = <StreamEvent>[];
      events.addAll(parser.addChunk('data: {"choices":[{"delta":{"content":"半句'));
      events.addAll(parser.addChunk('话"}}]}\n\n'));
      // 最后一条载荷没有换行结尾 → 只有 finish() 里的 flush 能把它捞出来。
      // 弱网下 TCP 断在这半行上是真实会发生的，丢掉它用户会看到「话说到一半」。
      events.addAll(parser.addChunk('data: {"choices":[{"delta":{"content":"没了"}}]}'));
      events.addAll(parser.finish());

      expect(events.whereType<TextDelta>().map((e) => e.text).join(), '半句话没了');
      expect(events.whereType<StreamFinished>(), hasLength(1));
      expect(parser.isFinished, isTrue);
    });

    test('reset 后可以复用同一个 parser（多轮工具循环里省一次分配）', () {
      final parser = ChatSseParser();
      feedInSlices(parser, textStream, 5);
      expect(parser.isFinished, isTrue);

      parser.reset();
      expect(parser.isFinished, isFalse);
      expect(parser.toolCalls, isEmpty);

      final again = feedInSlices(parser, textStream, 5);
      expect(again.whereType<TextDelta>().map((e) => e.text).join(), '你好');
    });
  });
}
