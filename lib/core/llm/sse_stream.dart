import '../error/app_failure.dart';
import '../utils/json_coerce.dart';
import 'chat_completion.dart';

/// SSE（Server-Sent Events）行拆解：把**任意切分**的文本块还原成一条条 `data:` 载荷。
///
/// ## 存在的唯一理由是「跨 chunk 的半行」
///
/// 网络层给到的块边界与行边界毫无关系：一条 `data: {...}` 可能被切成
/// `'data: {"cho'` + `'ices":[...]}\n\n'`。任何「拿到一块就 jsonDecode」的写法
/// 都会在真机上以随机概率失败（本地跑得好好的，一上真机就 timeout）。
/// 因此这里维护一个行缓冲，**只有见到换行才认为一行完整**。
///
/// ## 为什么按行即发，而不是攒到空行再发
///
/// SSE 规范允许一个事件由多条 `data:` 行组成（用 `\n` 连接），
/// 但**所有目标服务商（OpenAI 兼容层）的每条 `data:` 都是完整 JSON**。
/// 实现「攒到空行」反而会在那些不发空行的实现上永远卡住。
/// 这里选择「一条 data 行 = 一个载荷」，是与真实服务商行为对齐的取舍。
class SseDecoder {
  final StringBuffer _buffer = StringBuffer();

  /// 缓冲里是否还有未成行的残留（用于诊断「流被截断」）。
  bool get hasPending => _buffer.isNotEmpty;

  /// 吃进一个文本块，返回本次能确定的载荷（可能为空）。
  List<String> addChunk(String chunk) {
    if (chunk.isEmpty) return const <String>[];

    _buffer.write(chunk);
    final text = _buffer.toString();
    final lines = text.split('\n');

    // 最后一段没有换行结尾 → 是半行，留在缓冲里等下一块。
    _buffer
      ..clear()
      ..write(lines.removeLast());

    final out = <String>[];
    for (final rawLine in lines) {
      final payload = _parseLine(rawLine);
      if (payload != null) out.add(payload);
    }
    return out;
  }

  /// 流结束时冲洗：把缓冲里的残行也当作一行处理。
  List<String> flush() {
    if (_buffer.isEmpty) return const <String>[];
    final rest = _buffer.toString();
    _buffer.clear();
    if (rest.trim().isEmpty) return const <String>[];
    final payload = _parseLine(rest);
    return payload == null ? const <String>[] : <String>[payload];
  }

  /// 返回 `data:` 的载荷；非数据行（`event:` / `id:` / 注释 / 空行）返回 null。
  ///
  /// 只剥**一个**前导空格：SSE 规定 `data: x` 的值是 `x`，而载荷本身
  /// 可能以空格开头（例如文本增量是 `" 你好"`）。
  static String? _parseLine(String rawLine) {
    // 兼容 CRLF。
    final line = rawLine.endsWith('\r') ? rawLine.substring(0, rawLine.length - 1) : rawLine;
    if (line.isEmpty) return null;
    if (line.startsWith(':')) return null; // 注释 / 心跳
    if (!line.startsWith('data:')) return null;

    final value = line.substring(5);
    return value.startsWith(' ') ? value.substring(1) : value;
  }

  void reset() => _buffer.clear();
}

/// 把 SSE 载荷逐步翻译成 [StreamEvent]。
///
/// 有状态的部分只有三处：工具调用分片聚合、`finish_reason`、`usage`。
/// 它们都只在流结束时才"凑齐"，因此不能像解析非流式响应那样一把梭。
class ChatStreamParser {
  final ToolCallAccumulator _toolCalls = ToolCallAccumulator();

  String? _finishReason;
  TokenUsage _usage = TokenUsage.zero;
  bool _finished = false;
  bool _sawAnything = false;

  bool get isFinished => _finished;

  String? get finishReason => _finishReason;

  TokenUsage get usage => _usage;

  /// 已聚合的工具调用（流结束后才完整，流中也返回当前快照）。
  List<ToolCallRequest> get toolCalls => _toolCalls.build();

