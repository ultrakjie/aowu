import 'package:meta/meta.dart';

import '../error/app_failure.dart';
import '../error/result.dart';
import '../utils/json_coerce.dart';

/// 对话消息的角色。
///
/// ⚠️ **刻意不叫 `ChatRole`**：`ChatRole` 在本项目里已经是
/// 「角色设置」这个业务实体（`features/settings/domain/chat_role.dart`，
/// 见 `docs/03` §1.3）。两者含义完全不同 —— 一个是协议里的会话角色，
/// 一个是用户可编辑的人设。同名会让人在 `import` 时写错文件还不报错。
enum MessageRole {
  system('system'),
  user('user'),
  assistant('assistant'),
  tool('tool');

  const MessageRole(this.wireName);

  /// 线上协议字面量。与 `name` 分离：Dart 侧小写枚举，协议侧可能有大写变体。
  final String wireName;

  static MessageRole? fromWire(Object? value) {
    // `JsonCoerce.asString` 刻意不 trim（见其文档），这里必须自己 trim ——
    // 服务商响应里带尾随空格并不罕见，不该因此把整条消息的角色判错。
    final text = JsonCoerce.asString(value)?.trim().toLowerCase();
    if (text == null) return null;
    for (final role in values) {
      if (role.wireName == text) return role;
    }
    return null;
  }
}

/// 模型发起的一次工具调用（`assistant.tool_calls[i]`）。
///
/// **`arguments` 是原始 JSON 字符串，不是 Map** —— 这一点必须保持：
/// ① 模型输出的 JSON 有相当比例是**非法**的（多一个逗号、少一个引号），
///    若在这里就解析，失败信息会丢失，工具层也就没机会把
///    `{"ok":false,"error":"invalid_json"}` 回填给模型让它自己改；
/// ② 流式增量是**按字符串拼接**的，中途根本不存在合法的 JSON。
@immutable
class ToolCallRequest {
  const ToolCallRequest({
    required this.id,
    required this.name,
    this.arguments = '',
  });

  /// 协议要求回填 `role:"tool"` 消息时带上的 `tool_call_id`。
  final String id;

  final String name;

  /// 原始 JSON 字符串（可能是空串 —— 无参工具）。
  final String arguments;

  /// 解析后的参数对象。失败返回 `null`（由工具层决定如何回填错误）。
  Map<String, dynamic>? get decodedArguments {
    if (arguments.trim().isEmpty) return const <String, dynamic>{};
    return JsonCoerce.asMap(JsonCoerce.decode(arguments));
  }

  /// 参数是否为合法 JSON 对象。
  bool get hasValidArguments => decodedArguments != null;

  factory ToolCallRequest.fromJson(Map<String, dynamic> json) {
    // `function` 是 OpenAI 兼容层的规定嵌套；少数服务商把它摊平到顶层，两种都接。
    final function = JsonCoerce.asMap(json['function']) ?? json;
    return ToolCallRequest(
      id: JsonCoerce.asStringOr(json['id'], ''),
      name: JsonCoerce.asStringOr(function['name'], ''),
      arguments: JsonCoerce.asStringOr(function['arguments'], ''),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'type': 'function',
        'function': <String, dynamic>{'name': name, 'arguments': arguments},
      };

  ToolCallRequest copyWith({String? id, String? name, String? arguments}) => ToolCallRequest(
        id: id ?? this.id,
        name: name ?? this.name,
        arguments: arguments ?? this.arguments,
      );

  @override
  bool operator ==(Object other) =>
      other is ToolCallRequest &&
      other.id == id &&
      other.name == name &&
      other.arguments == arguments;

  @override
  int get hashCode => Object.hash(id, name, arguments);

  @override
  String toString() => 'ToolCallRequest($name#$id, args: ${arguments.isEmpty ? '{}' : arguments})';
}

/// 一条对话消息。**请求与响应共用**（响应里 `tool_calls` 有值、`content` 可能为 null）。
@immutable
class ChatMessage {
  const ChatMessage({
    required this.role,
    this.content,
    this.toolCalls = const <ToolCallRequest>[],
    this.toolCallId,
    this.name,
  });

  const ChatMessage.system(String content) : this(role: MessageRole.system, content: content);

  const ChatMessage.user(String content) : this(role: MessageRole.user, content: content);

  /// 纯文本的 assistant 消息（不含工具调用）。
  const ChatMessage.assistant(String content) : this(role: MessageRole.assistant, content: content);

