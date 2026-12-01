import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ble/safety_config.dart';
import '../../../core/llm/chat_completion.dart' as llm;
import '../../../core/llm/llm_model.dart';
import '../../../core/llm/llm_provider.dart';
import '../../../core/llm/tool_names.dart';
import '../../../core/logging/log_entry.dart';
import '../../../core/utils/id_generator.dart';
import '../../../core/utils/json_coerce.dart';
import '../../../providers/app_providers.dart';
import '../../../providers/device_link_providers.dart';
import '../../../providers/llm_providers.dart';
import '../../../providers/tool_ports.dart';
import '../data/chat_session.dart';
import '../data/chat_session_repository.dart';
import '../domain/chat_message.dart';
import '../domain/chat_tool_loop.dart';
import '../domain/system_prompt.dart';

/// 对话层状态。
///
/// ## 分工
///
/// - [chatSessionsProvider]：会话**列表**（元数据，常驻内存）。
/// - [chatMessagesProvider]：**当前会话**的消息流式发送与展示。
/// - [activeSessionIdProvider]：当前会话 id（持久化，复用 wiring 层的
///   `ActiveSelectionController`）。
///
/// ## 为什么消息控制器不 watch 会话 id
///
/// 流式回复是一个几十秒的 `await for` 循环，期间任何 `state` 赋值都发生在
/// 「属于上一轮 build 的闭包」里。若 `build()` 里 `watch(activeSessionIdProvider)`，
/// 用户中途切换会话会立刻 invalidate 控制器 —— 旧闭包再赋值就是
/// 「往已失效的 notifier 写状态」。所以会话切换走显式的
/// `ref.invalidate(chatMessagesProvider)`，并且在 `build()` 开头先取消在途流。

// ==================================================================
// 当前会话 id（持久化）
// ==================================================================

class ActiveSessionController extends ActiveSelectionController {
  @override
  String get prefsKey => 'chat.activeSessionId';
}

final activeSessionIdProvider =
    NotifierProvider<ActiveSessionController, String?>(
  ActiveSessionController.new,
  retry: (_, _) => null,
);

// ==================================================================
// 会话列表
// ==================================================================

class ChatSessionsController extends AsyncNotifier<List<ChatSessionMeta>> {
  @override
  Future<List<ChatSessionMeta>> build() async {
    final repo = ref.read(chatSessionRepositoryProvider);
    // 同步回调喂状态（理由见 CrudLocalRepository 头部：流事件过微任务，
    // 「保存完立刻读」会拿到旧值）。回调里只读局部变量 ——
    // ref.read 出现在生命周期回调里会直接抛（Riverpod 3.x 红线）。
    repo.onChanged = (items) {
      if (ref.mounted) state = AsyncData(items);
    };
    ref.onDispose(() => repo.onChanged = null);
    return repo.index();
  }

  /// 新建会话并设为当前。**立即落盘**：用户点了「新建」，
  /// 列表里就该有它，且 [chatMessagesProvider] load 时正文必须存在。
  Future<ChatSession> startNew(String roleId) async {
    final repo = ref.read(chatSessionRepositoryProvider);
    final session = repo.create(roleId: roleId);
    await repo.save(session);
    ref.read(activeSessionIdProvider.notifier).select(session.id);
    ref.invalidate(chatMessagesProvider);
    return session;
  }

  Future<void> removeSession(String id) async {
    final repo = ref.read(chatSessionRepositoryProvider);
    final wasActive = ref.read(activeSessionIdProvider) == id;
    await repo.remove(id);
    if (wasActive) {
      ref.read(activeSessionIdProvider.notifier).select(null);
      ref.invalidate(chatMessagesProvider);
    }
  }
}

final chatSessionsProvider =
    AsyncNotifierProvider<ChatSessionsController, List<ChatSessionMeta>>(
  ChatSessionsController.new,
  retry: (_, _) => null,
);

// ==================================================================
// 当前会话的消息（流式发送）
// ==================================================================

