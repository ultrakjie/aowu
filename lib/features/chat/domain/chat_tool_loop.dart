import 'dart:async';

import 'package:dio/dio.dart';

import '../../../../core/llm/chat_completion.dart' as llm;
import '../../../../core/llm/llm_client.dart';
import '../../../../core/llm/llm_model.dart';
import '../../../../core/llm/llm_provider.dart';
import '../../../../core/llm/tool_names.dart';
import '../../../../core/llm/tool_registry.dart';
import '../../../../core/utils/json_coerce.dart';
import 'chat_message.dart';

/// 多轮工具调用循环（docs/03 §6）。
///
/// ## 流程（协议模式，`model.supportsTools == true`）
///
/// ```
/// round 0: 流式请求（用户尽早看到字）→ 若模型返回 tool_calls
/// round 1..n: 非流式请求 → 同样检查 tool_calls
/// 每轮：追加 assistant(tool_calls) → 逐个执行 → 追加 role:"tool" 应答 → 继续
/// 出口：某轮不再要求工具 → 最终文本；或达到 maxRounds → 注入
///       system 提示后做最后一次非流式请求
/// ```
///
/// ## 降级模式（`supportsTools == false`，docs/03 §6 / §8）
///
/// 请求**不带 tools**；system 里要求模型「需要调工具时只输出一个 JSON
/// 代码块」。循环从正文里提取 `{"tool":..., "args":{...}}`，走同一套
/// 白名单 + SafetyGuard 执行，然后把结果以 user 消息喂回去让模型继续。
/// 显示层与协议模式完全一致（都是 assistant(tool_calls) + tool 消息）。
///
/// ## 协议红线
///
/// `assistant(tool_calls)` 与其 `role:"tool"` 应答**必须成对出现**（回传
/// 历史时绝不能拆散），否则多数服务商直接 400。因此 [onAssistantWithToolCalls]
/// 与 [onToolResult] 的回调顺序就是消息的追加顺序，控制器不得重排。
///
/// ## 副作用串行化
///
/// docs/03 §6 要求「并行执行、副作用工具串行化」。本实现取其保守子集：
/// **全部串行**。并行只读工具是延迟优化（一次 status 查询 < 100ms），
/// 而串行让「强度与波形竞争」「同一波形两次抢占」这类时序问题在结构上
/// 不存在 —— 换来的是不需要互斥锁，也就不存在锁泄漏。
class ChatToolLoop {
  static const int maxRounds = 6;
  static const Duration toolTimeout = Duration(seconds: 20);

  /// 降级模式注入 system 的约定说明（拼在基础模板之后）。
  static const String degradedInstruction =
      '## 工具调用约定（当前模型不支持原生工具调用）\n'
      '当你需要执行工具时，**只输出一个 JSON 代码块**，格式如下，不要输出其它内容：\n'
      '```json\n{"tool":"工具名","args":{...参数...}}\n```\n'
      '系统会执行它并把结果发回给你，之后你再正常回复用户。不要编造执行结果。';