  /// 工具结果回填。`content` 是 `ToolResult` 序列化后的 JSON 字符串。
  const ChatMessage.toolResult({required this.toolCallId, required this.content})
      : role = MessageRole.tool,
        toolCalls = const <ToolCallRequest>[],
        name = null;

  factory ChatMessage.assistantWithTools(List<ToolCallRequest> calls, {String? content}) =>
      ChatMessage(role: MessageRole.assistant, content: content, toolCalls: calls);

  final MessageRole role;

  /// 文本内容。
  ///
  /// **可空是有意的**：带 `tool_calls` 的 assistant 消息在 OpenAI 协议里
  /// `content` 就是 `null`，不能写成空串 —— 部分服务商对空串会报 400。
  final String? content;

  final List<ToolCallRequest> toolCalls;

  /// `role == tool` 时必填，对应被应答的那次调用的 [ToolCallRequest.id]。
  final String? toolCallId;

  /// 可选的参与者名（多角色场景）。
  final String? name;

  bool get hasToolCalls => toolCalls.isNotEmpty;

  factory ChatMessage.fromJson(Map<String, dynamic> json) {
    final rawCalls = json['tool_calls'];
    return ChatMessage(
      role: MessageRole.fromWire(json['role']) ?? MessageRole.user,
      content: _readContent(json['content']),
      toolCalls: rawCalls is List
          ? <ToolCallRequest>[
              for (final call in rawCalls)
                if (JsonCoerce.asMap(call) case final map?) ToolCallRequest.fromJson(map),
            ]
          : const <ToolCallRequest>[],
      toolCallId: JsonCoerce.asString(json['tool_call_id']),
      name: JsonCoerce.asString(json['name']),
    );
  }

  /// 容忍「内容是多模态数组」的形态（`[{"type":"text","text":"..."}]`）。
  /// 本项目不发图片，但**回放历史会话**时可能读到别的客户端写下的消息。
  static String? _readContent(Object? value) {
    if (value is String) return value;
    if (value is List) {
      final parts = <String>[];
      for (final element in value) {
        final map = JsonCoerce.asMap(element);
        if (map == null) continue;
        final text = JsonCoerce.asString(map['text']);
        if (text != null) parts.add(text);
      }
      return parts.isEmpty ? null : parts.join();
    }
    return null;
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'role': role.wireName,
        if (content != null) 'content': content,
        if (hasToolCalls) 'tool_calls': <Map<String, dynamic>>[for (final c in toolCalls) c.toJson()],
        if (toolCallId != null) 'tool_call_id': toolCallId,
        if (name != null) 'name': name,
      };

  ChatMessage copyWith({
    MessageRole? role,
    Object? content = _unset,
    List<ToolCallRequest>? toolCalls,
    Object? toolCallId = _unset,
    Object? name = _unset,
  }) =>
      ChatMessage(
        role: role ?? this.role,
        content: identical(content, _unset) ? this.content : content as String?,
        toolCalls: toolCalls ?? this.toolCalls,
        toolCallId: identical(toolCallId, _unset) ? this.toolCallId : toolCallId as String?,
        name: identical(name, _unset) ? this.name : name as String?,
      );

  @override
  bool operator ==(Object other) =>
      other is ChatMessage &&
      other.role == role &&
      other.content == content &&
      other.toolCallId == toolCallId &&
      other.name == name &&
      _sameCalls(other.toolCalls);

  bool _sameCalls(List<ToolCallRequest> other) {
    if (other.length != toolCalls.length) return false;
    for (var i = 0; i < toolCalls.length; i++) {
      if (toolCalls[i] != other[i]) return false;
    }
    return true;
  }

  @override
  int get hashCode => Object.hash(role, content, toolCallId, name, Object.hashAll(toolCalls));

  @override
  String toString() => 'ChatMessage(${role.wireName}, '
      '${hasToolCalls ? '${toolCalls.length} 次工具调用' : '"${_preview(content)}"'})';

  static String _preview(String? text) {
    if (text == null) return '';
    final single = text.replaceAll('\n', ' ');
    return single.length <= 20 ? single : '${single.substring(0, 20)}…';
  }
}

const Object _unset = Object();

/// token 用量。
///
/// 字段名两种都要认：OpenAI 是 `prompt_tokens`/`completion_tokens`，
/// Anthropic 兼容层是 `input_tokens`/`output_tokens`。
@immutable
class TokenUsage {
  const TokenUsage({
    this.promptTokens = 0,
    this.completionTokens = 0,
    this.totalTokens = 0,
  });

  static const TokenUsage zero = TokenUsage();

  final int promptTokens;
  final int completionTokens;
  final int totalTokens;