class ChatMessagesController extends AsyncNotifier<List<ChatMessage>> {
  ChatSessionRepository get _repo => ref.read(chatSessionRepositoryProvider);

  CancelToken? _cancelToken;

  /// 当前会话正文（标题 / 角色绑定）。build 时加载，send 时增量更新。
  ChatSession? _session;

  bool get isStreaming => _cancelToken != null;

  @override
  Future<List<ChatMessage>> build() async {
    // 切会话 = 上一次的流必须死。cancel 是幂等的，没有在途流时是空操作。
    _cancelToken?.cancel();
    _cancelToken = null;

    final logger = ref.read(appLoggerProvider);
    final savedId = ref.read(activeSessionIdProvider);
    if (savedId == null) {
      _session = null;
      return const <ChatMessage>[];
    }
    final body = await ref.read(chatSessionRepositoryProvider).load(savedId);
    if (body == null) {
      // 正文缺失（索引与正文对不上 / 文件损坏）。不清索引（让用户看到
      // 「这条会话坏了」比静默吞掉诚实），但消息区从空开始 ——
      // 首次发送时会新开一个会话，不会写坏旧文件。
      logger.warn(LogTags.chat, '会话正文缺失或损坏：$savedId');
      _session = null;
      return const <ChatMessage>[];
    }
    _session = body;
    return body.messages;
  }

