import 'package:meta/meta.dart';

import '../../../core/utils/json_coerce.dart';

/// 消息角色。与 OpenAI 兼容 API 的 `role` 字段一一对应。
enum ChatMessageRole {
  system('system'),
  user('user'),
  assistant('assistant'),
  tool('tool');

  const ChatMessageRole(this.wireName);

  /// 发给 API 时用的字符串。
  final String wireName;

  static ChatMessageRole? fromWire(String? name) {
    for (final role in values) {
      if (role.wireName == name) return role;
    }
    return null;
  }
}

/// 消息的展示/生命周期状态。
enum ChatMessageStatus {
  /// 流式生成中（content 逐字追加）。
  streaming('streaming'),

  /// 完成（或历史消息载入后的默认态）。
  done('done'),

  /// 失败（[ChatMessage.errorText] 说明原因）。
  failed('failed');

  const ChatMessageStatus(this.wireName);

  final String wireName;

  static ChatMessageStatus fromWire(String? name) {
    for (final status in values) {
      if (status.wireName == name) return status;
    }
    return ChatMessageStatus.done;
  }
}

/// 一条工具调用请求（assistant 消息里的 `tool_calls` 数组项）。
///
/// [argumentsJson] 保持**原始 JSON 字符串**而不是解析后的 Map：
/// 回传给 API 的 `tool_calls.arguments` 本来就是字符串，解析再序列化
/// 反而有精度与顺序风险。真正分发参数时（P5 的工具循环）才按需 decode。
@immutable
class ChatToolCall {
  const ChatToolCall({
    required this.id,
    required this.name,
    required this.argumentsJson,
  });

  /// API 生成的调用 id（`call_xxx`），tool 消息靠它配对。
  final String id;

  /// 工具名（如 `play_waveform`）。
  final String name;

  /// 参数的原始 JSON 字符串。
  final String argumentsJson;

  ChatToolCall copyWith({String? id, String? name, String? argumentsJson}) =>
      ChatToolCall(
        id: id ?? this.id,
        name: name ?? this.name,
        argumentsJson: argumentsJson ?? this.argumentsJson,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'argumentsJson': argumentsJson,
      };

  /// 字段缺失的条目直接丢弃（返回 null）—— 一条坏工具调用不该拖垮整条消息。
  static ChatToolCall? fromJson(Object? raw) {
    final map = JsonCoerce.asMap(raw);
    if (map == null) return null;
    final id = JsonCoerce.asString(map['id']);
    final name = JsonCoerce.asString(map['name']);
    final args = JsonCoerce.asString(map['argumentsJson']) ?? '{}';
    if (id == null || name == null) return null;
    return ChatToolCall(id: id, name: name, argumentsJson: args);
  }

  @override
  bool operator ==(Object other) =>
      other is ChatToolCall &&
      other.id == id &&
      other.name == name &&
      other.argumentsJson == argumentsJson;

  @override
  int get hashCode => Object.hash(id, name, argumentsJson);
}

/// 一条对话消息。
///
/// ## 流式期间的 `==` 语义
///
/// content 会被流式逐字追加，因此本对象在流式期间高频变化。它实现了
/// 值相等（Riverpod 3.x 靠 `==` 过滤通知），但**禁止**在上层做
/// 「内容没变就不发通知」的优化 —— 只要 token 落定就产出新对象，
/// 让相等判断只处理「真的没变」的情况（见 docs/03 §9 的说明）。
@immutable
class ChatMessage {
  const ChatMessage({
    required this.id,
    required this.role,
    this.content,
    this.toolCalls = const <ChatToolCall>[],
    this.toolCallId,
    this.status = ChatMessageStatus.done,
    this.errorText,
    this.waveformId,
    this.createdAt,
  });

  final String id;
  final ChatMessageRole role;

  /// 文本内容。system/user 消息必有；assistant 流式期间从 null 逐渐增长；
  /// tool 消息没有 content（结果放在未来的 ToolCallRecord 里）。
  final String? content;