  /// 执行完整的多轮交换。
  ///
  /// [baseMessages] 是「system + 历史 + 本次用户消息」；首轮为流式，
  /// 后续轮次非流式。UI 更新全部通过回调：
  /// - [onTextDelta]：首轮正文增量（控制器拼进 streaming 占位）；
  /// - [onAssistantWithToolCalls]：模型要求调工具（控制器追加一条带
  ///   [ChatToolCall] 的 assistant 消息）；
  /// - [onToolResult]：某个工具调用完成（控制器追加对应的 tool 消息）；
  /// - [onFinalText]：某一轮产出纯文本回复（非流式整段到达）。
  /// - [confirmRequest] / [shouldConfirm]：强度下发的二次确认
  ///   （仅当用户把 aiPolicy 调严为 confirmOver / confirmAll 时生效，
  ///   出厂默认 auto 不会触发）。
  ///
  /// 返回最终展示给用户的纯文本；被取消时返回 null（静默结束）。
  Future<String?> run({
    required List<llm.ChatMessage> baseMessages,
    required LlmModel model,
    required LlmProvider provider,
    required LlmClient client,
    required ToolRegistry registry,
    required ToolContext toolContext,
    required Set<String> allowedTools,
    required void Function(String delta) onTextDelta,
    required void Function(List<llm.ToolCallRequest> calls) onAssistantWithToolCalls,
    required void Function(String toolCallId, ToolResult result) onToolResult,
    required void Function(String text) onFinalText,
    Future<bool> Function(llm.ToolCallRequest call)? confirmRequest,
    bool Function(String toolName, Map<String, dynamic> args)? shouldConfirm,
    CancelToken? cancelToken,
  }) async {
    final useProtocol = model.supportsTools;
    var messages = List<llm.ChatMessage>.of(baseMessages);
    var degradedSeq = 0;

    for (var round = 0; round <= maxRounds; round++) {
      final isFinalRound = round == maxRounds;
      if (isFinalRound) {
        // 达到轮次上限：塞一条 system 指令强制收尾，本轮之后循环必然退出；
        // 且不再携带 tools（防止模型继续调用）。
        messages = <llm.ChatMessage>[
          ...messages,
          const llm.ChatMessage.system('已达工具调用上限，请不要再调用工具，直接给出结论。'),
        ];
      }
      final tools = useProtocol && !isFinalRound
          ? registry.schemasFor(allowedTools)
          : const <Map<String, dynamic>>[];

      // ---------------------------------------------------------- 请求
      final List<llm.ToolCallRequest> calls;
      String? text;
      if (round == 0 && !isFinalRound) {
        // 首轮永远流式（带不带 tools 都流式）—— 用户尽早看到字。
        final outcome = await _streamRound(
          messages: messages,
          model: model,
          provider: provider,
          client: client,
          tools: tools,
          onTextDelta: onTextDelta,
          cancelToken: cancelToken,
        );
        calls = outcome.$1;
        text = outcome.$2;
      } else {
        final response = await client.complete(
          llm.ChatCompletionRequest(
            model: model.modelName,
            messages: messages,
            tools: tools,
            toolChoice: tools.isEmpty ? null : 'auto',
            temperature: model.temperature,
            maxTokens: model.maxTokens,
            topP: model.topP,
          ),
          provider: provider,
          cancelToken: cancelToken,
        );
        final failure = response.failureOrNull;
        if (failure != null) {
          onFinalText('请求失败：${failure.message}');
          return '请求失败：${failure.message}';
        }
        final value = response.requireValue;
        calls = value.message.toolCalls;
        text = value.message.content;
      }

      // ------------------------------------------------- 降级模式分支
      if (!useProtocol) {
        final finalText = text ?? '';
        final extracted = _extractDegradedCall(finalText);
        if (extracted == null) {
          if (finalText.isNotEmpty) onFinalText(finalText);
          return finalText;
        }
        final call = llm.ToolCallRequest(
          id: 'degraded_$degradedSeq',
          name: extracted.$1,
          arguments: JsonCoerce.encode(extracted.$2),
        );
        degradedSeq += 1;
        onAssistantWithToolCalls(<llm.ToolCallRequest>[call]);
        // 原文（含 JSON 代码块）必须回传，模型才知道自己「说过」什么。
        messages = <llm.ChatMessage>[
          ...messages,
          llm.ChatMessage.assistant(finalText),
        ];
        final result = await _execute(
          call,
          registry,
          toolContext,
          allowedTools,
          confirmRequest: confirmRequest,
          shouldConfirm: shouldConfirm,
        );
        onToolResult(call.id, result);
        messages = <llm.ChatMessage>[
          ...messages,
          llm.ChatMessage.user(
            '工具执行结果：${JsonCoerce.encode(result.toJson())}\n'
            '请基于以上结果继续回复用户。',
          ),
        ];
        continue;
      }

      // ------------------------------------------------- 协议模式分支
      if (calls.isEmpty) {
        final finalText = text ?? '';
        if (finalText.isNotEmpty) onFinalText(finalText);
        return finalText;
      }

      // ---------------------------------- 追加 assistant(tool_calls) 原样
      onAssistantWithToolCalls(calls);
      messages = <llm.ChatMessage>[
        ...messages,
        llm.ChatMessage.assistantWithTools(calls, content: text),
      ];

      // ---------------------------------------------------------- 执行
      for (final call in calls) {
        // 用户点了停止：清空剩余工具队列，直接退出（取消是最高优先级）。
        if (cancelToken?.isCancelled ?? false) return null;

        final result = await _execute(
          call,
          registry,
          toolContext,
          allowedTools,
          confirmRequest: confirmRequest,
          shouldConfirm: shouldConfirm,
        );
        onToolResult(call.id, result);
        messages = <llm.ChatMessage>[
          ...messages,
          llm.ChatMessage.toolResult(
            toolCallId: call.id,
            content: JsonCoerce.encode(result.toJson()),
          ),
        ];
      }
    }
    // maxRounds 之后还能走到这里说明最后一轮仍在要求工具（极端情况）。
    return null;
  }