  /// 发送一条用户消息并驱动完整的多轮工具循环。
  ///
  /// UI 呈现方式：末尾永远挂一个 **streaming 占位**（驱动「停止」按钮），
  /// 中间产物（assistant(tool_calls) / tool 应答）按协议顺序插到占位之前。
  Future<void> send(String text) async {
    final trimmed = text.trim();
    if (trimmed.isEmpty || _cancelToken != null) return;

    final model = ref.read(activeModelProvider);
    if (model == null) return; // UI 在此状态下根本不显示输入框
    final provider = _providerOf(model);
    if (provider == null) return;

    final role = ref.read(activeRoleProvider);
    final device = ref.read(chatDeviceStateProvider);

    // 会话不存在（首次对话）→ 现建并落盘。
    var session = _session;
    if (session == null) {
      session = _repo.create(roleId: role?.id ?? '');
      _session = session;
      await _repo.save(session);
      ref.read(activeSessionIdProvider.notifier).select(session.id);
    }

    // 工具白名单（协议模式）：模型声明支持 + 角色授权 + 已注册的工具名。
    // 降级模式（模型不支持原生 tools）下 allowedTools 恒为空集 ——
    // 请求不带 tools，改走 JSON 约定的文本协议。
    final allowedTools = <String>{
      if (model.supportsTools && role != null)
        for (final name in role.effectiveTools)
          if (ToolNames.isKnown(name)) name,
    };
    // 降级模式：角色有工具可给，但模型不支持原生 tools。
    final degraded =
        !model.supportsTools && role != null && role.effectiveTools.isNotEmpty;

    final systemPrompt = buildSystemPrompt(
      rolePrompt: role?.systemPrompt ?? '',
      connected: device.connected,
      battery: device.batteryLevel,
      strengthA: device.strengthA,
      strengthB: device.strengthB,
      softLimitA: device.softLimitA,
      softLimitB: device.softLimitB,
      userCapA: device.userCapA,
      userCapB: device.userCapB,
      playingWaveform: device.playingWaveform,
    );

    final current = state.value ?? const <ChatMessage>[];
    final userMessage =
        ChatMessage.user(id: IdGenerator.prefixed('msg'), text: trimmed);
    final baseMessages = <llm.ChatMessage>[
      llm.ChatMessage.system(
        degraded ? '$systemPrompt\n\n${ChatToolLoop.degradedInstruction}' : systemPrompt,
      ),
      for (final message in current) ..._toWire(message),
      llm.ChatMessage.user(trimmed),
    ];

    // ---------- transcript 管理：末尾永远挂一个 streaming 占位 ----------
    final transcript = <ChatMessage>[...current, userMessage];
    var placeholderId = IdGenerator.prefixed('msg');
    var buffer = StringBuffer();

    ChatMessage makePlaceholder() => ChatMessage(
          id: placeholderId,
          role: ChatMessageRole.assistant,
          content: '',
          status: ChatMessageStatus.streaming,
          createdAt: DateTime.now(),
        );

    void pushState() {
      if (!ref.mounted) return;
      state = AsyncData(List<ChatMessage>.of(transcript));
    }

    transcript.add(makePlaceholder());
    pushState();

    _cancelToken = CancelToken();
    final loop = ChatToolLoop();
    await loop.run(
      baseMessages: baseMessages,
      model: model,
      provider: provider,
      client: ref.read(llmClientProvider),
      registry: ref.read(toolRegistryProvider),
      toolContext: ref.read(toolContextProvider),
      allowedTools: allowedTools,
      shouldConfirm: _shouldConfirmStrength,
      confirmRequest: _requestConfirm,
      onTextDelta: (delta) {
        buffer.write(delta);
        _patchMessage(placeholderId, content: buffer.toString());
      },
      onAssistantWithToolCalls: (calls) {
        // 当前占位「转正」为 assistant(tool_calls)（含流式期间已输出的文字），
        // 再挂一个新的占位给下一轮。转正与占位交替，顺序即协议顺序。
        final index = transcript.indexWhere((m) => m.id == placeholderId);
        if (index >= 0) {
          final existing = transcript[index];
          transcript[index] = ChatMessage(
            id: existing.id,
            role: ChatMessageRole.assistant,
            content: buffer.isEmpty ? null : buffer.toString(),
            toolCalls: <ChatToolCall>[
              for (final call in calls)
                ChatToolCall(
                  id: call.id,
                  name: call.name,
                  argumentsJson: call.arguments,
                ),
            ],
            status: ChatMessageStatus.done,
            createdAt: existing.createdAt,
          );
        }
        buffer = StringBuffer();
        placeholderId = IdGenerator.prefixed('msg');
        transcript.add(makePlaceholder());
        pushState();
      },
      onToolResult: (toolCallId, result) {
        // 工具应答插在占位**之前**：协议顺序 = 展示顺序。
        transcript.insert(
          transcript.length - 1,
          ChatMessage(
            id: IdGenerator.prefixed('msg'),
            role: ChatMessageRole.tool,
            toolCallId: toolCallId,
            content: JsonCoerce.encode(result.toJson()),
            status: ChatMessageStatus.done,
            createdAt: DateTime.now(),
          ),
        );
        pushState();
      },
      onFinalText: (finalText) {
        if (finalText.isNotEmpty) {
          _patchMessage(placeholderId, content: finalText);
        }
        _patchMessage(placeholderId, status: ChatMessageStatus.done);
      },
      cancelToken: _cancelToken,
    );
    _cancelToken = null;

    // 取消 / 流静默中断：收口仍处 streaming 的占位（保留已收到的文字）。
    // ⚠️ 从 state 读而不是本地 transcript：所有 patch（含 onFinalText）
    // 都落在 state 上，本地副本在流式轮里是滞后的。
    final finalMessages = state.value ?? const <ChatMessage>[];
    final stillStreaming = finalMessages.any(
      (message) => message.status == ChatMessageStatus.streaming,
    );
    if (stillStreaming) _patchMessage(placeholderId, status: ChatMessageStatus.done);

    // 「文本形式的工具调用」检测（docs/03 §8 降级矩阵的诚实版本）：
    // 模型没走协议、把工具调用当正文输出 —— 明确告诉用户换模型，
    // 比把 `<tool_call>` 标签当普通文字渲染出来强。
    for (final message in finalMessages) {
      final content = message.content;
      if (message.role == ChatMessageRole.assistant &&
          content != null &&
          content.contains('<tool_call>')) {
        _patchMessage(
          message.id,
          status: ChatMessageStatus.failed,
          errorText: '该模型以文本形式输出工具调用，未按 Function Calling 协议返回。'
              '请更换支持工具调用的模型，或确认服务商与模型参数。',
        );
        break;
      }
    }

    if (!ref.mounted) return; // 控制器已被销毁（切页/关流），不再落盘
    await _persist();
  }