  static TokenUsage? fromJson(Object? source) {
    final json = JsonCoerce.asMap(source);
    if (json == null) return null;
    final prompt = JsonCoerce.asIntOr(json['prompt_tokens'], JsonCoerce.asIntOr(json['input_tokens'], 0));
    final completion =
        JsonCoerce.asIntOr(json['completion_tokens'], JsonCoerce.asIntOr(json['output_tokens'], 0));
    return TokenUsage(
      promptTokens: prompt,
      completionTokens: completion,
      totalTokens: JsonCoerce.asIntOr(json['total_tokens'], prompt + completion),
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'prompt_tokens': promptTokens,
        'completion_tokens': completionTokens,
        'total_tokens': totalTokens,
      };

  TokenUsage operator +(TokenUsage other) => TokenUsage(
        promptTokens: promptTokens + other.promptTokens,
        completionTokens: completionTokens + other.completionTokens,
        totalTokens: totalTokens + other.totalTokens,
      );

  @override
  bool operator ==(Object other) =>
      other is TokenUsage &&
      other.promptTokens == promptTokens &&
      other.completionTokens == completionTokens &&
      other.totalTokens == totalTokens;

  @override
  int get hashCode => Object.hash(promptTokens, completionTokens, totalTokens);

  @override
  String toString() => 'TokenUsage(in: $promptTokens, out: $completionTokens, total: $totalTokens)';
}

/// 一次 chat completion 请求。
///
/// `toJson` **刻意只写有意义的字段**：`top_p = 0` 不发送（发送 0 等于把模型变哑）、
/// `tool_choice` 在 `tools` 为空时不发送（多数服务商会直接 400）。
@immutable
class ChatCompletionRequest {
  const ChatCompletionRequest({
    required this.model,
    required this.messages,
    this.tools = const <Map<String, dynamic>>[],
    this.toolChoice,
    this.temperature,
    this.maxTokens,
    this.topP,
    this.stream = false,
    this.extra = const <String, dynamic>{},
  });

  final String model;
  final List<ChatMessage> messages;

  /// 完整的 JSON Schema 数组（由 `ToolRegistry.schemasFor` 产出）。
  final List<Map<String, dynamic>> tools;

  /// `auto` / `none` / `required` / `{"type":"function","function":{"name":...}}`。
  final Object? toolChoice;

  final double? temperature;
  final int? maxTokens;

  /// `<= 0` 视为不发送。见 [LlmModel.defaultTopP]。
  final double? topP;

  final bool stream;

  /// 服务商特有字段的透传口（如 `thinking`、`enable_search`），不参与校验。
  final Map<String, dynamic> extra;

  bool get hasTools => tools.isNotEmpty;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'model': model,
        'messages': <Map<String, dynamic>>[for (final message in messages) message.toJson()],
        if (stream) 'stream': true,
        if (temperature != null) 'temperature': temperature,
        if (maxTokens != null) 'max_tokens': maxTokens,
        if (topP != null && topP! > 0) 'top_p': topP,
        if (hasTools) 'tools': tools,
        // 没有 tools 时下发 tool_choice 会被多数服务商判为非法请求。
        if (hasTools && toolChoice != null) 'tool_choice': toolChoice,
        ...extra,
      };

  /// `copyWith`。
  ///
  /// 数值字段用 `as num?` 而不是 `as double?`：Dart 里字面量 `0` 是 `int`，
  /// 而 `copyWith(topP: 0)` 是最自然的写法（语义就是「不发 top_p」）。
  /// 写成 `as double?` 会在运行时抛 `type 'int' is not a subtype of type 'double?'`——
  /// 这类错误只在真正跑到那一行时才炸，靠静态检查发现不了。
  ChatCompletionRequest copyWith({
    String? model,
    List<ChatMessage>? messages,
    List<Map<String, dynamic>>? tools,
    Object? toolChoice = _unset,
    Object? temperature = _unset,
    Object? maxTokens = _unset,
    Object? topP = _unset,
    bool? stream,
    Map<String, dynamic>? extra,
  }) =>
      ChatCompletionRequest(
        model: model ?? this.model,
        messages: messages ?? this.messages,
        tools: tools ?? this.tools,
        toolChoice: identical(toolChoice, _unset) ? this.toolChoice : toolChoice,
        temperature:
            identical(temperature, _unset) ? this.temperature : (temperature as num?)?.toDouble(),
        maxTokens: identical(maxTokens, _unset) ? this.maxTokens : (maxTokens as num?)?.toInt(),
        topP: identical(topP, _unset) ? this.topP : (topP as num?)?.toDouble(),
        stream: stream ?? this.stream,
        extra: extra ?? this.extra,
      );
}

/// 非流式响应。
@immutable
class ChatCompletionResponse {
  const ChatCompletionResponse({
    required this.message,
    this.id,
    this.model,
    this.finishReason,
    this.usage = TokenUsage.zero,
  });