  /// assistant 消息携带的工具调用请求（P4 阶段恒为空，P5 接入工具循环）。
  final List<ChatToolCall> toolCalls;

  /// tool 消息携带：对应哪个工具调用 id。
  final String? toolCallId;

  final ChatMessageStatus status;

  /// [ChatMessageStatus.failed] 时的人类可读原因。
  final String? errorText;

  /// 该条回复生成的波形 id（气泡内嵌 WaveformCard，P3 的波形库直接按 id 取）。
  final String? waveformId;

  final DateTime? createdAt;

  /// 快速构造用户消息（输入栏发送路径）。
  factory ChatMessage.user({required String id, required String text}) =>
      ChatMessage(
        id: id,
        role: ChatMessageRole.user,
        content: text,
        status: ChatMessageStatus.done,
        createdAt: DateTime.now(),
      );

  ChatMessage copyWith({
    String? id,
    ChatMessageRole? role,
    Object? content = _unset,
    List<ChatToolCall>? toolCalls,
    Object? toolCallId = _unset,
    ChatMessageStatus? status,
    Object? errorText = _unset,
    Object? waveformId = _unset,
    DateTime? createdAt,
  }) =>
      ChatMessage(
        id: id ?? this.id,
        role: role ?? this.role,
        // content / errorText / waveformId 允许显式清空（传 null）：
        // 流式失败时要把半截内容与错误并存，waveformId 在重新生成时要移除。
        content: identical(content, _unset) ? this.content : content as String?,
        toolCalls: toolCalls ?? this.toolCalls,
        toolCallId:
            identical(toolCallId, _unset) ? this.toolCallId : toolCallId as String?,
        status: status ?? this.status,
        errorText:
            identical(errorText, _unset) ? this.errorText : errorText as String?,
        waveformId:
            identical(waveformId, _unset) ? this.waveformId : waveformId as String?,
        createdAt: createdAt ?? this.createdAt,
      );

  static const Object _unset = Object();

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'role': role.wireName,
        if (content != null) 'content': content,
        if (toolCalls.isNotEmpty)
          'toolCalls': <Map<String, dynamic>>[
            for (final call in toolCalls) call.toJson(),
          ],
        if (toolCallId != null) 'toolCallId': toolCallId,
        if (status != ChatMessageStatus.done) 'status': status.wireName,
        if (errorText != null) 'errorText': errorText,
        if (waveformId != null) 'waveformId': waveformId,
        if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
      };

  /// 逐字段兜底；缺 id 的行返回 null（上层丢弃并记日志）。
  static ChatMessage? fromJson(Object? raw) {
    final map = JsonCoerce.asMap(raw);
    if (map == null) return null;
    final id = JsonCoerce.asString(map['id']);
    final role = ChatMessageRole.fromWire(JsonCoerce.asString(map['role']));
    if (id == null || role == null) return null;
    final rawCalls = map['toolCalls'];
    return ChatMessage(
      id: id,
      role: role,
      content: JsonCoerce.asString(map['content']),
      toolCalls: <ChatToolCall>[
        if (rawCalls is List)
          for (final raw_ in rawCalls) ?ChatToolCall.fromJson(raw_),
      ],
      toolCallId: JsonCoerce.asString(map['toolCallId']),
      status: ChatMessageStatus.fromWire(JsonCoerce.asString(map['status'])),
      errorText: JsonCoerce.asString(map['errorText']),
      waveformId: JsonCoerce.asString(map['waveformId']),
      createdAt: JsonCoerce.asDateTime(map['createdAt']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ChatMessage &&
        other.id == id &&
        other.role == role &&
        other.content == content &&
        _listEquals(other.toolCalls, toolCalls) &&
        other.toolCallId == toolCallId &&
        other.status == status &&
        other.errorText == errorText &&
        other.waveformId == waveformId &&
        other.createdAt == createdAt;
  }

  @override
  int get hashCode => Object.hash(id, role, content, toolCallId, status,
      errorText, waveformId, createdAt, Object.hashAllUnordered(toolCalls));

  static bool _listEquals(List<ChatToolCall> a, List<ChatToolCall> b) {
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