  /// 用户点「停止」。取消会让流**静默结束**（不发 StreamError），
  /// 已收到的文字保留、状态落为 done。
  Future<void> stop() async {
    final token = _cancelToken;
    if (token == null) return;
    token.cancel();
    // 流结束后 send() 自己会收尾（状态 + 落盘），这里不抢。
  }

  // ---------------------------------------------------------------- 内部

  /// 强度下发是否需要用户确认（docs/03 §6「二次确认」）。
  ///
  /// 策略解析：角色的 strengthPolicy 覆盖全局（inherit = 跟随全局）。
  /// 出厂默认 auto 永不触发；confirmOver 比较目标值与阈值；
  /// confirmAll 全部确认。**降低强度是安全方向，永远不确认** ——
  /// 弹窗只会延误把强度降下来的动作。
  bool _shouldConfirmStrength(String toolName, Map<String, dynamic> args) {
    if (toolName != ToolNames.setStrength) return false;
    final safety = ref.read(safetyConfigProvider);
    final role = ref.read(activeRoleProvider);
    final policy =
        (role?.strengthPolicy ?? AiStrengthPolicy.inherit).resolve(safety.aiPolicy);
    if (!policy.requiresConfirmation) return false;

    final value = (args['value'] as num?)?.toInt() ?? 0;
    final mode = args['mode'] as String? ?? 'set';
    final channel = args['channel'] as String? ?? 'both';
    if (mode == 'decrease') return false;

    final device = ref.read(chatDeviceStateProvider);
    final target = mode == 'set'
        ? value
        : value + (channel == 'b' ? device.strengthB : device.strengthA);
    if (policy == AiStrengthPolicy.confirmAll) return true;
    return target > safety.confirmThreshold; // confirmOver
  }

  /// 弹确认框并等待用户决策。决策结果通过 [chatConfirmRequestProvider]
  /// 的状态回流 —— 控制器不持有 BuildContext，弹窗是 UI 层的事。
  Future<bool> _requestConfirm(llm.ToolCallRequest call) async {
    final completer = Completer<bool>();
    ref.read(chatConfirmRequestProvider.notifier).raise(
          ChatConfirmRequest(toolName: call.name, completer: completer),
        );
    final allowed = await completer.future;
    return allowed;
  }

  /// 领域消息 → 协议消息。
  ///
  /// ⚠️ **协议红线**：`assistant(tool_calls)` 与其后的 `role:"tool"` 应答
  /// 必须成对回传，拆散任意一半都会被多数服务商 400。因此：
  /// - 带 tool_calls 的 assistant **永远**回传（哪怕它被标成失败）；
  /// - tool 消息永远回传；
  /// - 只有「失败的纯文本 assistant」被跳过（把「请求失败：...」发回给
  ///   模型没有意义，还会污染上下文）。
  List<llm.ChatMessage> _toWire(ChatMessage message) {
    switch (message.role) {
      case ChatMessageRole.assistant:
        if (message.toolCalls.isNotEmpty) {
          return <llm.ChatMessage>[
            llm.ChatMessage.assistantWithTools(
              <llm.ToolCallRequest>[
                for (final call in message.toolCalls)
                  llm.ToolCallRequest(
                    id: call.id,
                    name: call.name,
                    arguments: call.argumentsJson,
                  ),
              ],
              content: message.content,
            ),
          ];
        }
        final content = message.content;
        if (message.status == ChatMessageStatus.failed ||
            content == null ||
            content.isEmpty) {
          return const <llm.ChatMessage>[];
        }
        return <llm.ChatMessage>[llm.ChatMessage.assistant(content)];
      case ChatMessageRole.tool:
        final content = message.content;
        if (message.toolCallId == null || content == null) {
          return const <llm.ChatMessage>[];
        }
        return <llm.ChatMessage>[
          llm.ChatMessage.toolResult(toolCallId: message.toolCallId!, content: content),
        ];
      case ChatMessageRole.user:
        final content = message.content;
        if (content == null || content.isEmpty) return const <llm.ChatMessage>[];
        return <llm.ChatMessage>[llm.ChatMessage.user(content)];
      case ChatMessageRole.system:
        final content = message.content;
        if (content == null || content.isEmpty) return const <llm.ChatMessage>[];
        return <llm.ChatMessage>[llm.ChatMessage.system(content)];
    }
  }