  final ChatMessage message;
  final String? id;
  final String? model;

  /// `stop` / `tool_calls` / `length` / `content_filter`。
  final String? finishReason;

  final TokenUsage usage;

  bool get wantsToolCalls => message.hasToolCalls;

  /// 解析服务商响应。**返回 `Result` 而不是抛异常** —— 调用点在工具循环里，
  /// 它需要把「响应坏了」变成一次可回填的失败，而不是打断整条对话。
  static Result<ChatCompletionResponse> parse(Object? source) {
    var json = JsonCoerce.asMap(source);
    // 容忍「模型/服务商把 JSON 当字符串塞进来」。
    json ??= JsonCoerce.asMap(JsonCoerce.decode(source));
    if (json == null) {
      return const Result.err(
        LlmFailure('响应不是合法的 JSON 对象', kind: LlmFailureKind.malformedResponse),
      );
    }

    // 服务商把错误塞在 200 响应体里是常见做法（尤其是各家「兼容层」）。
    final error = JsonCoerce.asMap(json['error']);
    if (error != null) {
      return Result.err(
        LlmFailure(
          JsonCoerce.asStringOr(error['message'], '服务商返回了错误对象'),
          kind: LlmFailureKind.badRequest,
        ),
      );
    }

    final choices = json['choices'];
    if (choices is! List || choices.isEmpty) {
      return const Result.err(
        LlmFailure('响应缺少 choices', kind: LlmFailureKind.malformedResponse),
      );
    }
    final first = JsonCoerce.asMap(choices.first);
    final messageJson = JsonCoerce.asMap(first?['message']);
    if (messageJson == null) {
      return const Result.err(
        LlmFailure('响应缺少 choices[0].message', kind: LlmFailureKind.malformedResponse),
      );
    }

    return Result.ok(
      ChatCompletionResponse(
        message: ChatMessage.fromJson(messageJson),
        id: JsonCoerce.asString(json['id']),
        model: JsonCoerce.asString(json['model']),
        finishReason: JsonCoerce.asString(first?['finish_reason']),
        usage: TokenUsage.fromJson(json['usage']) ?? TokenUsage.zero,
      ),
    );
  }

  @override
  String toString() => 'ChatCompletionResponse($model, '
      '${wantsToolCalls ? '${message.toolCalls.length} 次工具调用' : '文本'}, '
      'finish: $finishReason, $usage)';
}

/// 流式事件。
///
/// 用 `sealed` 而不是「一个大对象 + 可空字段」：调用方必须**穷举**处理
/// 文本 / 工具调用 / 结束 / 错误四种情况，漏掉任何一种都能在编译期被发现。
sealed class StreamEvent {
  const StreamEvent();
}

/// 正文增量。
final class TextDelta extends StreamEvent {
  const TextDelta(this.text);

  final String text;

  @override
  bool operator ==(Object other) => other is TextDelta && other.text == text;

  @override
  int get hashCode => Object.hash(TextDelta, text);

  @override
  String toString() => 'TextDelta(${text.length} 字)';
}

/// 思维链增量（`reasoning_content`，DeepSeek-R1 / 各家用实现）。
///
/// **与正文分开是有意的**：思维链不该被读进对话历史（既占上下文又会被
/// 后续轮次当成 assistant 说过的话），但它对用户是「AI 正在想」的信号。
final class ReasoningDelta extends StreamEvent {
  const ReasoningDelta(this.text);

  final String text;

  @override
  bool operator ==(Object other) => other is ReasoningDelta && other.text == text;

  @override
  int get hashCode => Object.hash(ReasoningDelta, text);

  @override
  String toString() => 'ReasoningDelta(${text.length} 字)';
}

/// 工具调用增量。`index` 是分片键；`id`/`name` 通常只在首片出现。
final class ToolCallDelta extends StreamEvent {
  const ToolCallDelta({
    required this.index,
    this.id,
    this.nameDelta,
    this.argumentsDelta,
  });

  final int index;
  final String? id;
  final String? nameDelta;
  final String? argumentsDelta;

  @override
  bool operator ==(Object other) =>
      other is ToolCallDelta &&
      other.index == index &&
      other.id == id &&
      other.nameDelta == nameDelta &&
      other.argumentsDelta == argumentsDelta;