  /// 首轮流式轮：正文增量即时上报，工具调用增量按 index 聚合。
  Future<(List<llm.ToolCallRequest>, String?)> _streamRound({
    required List<llm.ChatMessage> messages,
    required LlmModel model,
    required LlmProvider provider,
    required LlmClient client,
    required List<Map<String, dynamic>> tools,
    required void Function(String delta) onTextDelta,
    CancelToken? cancelToken,
  }) async {
    final buffer = StringBuffer();
    final accumulator = llm.ToolCallAccumulator();

    await for (final event in client.stream(
      llm.ChatCompletionRequest(
        model: model.modelName,
        messages: messages,
        tools: tools,
        toolChoice: tools.isEmpty ? null : 'auto',
        temperature: model.temperature,
        maxTokens: model.maxTokens,
        topP: model.topP,
      ),
      provider: provider,
      cancelToken: cancelToken,
    )) {
      switch (event) {
        case llm.TextDelta(:final text):
          buffer.write(text);
          onTextDelta(text);
        case llm.ReasoningDelta():
          break;
        case llm.ToolCallDelta(
            :final index,
            :final id,
            :final nameDelta,
            :final argumentsDelta,
          ):
          accumulator.merge(
            index: index,
            id: id,
            name: nameDelta,
            argumentsDelta: argumentsDelta,
          );
        case llm.StreamFinished():
          // finish_reason 不参与分支：accumulator 是否为空就是
          // 「模型要不要调工具」的判据（比字符串比较更可靠）。
          break;
        case llm.StreamError(:final failure):
          // 流式阶段的错误按「无工具调用 + 错误文本」处理：
          // 已收到的文字保留（草稿不丢），由调用方决定如何展示。
          return (const <llm.ToolCallRequest>[], '请求失败：${failure.message}');
      }
    }

    final calls = accumulator.build();
    return (calls, buffer.toString());
  }

  /// 执行单个工具调用：args 解码失败 / 用户拒绝 / 超时都在这里收敛为
  /// 可回填的失败。
  Future<ToolResult> _execute(
    llm.ToolCallRequest call,
    ToolRegistry registry,
    ToolContext ctx,
    Set<String> allowedTools, {
    Future<bool> Function(llm.ToolCallRequest call)? confirmRequest,
    bool Function(String toolName, Map<String, dynamic> args)? shouldConfirm,
  }) async {
    final args = call.decodedArguments;
    if (args == null) {
      return ToolResult.fail(
        'invalid_json',
        '工具参数不是合法的 JSON',
        hint: 'arguments 原文：${call.arguments} —— 请修正 JSON 后重试',
      );
    }
    // 强度下发的二次确认（confirmOver / confirmAll 策略，由控制器判断）。
    if (call.name == ToolNames.setStrength &&
        shouldConfirm != null &&
        shouldConfirm(call.name, args) &&
        confirmRequest != null) {
      final allowed = await confirmRequest(call);
      if (!allowed) {
        return ToolResult.fail(
          'user_declined',
          '用户拒绝了本次强度调整',
          hint: '请尊重用户的决定，询问用户希望如何继续',
        );
      }
    }
    try {
      return await registry
          .dispatch(call.name, args, ctx, allowed: allowedTools)
          .timeout(toolTimeout);
    } on TimeoutException {
      return ToolResult.fail('timeout', '工具执行超时');
    }
  }

  /// 降级模式：从正文提取 `{"tool":...,"args":{...}}`。
  ///
  /// 优先取 ```json 围栏块；没有围栏时退而求其次找第一个平衡的大括号对象
  /// （模型偶尔忘写围栏）。都失败返回 null —— 当普通文本处理。
  (String, Map<String, dynamic>)? _extractDegradedCall(String text) {
    if (text.trim().isEmpty) return null;
    String? candidate;
    final fenced = RegExp(r'```(?:json)?\s*(\{[\s\S]*?\})\s*```').firstMatch(text);
    if (fenced != null) {
      candidate = fenced.group(1);
    } else {
      final start = text.indexOf('{');
      final end = text.lastIndexOf('}');
      if (start >= 0 && end > start) candidate = text.substring(start, end + 1);
    }
    if (candidate == null) return null;
    final decoded = JsonCoerce.asMap(JsonCoerce.decode(candidate));
    if (decoded == null) return null;
    final tool = JsonCoerce.asString(decoded['tool']);
    if (tool == null || tool.isEmpty) return null;
    final args = JsonCoerce.asMap(decoded['args']) ?? const <String, dynamic>{};
    return (tool, args);
  }
}