  LlmProvider? _providerOf(LlmModel model) {
    final providers = ref.read(llmProvidersProvider).value ?? const [];
    for (final provider in providers) {
      if (provider.id == model.providerId) return provider;
    }
    return null;
  }

  void _patchMessage(
    String id, {
    String? content,
    ChatMessageStatus? status,
    String? errorText,
  }) {
    final messages = state.value;
    if (messages == null) return;
    // ⚠️ 逐字段条件赋值，而不是一次性 copyWith：
    // `copyWith` 的可空字段带哨兵语义，显式传 null 会**清空**该字段 ——
    // 每次 TextDelta 都把 status/errorText 重置掉是实打实的 bug。
    ChatMessage patch(ChatMessage message) {
      var next = message;
      if (content != null) next = next.copyWith(content: content);
      if (status != null) next = next.copyWith(status: status);
      if (errorText != null) next = next.copyWith(errorText: errorText);
      return next;
    }

    state = AsyncData(<ChatMessage>[
      for (final message in messages)
        if (message.id == id) patch(message) else message,
    ]);
  }

  Future<void> _persist() async {
    final session = _session;
    final messages = state.value;
    if (session == null || messages == null) return;
    final updated =
        session.copyWith(messages: messages, updatedAt: DateTime.now());
    _session = updated;
    final result = await _repo.save(updated);
    result.fold(
      (failure) => ref
          .read(appLoggerProvider)
          .warn(LogTags.chat, '会话保存失败：${failure.message}'),
      (_) {},
    );
  }
}

final chatMessagesProvider =
    AsyncNotifierProvider<ChatMessagesController, List<ChatMessage>>(
  ChatMessagesController.new,
  retry: (_, _) => null,
);

/// 是否正在流式生成（驱动输入框的「发送 ↔ 停止」切换）。
final chatStreamingProvider = Provider<bool>((ref) {
  final messages = ref.watch(chatMessagesProvider).value ?? const <ChatMessage>[];
  return messages.any((message) => message.status == ChatMessageStatus.streaming);
});

// ==================================================================
// 工具执行的用户确认（AI 强度策略 confirmOver / confirmAll）
// ==================================================================

/// 一次待确认的强度下发。
class ChatConfirmRequest {
  const ChatConfirmRequest({required this.toolName, required this.completer});

  final String toolName;

  /// UI 完成后调用，true = 允许执行。
  final Completer<bool> completer;
}

class ChatConfirmController extends Notifier<ChatConfirmRequest?> {
  @override
  ChatConfirmRequest? build() => null;

  /// 弹出确认请求。
  void raise(ChatConfirmRequest request) {
    // 已有未决请求时直接拒绝新的（同一时刻只有一条在等）。
    state?.completer.complete(false);
    state = request;
  }

  /// 用户完成决策。
  void complete(bool allowed) {
    state?.completer.complete(allowed);
    state = null;
  }
}

final chatConfirmRequestProvider =
    NotifierProvider<ChatConfirmController, ChatConfirmRequest?>(
  ChatConfirmController.new,
  retry: (_, _) => null,
);
