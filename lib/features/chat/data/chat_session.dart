import 'package:meta/meta.dart';

import '../../../core/utils/json_coerce.dart';
import '../domain/chat_message.dart';

/// 会话列表用的**元数据**。
///
/// 与 [ChatSession] 分开：列表页只需要标题/时间/条数（几十条会话的索引
/// 常驻 prefs），正文（全部消息）按 id 惰性从 [JsonFileStore] 读。
/// 把两者混成一个对象的后果是「打开会话列表 = 读全部正文」。
@immutable
class ChatSessionMeta {
  const ChatSessionMeta({
    required this.id,
    required this.title,
    required this.roleId,
    required this.updatedAt,
    required this.messageCount,
  });

  final String id;
  final String title;
  final String roleId;
  final DateTime updatedAt;
  final int messageCount;

  ChatSessionMeta copyWith({
    String? title,
    String? roleId,
    DateTime? updatedAt,
    int? messageCount,
  }) =>
      ChatSessionMeta(
        id: id,
        title: title ?? this.title,
        roleId: roleId ?? this.roleId,
        updatedAt: updatedAt ?? this.updatedAt,
        messageCount: messageCount ?? this.messageCount,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'roleId': roleId,
        'updatedAt': updatedAt.toIso8601String(),
        'messageCount': messageCount,
      };

  /// 缺 id 的条目返回 null（上层丢弃）。
  static ChatSessionMeta? fromJson(Object? raw) {
    final map = JsonCoerce.asMap(raw);
    if (map == null) return null;
    final id = JsonCoerce.asString(map['id']);
    if (id == null) return null;
    return ChatSessionMeta(
      id: id,
      title: JsonCoerce.asStringOr(map['title'], '（未命名会话）'),
      roleId: JsonCoerce.asStringOr(map['roleId'], ''),
      updatedAt:
          JsonCoerce.asDateTime(map['updatedAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      messageCount: JsonCoerce.asIntOr(map['messageCount'], 0),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is ChatSessionMeta &&
      other.id == id &&
      other.title == title &&
      other.roleId == roleId &&
      other.updatedAt == updatedAt &&
      other.messageCount == messageCount;

  @override
  int get hashCode => Object.hash(id, title, roleId, updatedAt, messageCount);
}

/// 一个完整会话（正文）。
///
/// ## 持久化形状
///
/// 正文整体一个 JSON 文件（`sessions/<id>.json`），索引存 prefs ——
/// 两者的分工与理由见 `core/storage/json_file_store.dart` 头部说明。
@immutable
class ChatSession {
  const ChatSession({
    required this.id,
    required this.title,
    required this.roleId,
    required this.createdAt,
    required this.updatedAt,
    this.messages = const <ChatMessage>[],
  });

  final String id;
  final String title;
  final String roleId;
  final DateTime createdAt;
  final DateTime updatedAt;
  final List<ChatMessage> messages;

  /// 会话标题规则（docs/03 §9）：首条用户消息前 16 字。
  ///
  /// 没有用户消息（空会话 / 只有系统消息）时保持原标题。
  static String deriveTitle(List<ChatMessage> messages) {
    for (final message in messages) {
      if (message.role == ChatMessageRole.user) {
        final text = (message.content ?? '').trim();
        if (text.isEmpty) continue;
        return text.length <= 16 ? text : '${text.substring(0, 16)}…';
      }
    }
    return '';
  }

  ChatSessionMeta get meta => ChatSessionMeta(
        id: id,
        title: title,
        roleId: roleId,
        updatedAt: updatedAt,
        messageCount: messages.length,
      );

  ChatSession copyWith({
    String? title,
    String? roleId,
    DateTime? createdAt,
    DateTime? updatedAt,
    List<ChatMessage>? messages,
  }) =>
      ChatSession(
        id: id,
        title: title ?? this.title,
        roleId: roleId ?? this.roleId,
        createdAt: createdAt ?? this.createdAt,
        updatedAt: updatedAt ?? this.updatedAt,
        messages: messages ?? this.messages,
      );

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'title': title,
        'roleId': roleId,
        'createdAt': createdAt.toIso8601String(),
        'updatedAt': updatedAt.toIso8601String(),
        'messages': <Map<String, dynamic>>[
          for (final message in messages) message.toJson(),
        ],
      };

  /// 正文损坏（解析失败 / id 缺失）返回 null：调用方按「会话不存在」处理，
  /// 而不是拿一个半空对象盖掉用户数据。索引里的元数据仍然保留，
  /// 用户可以看到这条会话坏了（打开为空态），数据不会被静默吞掉。
  static ChatSession? fromJson(Object? raw) {
    final map = JsonCoerce.asMap(raw);
    if (map == null) return null;
    final id = JsonCoerce.asString(map['id']);
    if (id == null) return null;
    final messages = <ChatMessage>[];
    final rawMessages = map['messages'];
    if (rawMessages is List) {
      for (final raw_ in rawMessages) {
        if (ChatMessage.fromJson(raw_) case final message?) messages.add(message);
      }
    }
    return ChatSession(
      id: id,
      title: JsonCoerce.asStringOr(map['title'], '（未命名会话）'),
      roleId: JsonCoerce.asStringOr(map['roleId'], ''),
      createdAt:
          JsonCoerce.asDateTime(map['createdAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      updatedAt:
          JsonCoerce.asDateTime(map['updatedAt']) ?? DateTime.fromMillisecondsSinceEpoch(0),
      messages: messages,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ChatSession) return false;
    if (other.messages.length != messages.length) return false;
    for (var i = 0; i < messages.length; i++) {
      if (other.messages[i] != messages[i]) return false;
    }
    return other.id == id &&
        other.title == title &&
        other.roleId == roleId &&
        other.createdAt == createdAt &&
        other.updatedAt == updatedAt;
  }

  @override
  int get hashCode => Object.hash(id, title, roleId, createdAt, updatedAt);
}