  @override
  int get hashCode => Object.hash(index, id, nameDelta, argumentsDelta);

  @override
  String toString() => 'ToolCallDelta(#$index, id: $id, name: $nameDelta, args: $argumentsDelta)';
}

/// 流正常结束。
final class StreamFinished extends StreamEvent {
  const StreamFinished({this.finishReason, this.usage = TokenUsage.zero});

  final String? finishReason;
  final TokenUsage usage;

  /// 本轮是否是「模型要调工具」。
  bool get wantsToolCalls => finishReason == 'tool_calls';

  @override
  bool operator ==(Object other) =>
      other is StreamFinished && other.finishReason == finishReason && other.usage == usage;

  @override
  int get hashCode => Object.hash(finishReason, usage);

  @override
  String toString() => 'StreamFinished($finishReason, $usage)';
}

/// 流中出现错误（网络中断、服务商错误对象、解析失败）。
///
/// 它**是流的一部分**而不是「抛出来的异常」：错误也要能被 UI 温和地展示，
/// 且已经收到的文字必须保留（「断网时提示超时，草稿不丢」）。
final class StreamError extends StreamEvent {
  const StreamError(this.failure);

  final AppFailure failure;

  @override
  bool operator ==(Object other) => other is StreamError && other.failure == failure;

  @override
  int get hashCode => Object.hash(StreamError, failure);

  @override
  String toString() => 'StreamError(${failure.message})';
}

/// 把按 `index` 分片的工具调用增量拼成完整调用。
///
/// ## 为什么必须按 index 聚合
///
/// 并行工具调用是**交错**下发的：`#0` 的参数拼到一半时可能插进来 `#1` 的首片。
/// 若「收到完整片段就解析」，会得到两个各自残缺的调用。因此只在
/// [build] 时（流结束时）把各 `index` 的缓冲合并成最终字符串再解析。
class ToolCallAccumulator {
  final Map<int, _PartialToolCall> _partials = <int, _PartialToolCall>{};

  bool get isEmpty => _partials.isEmpty;

  int get length => _partials.length;

  /// 合并一片增量。
  ///
  /// [index] 为 null 时（部分服务商在首片之后省略该字段）走 [_inferSlot] 归位，
  /// 否则同一通调用会被拆成两条互不完整的记录。
  void merge({int? index, String? id, String? name, String? argumentsDelta}) {
    final key = index ?? _inferSlot(id);
    final partial = _partials.putIfAbsent(key, () => _PartialToolCall(index: key));
    if (id != null && id.isNotEmpty) partial.id = id;
    if (name != null && name.isNotEmpty) partial.nameBuffer.write(name);
    if (argumentsDelta != null && argumentsDelta.isNotEmpty) {
      partial.argumentsBuffer.write(argumentsDelta);
    }
  }

  /// 没有 `index` 时的归位规则（三条，按优先级）：
  /// 1. 带了已知 id → 落到那个 id 的槽位（续片）
  /// 2. 带了新 id → 新开一个槽位（新调用）
  /// 3. id 也没有 → **视作「当前（编号最大）那次调用」的续片**
  ///
  /// 第 3 条是关键：OpenAI 兼容层里 `{index:0,id:"call_x"}` 之后紧跟
  /// `{function:{arguments:"..."}}` 是常见形态，若按「新调用」处理，
  /// 参数会被切到另一个槽位，最终拼出两个都缺参数的调用。
  int _inferSlot(String? id) {
    if (id != null && id.isNotEmpty) {
      for (final entry in _partials.entries) {
        if (entry.value.id == id) return entry.key;
      }
      return _nextFreeKey();
    }
    if (_partials.isEmpty) return 0;
    return _partials.keys.reduce((a, b) => a > b ? a : b);
  }

  int _nextFreeKey() {
    var key = 0;
    while (_partials.containsKey(key)) {
      key += 1;
    }
    return key;
  }

  /// 产出完整调用列表（按 index 升序 —— 与模型下发的顺序一致）。
  List<ToolCallRequest> build() {
    final keys = _partials.keys.toList()..sort();
    return <ToolCallRequest>[
      for (final key in keys)
        if (_partials[key] case final partial?)
          ToolCallRequest(
            id: partial.id ?? '',
            name: partial.nameBuffer.toString(),
            arguments: partial.argumentsBuffer.toString(),
          ),
    ];
  }

  void clear() => _partials.clear();
}

class _PartialToolCall {
  _PartialToolCall({required this.index});

  final int index;
  String? id;
  final StringBuffer nameBuffer = StringBuffer();
  final StringBuffer argumentsBuffer = StringBuffer();
}