  /// 吃进一条 SSE 载荷，返回本次产生的事件。
  List<StreamEvent> push(String payload) {
    if (_finished) return const <StreamEvent>[];
    final trimmed = payload.trim();
    if (trimmed.isEmpty) return const <StreamEvent>[];

    if (trimmed == '[DONE]') {
      return <StreamEvent>[_close()];
    }

    final json = JsonCoerce.asMap(JsonCoerce.decode(payload));
    if (json == null) {
      _finished = true;
      return <StreamEvent>[
        const StreamError(
          LlmFailure('流式响应片段不是合法的 JSON', kind: LlmFailureKind.malformedResponse),
        ),
      ];
    }

    // 服务商把错误塞进 data 里（限流、内容审核、参数问题都会这么干）。
    final error = JsonCoerce.asMap(json['error']);
    if (error != null) {
      _finished = true;
      return <StreamEvent>[
        StreamError(
          LlmFailure(
            JsonCoerce.asStringOr(error['message'], '流式响应中返回了错误对象'),
            kind: LlmFailureKind.badRequest,
          ),
        ),
      ];
    }

    _sawAnything = true;

    final usage = TokenUsage.fromJson(json['usage']);
    if (usage != null && usage.totalTokens > 0) _usage = usage;

    final choices = json['choices'];
    // 只有 usage 的收尾块（`stream_options.include_usage`）会走这里 —— 不算异常。
    if (choices is! List || choices.isEmpty) return const <StreamEvent>[];

    final first = JsonCoerce.asMap(choices.first);
    if (first == null) return const <StreamEvent>[];

    final events = <StreamEvent>[];

    // 少数服务商在流式里也发 `message` 而不是 `delta`，两种都接。
    final delta = JsonCoerce.asMap(first['delta']) ?? JsonCoerce.asMap(first['message']);
    if (delta != null) {
      final reasoning = JsonCoerce.asString(delta['reasoning_content']);
      if (reasoning != null && reasoning.isNotEmpty) events.add(ReasoningDelta(reasoning));

      final content = JsonCoerce.asString(delta['content']);
      if (content != null && content.isNotEmpty) events.add(TextDelta(content));

      events.addAll(_readToolCallDeltas(delta['tool_calls']));
    }

    final finishReason = JsonCoerce.asString(first['finish_reason']);
    if (finishReason != null) _finishReason = finishReason;

    return events;
  }

  List<StreamEvent> _readToolCallDeltas(Object? source) {
    if (source is! List) return const <StreamEvent>[];

    final out = <StreamEvent>[];
    for (var position = 0; position < source.length; position++) {
      final entry = JsonCoerce.asMap(source[position]);
      if (entry == null) continue;

      // `index` 是分片键，但部分服务商省略它 → 退回「在本次数组里的下标」。
      final index = JsonCoerce.asInt(entry['index']) ?? position;
      final id = JsonCoerce.asString(entry['id']);
      final function = JsonCoerce.asMap(entry['function']) ?? const <String, dynamic>{};
      final name = JsonCoerce.asString(function['name']);
      final argumentsDelta = JsonCoerce.asString(function['arguments']);

      _toolCalls.merge(index: index, id: id, name: name, argumentsDelta: argumentsDelta);
      out.add(
        ToolCallDelta(index: index, id: id, nameDelta: name, argumentsDelta: argumentsDelta),
      );
    }
    return out;
  }

  /// 流结束时的收尾事件。幂等 —— 重复调用只出一次。
  ///
  /// 只在**流真正结束**时才发 [StreamFinished]（而不是一见到 `finish_reason` 就发）：
  /// OpenAI 的 `include_usage` 把 token 用量放在 `finish_reason` 之后的独立分片里，
  /// 提前收摊会丢掉它。
  List<StreamEvent> finish() {
    if (_finished) return const <StreamEvent>[];
    if (!_sawAnything) {
      _finished = true;
      return <StreamEvent>[
        const StreamError(
          LlmFailure('流式响应没有返回任何内容', kind: LlmFailureKind.malformedResponse),
        ),
      ];
    }
    return <StreamEvent>[_close()];
  }

  StreamEvent _close() {
    _finished = true;
    return StreamFinished(finishReason: _finishReason, usage: _usage);
  }

  void reset() {
    _toolCalls.clear();
    _finishReason = null;
    _usage = TokenUsage.zero;
    _finished = false;
    _sawAnything = false;
  }
}

/// 把「文本块 → SSE 载荷 → 事件」两步串起来，供 `LlmClient` 直接消费。
class ChatSseParser {
  final SseDecoder decoder = SseDecoder();
  final ChatStreamParser parser = ChatStreamParser();

  bool get isFinished => parser.isFinished;

  List<ToolCallRequest> get toolCalls => parser.toolCalls;

  String? get finishReason => parser.finishReason;

  TokenUsage get usage => parser.usage;

  /// 喂入一个（可能只是半行的）文本块。
  List<StreamEvent> addChunk(String chunk) {
    final events = <StreamEvent>[];
    for (final payload in decoder.addChunk(chunk)) {
      events.addAll(parser.push(payload));
    }
    return events;
  }

  /// 传输层结束（正常关闭）时调用。
  List<StreamEvent> finish() {
    final events = <StreamEvent>[];
    for (final payload in decoder.flush()) {
      events.addAll(parser.push(payload));
    }
    events.addAll(parser.finish());
    return events;
  }

  void reset() {
    decoder.reset();
    parser.reset();
  }
}
