import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/protocol/waveform_models.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/json_coerce.dart';
import '../../../providers/ai_waveforms.dart';
import '../../../providers/device_link_providers.dart';
import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_feedback.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../shared/widgets/reveal_on_mount.dart';
import 'widgets/live_output_bar.dart';
import 'widgets/tool_call_card.dart';
import 'widgets/waveform_preview_card.dart';
import '../data/chat_session.dart';
import '../domain/chat_message.dart';
import '../providers/chat_providers.dart';

/// 对话页（P4：流式对话，先不接工具）。
///
/// ## 布局为什么用 `ListView(reverse: true)`
///
/// 聊天列表的锚点在**底部**：新消息追加后视口必须停在最新一条，
/// 而「正序列表 + 手动滚到底」在键盘弹出、流式追加两种场景下都要自己算偏移。
/// 倒序列表把第 0 项钉在底部，追加消息时自动停在最新 —— 这是 Flutter 官方
/// 聊天示例同款做法，也是本项目唯一用 reverse 的地方。
///
/// ## 「停止」与「发送」是同一个按钮
///
/// 流式期间发送会被控制器静默忽略（`send()` 的守卫），把按钮换成「停止」
/// 既表明状态又给了唯一有意义的操作 —— 比禁用按钮少一种「点了没反应」。
class ChatPage extends ConsumerStatefulWidget {
  const ChatPage({super.key});

  @override
  ConsumerState<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends ConsumerState<ChatPage> {
  final TextEditingController _input = TextEditingController();
  final FocusNode _inputFocus = FocusNode();
  bool _confirmDialogOpen = false;

  @override
  void dispose() {
    _input.dispose();
    _inputFocus.dispose();
    super.dispose();
  }

  Future<void> _send() async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    _inputFocus.requestFocus();
    await ref.read(chatMessagesProvider.notifier).send(text);
  }

  /// AI 强度下发的二次确认弹窗（confirmOver / confirmAll 策略）。
  ///
  /// 用 `ref.listen` 而不是在 build 里 if：请求是**事件**（一次弹一个），
  /// 不是持续状态 —— build 里弹窗会在重建时重复触发。
  void _showConfirmDialog(ChatConfirmRequest request) {
    if (_confirmDialogOpen) return;
    _confirmDialogOpen = true;
    showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) => AlertDialog(
        title: const Text('允许调整通道强度？', style: TextStyle(fontSize: 16)),
        content: Text(
          '角色策略要求强度下发前先经你确认。\n工具：${request.toolName}',
          style: const TextStyle(fontSize: 13, height: 1.6),
        ),
        actions: <Widget>[
          TextButton(
            onPressed: () {
              Navigator.of(dialogContext).pop();
              ref.read(chatConfirmRequestProvider.notifier).complete(false);
            },
            child: const Text('拒绝', style: TextStyle(fontSize: 13)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(backgroundColor: AppColors.info),
            onPressed: () {
              Navigator.of(dialogContext).pop();
              ref.read(chatConfirmRequestProvider.notifier).complete(true);
            },
            child: const Text('允许本次', style: TextStyle(fontSize: 13)),
          ),
        ],
      ),
    ).whenComplete(() => _confirmDialogOpen = false);
  }

  Future<void> _newSession() async {
    final role = ref.read(activeRoleProvider);
    await ref
        .read(chatSessionsProvider.notifier)
        .startNew(role?.id ?? '');
    if (!mounted) return;
    AppFeedback.show(context, '已开始新会话', tone: FeedbackTone.info);
  }

  Future<void> _openSessions() async {
    await showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => const _SessionSheet(),
    );
  }

  @override
  Widget build(BuildContext context) {
    final messagesAsync = ref.watch(chatMessagesProvider);
    final streaming = ref.watch(chatStreamingProvider);
    final model = ref.watch(activeModelProvider);
    final role = ref.watch(activeRoleProvider);
    final connected = ref.watch(deviceLinkProvider.select((s) => s.isConnected));

    // AI 强度下发的二次确认弹窗。
    ref.listen<ChatConfirmRequest?>(chatConfirmRequestProvider, (previous, next) {
      if (next != null) _showConfirmDialog(next);
    });

    return AppScaffold(
      title: '对话',
      actions: <Widget>[
        IconButton(
          tooltip: '新会话',
          icon: const Icon(Icons.add_comment_outlined),
          onPressed: _newSession,
        ),
        IconButton(
          tooltip: '历史会话',
          icon: const Icon(Icons.history),
          onPressed: _openSessions,
        ),
      ],
      body: Column(
        children: <Widget>[
          // 实时输出条放最顶：它是「设备此刻在做什么」的即时反馈，
          // 属于「看」的内容，和消息列表同层；放输入框上方会和操作控件抢注意力，
          // 也会在键盘弹起时被挤到视野外。
          const LiveOutputBar(),
          if (model == null)
            const _NoModelBanner()
          else
            _ModelStatusLine(
              modelLabel: model.label,
              roleLabel: role?.displayName,
            ),
          Expanded(
            child: messagesAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => EmptyState(
                icon: Icons.error_outline,
                title: '会话加载失败',
                description: '$error',
              ),
              data: (messages) => messages.isEmpty
                  ? EmptyState(
                      icon: Icons.chat_bubble_outline,
                      title: role?.greeting ?? '开始对话吧',
                      description: model == null
                          ? '配置好服务商与模型后即可对话'
                          : '当前角色：${role?.displayName ?? "（无角色）"}',
                    )
                  : _MessageList(messages: messages),
            ),
          ),
          // 悬浮急停：只在设备连接时出现。它是反向安全操作，
          // **永远不弹确认**（与设备页的一键急停同一条原则）。
          if (connected)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
              child: Align(
                alignment: Alignment.centerRight,
                child: _EmergencyStopButton(
                  onStop: () => ref.read(emergencyStopActionProvider)(),
                ),
              ),
            ),
          _InputBar(
            controller: _input,
            focusNode: _inputFocus,
            enabled: model != null,
            streaming: streaming,
            onSend: _send,
            onStop: () => ref.read(chatMessagesProvider.notifier).stop(),
          ),
        ],
      ),
    );
  }
}

/// 悬浮急停按钮。
///
/// 刻意做成**不显眼的常驻小按钮**而不是大红 FAB：它必须在任何时刻可达，
/// 但正常使用中 99% 的时间用不到 —— 过度的视觉存在感会让「这东西危险」
/// 的暗示变成焦虑。点击零确认、全宽触达（整个按钮都是热区）。
class _EmergencyStopButton extends StatelessWidget {
  const _EmergencyStopButton({required this.onStop});

  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    return Material(
      color: AppColors.dangerFill,
      shape: StadiumBorder(
        side: BorderSide(color: AppColors.danger.withValues(alpha: 0.5)),
      ),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onStop,
        child: const Padding(
          padding: EdgeInsets.symmetric(horizontal: 14, vertical: 7),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(Icons.stop, size: 15, color: AppColors.danger),
              SizedBox(width: 5),
              Text(
                '紧急停止',
                style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600, color: AppColors.danger),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- 顶部状态

/// 未配置模型时的引导横幅。
class _NoModelBanner extends StatelessWidget {
  const _NoModelBanner();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 0),
      child: SectionCard(
        dense: true,
        tone: SectionTone.warn,
        title: '还没有可用的模型',
        trailing: TextButton(
          onPressed: () => context.go(RoutePaths.setupWizard),
          child: const Text('一键配置', style: TextStyle(fontSize: 13)),
        ),
        children: <Widget>[
          const Text(
            '用 3 步向导选一家服务商、粘贴密钥，拉模型与设为当前都由应用自动完成。',
            style: TextStyle(fontSize: 12, height: 1.6, color: AppColors.neutral),
          ),
        ],
      ),
    );
  }
}

/// 模型 / 角色的常驻一行状态。
///
/// 只收字符串：类型来自 wiring 层的转接 import，跨 feature 命名
/// `ChatRole` / `LlmModel` 会让人误以为这里依赖了 settings 的领域模型。
class _ModelStatusLine extends StatelessWidget {
  const _ModelStatusLine({required this.modelLabel, required this.roleLabel});

  final String modelLabel;
  final String? roleLabel;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
      child: Row(
        children: <Widget>[
          const Icon(Icons.memory_outlined, size: 14, color: AppColors.neutral),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              '$modelLabel · ${roleLabel ?? "（无角色）"}',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(fontSize: 12, color: AppColors.neutral),
            ),
          ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- 消息列表

class _MessageList extends ConsumerWidget {
  const _MessageList({required this.messages});

  final List<ChatMessage> messages;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 工具应答（role:"tool"）不单独成气泡：内容解析后合并进触发它的
    // assistant 气泡里的工具 chip —— 原始 JSON 直接上屏可读性极差。
    final toolResults = <String, Map<String, dynamic>>{};
    for (final message in messages) {
      final content = message.content;
      if (message.role == ChatMessageRole.tool &&
          message.toolCallId != null &&
          content != null) {
        final decoded = JsonCoerce.decode(content);
        if (decoded is Map<String, dynamic>) toolResults[message.toolCallId!] = decoded;
      }
    }
    final displayMessages = <ChatMessage>[
      for (final message in messages)
        if (message.role != ChatMessageRole.tool) message,
    ];
    // AI 生成波形注册表（会话级内存）：气泡预览卡按 waveformId 找回 pattern。
    final aiWaveforms = ref.watch(aiWaveformsProvider);

    // reverse 列表：第 0 项在最底部（最新）。
    return ListView.builder(
      reverse: true,
      padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      itemCount: displayMessages.length,
      itemBuilder: (context, index) {
        final message = displayMessages[displayMessages.length - 1 - index];
        // 新消息淡入。key 用 message.id：reverse 列表按位置复用 item 时，
        // 旧消息的 State 保持稳定，滚回来不会把入场动画重播一遍。
        return RevealOnMount(
          key: ValueKey<String>('bubble-${message.id}'),
          duration: AppMotion.quick,
          offsetY: 0,
          child: _MessageBubble(
            message: message,
            toolResults: toolResults,
            aiWaveforms: aiWaveforms,
          ),
        );
      },
    );
  }
}

class _MessageBubble extends StatelessWidget {
  const _MessageBubble({
    required this.message,
    required this.toolResults,
    required this.aiWaveforms,
  });

  final ChatMessage message;

  /// toolCallId → 工具结果 JSON（由 [_MessageList] 预解析）。
  final Map<String, Map<String, dynamic>> toolResults;

  /// waveformId → AI 生成的波形（本会话内生成过的才在）。
  final Map<String, WavePattern> aiWaveforms;

  @override
  Widget build(BuildContext context) {
    final isUser = message.role == ChatMessageRole.user;
    final text = message.content ?? '';
    final waiting = message.status == ChatMessageStatus.streaming && text.isEmpty;

    return RepaintBoundary(
      child: Align(
        alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
        child: Container(
          margin: const EdgeInsets.symmetric(vertical: 4),
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          constraints: const BoxConstraints(maxWidth: 320),
          decoration: BoxDecoration(
            color: isUser ? AppColors.infoFill : AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: isUser ? Colors.transparent : AppColors.border,
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (final call in message.toolCalls)
                ToolCallCard(
                  toolName: call.name,
                  state: toolResults[call.id] == null
                      ? ToolCallCardState.pending
                      : (toolResults[call.id]!['ok'] == true
                          ? ToolCallCardState.ok
                          : ToolCallCardState.fail),
                  summary: toolResults[call.id]?['name'] as String?,
                  detail: toolResults[call.id]?['message'] as String?,
                ),
              // 波形预览卡：play_waveform 结果带 waveformId、且 pattern 仍在
              // 会话注册表（内存态）时渲染。未连接设备生成的波形也能预览/保存。
              for (final call in message.toolCalls)
                if (toolResults[call.id]?['waveformId'] case final String waveformId)
                  if (aiWaveforms[waveformId] case final WavePattern pattern)
                    WaveformPreviewCard(pattern: pattern),
              if (waiting)
                const Text('…', style: TextStyle(fontSize: 14, color: AppColors.neutral))
              else if (text.isNotEmpty)
                SelectableText(
                  text,
                  style: const TextStyle(fontSize: 14, height: 1.5),
                ),
              if (message.status == ChatMessageStatus.failed && message.errorText != null)
                Padding(
                  padding: const EdgeInsets.only(top: 4),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      const Icon(Icons.error_outline, size: 14, color: AppColors.danger),
                      const SizedBox(width: 4),
                      Flexible(
                        child: Text(
                          message.errorText!,
                          style: const TextStyle(fontSize: 12, color: AppColors.danger),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}


// ---------------------------------------------------------------- 输入栏

class _InputBar extends StatelessWidget {
  const _InputBar({
    required this.controller,
    required this.focusNode,
    required this.enabled,
    required this.streaming,
    required this.onSend,
    required this.onStop,
  });

  final TextEditingController controller;
  final FocusNode focusNode;
  final bool enabled;
  final bool streaming;
  final VoidCallback onSend;
  final VoidCallback onStop;

  @override
  Widget build(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 12, 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.end,
          children: <Widget>[
            Expanded(
              child: TextField(
                controller: controller,
                focusNode: focusNode,
                enabled: enabled,
                minLines: 1,
                maxLines: 4,
                textInputAction: TextInputAction.send,
                onSubmitted: (_) => onSend(),
                decoration: const InputDecoration(
                  hintText: '说点什么…',
                  isDense: true,
                  contentPadding: EdgeInsets.symmetric(horizontal: 12, vertical: 10),
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(width: 8),
            IconButton.filled(
              // 流式期间是「停止」，其余时候是「发送」。
              onPressed: enabled ? (streaming ? onStop : onSend) : null,
              icon: Icon(streaming ? Icons.stop : Icons.send, size: 20),
              tooltip: streaming ? '停止生成' : '发送',
            ),
          ],
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------- 会话抽屉

/// 历史会话底部弹层。
class _SessionSheet extends ConsumerWidget {
  const _SessionSheet();

  /// 本地化时间展示走最朴素的拼接：为这一处引入 `intl` 日期格式化
  /// 不值（P6 接 i18n 时统一换成 `DateFormat`）。
  static String _shortDate(DateTime time) {
    final hh = time.hour.toString().padLeft(2, '0');
    final mm = time.minute.toString().padLeft(2, '0');
    return '${time.month}/${time.day} $hh:$mm';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sessionsAsync = ref.watch(chatSessionsProvider);
    final activeId = ref.watch(activeSessionIdProvider);

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: <Widget>[
                const Text('历史会话', style: TextStyle(fontSize: 15, fontWeight: FontWeight.w600)),
                TextButton.icon(
                  onPressed: () => Navigator.of(context).pop(),
                  icon: const Icon(Icons.close, size: 16),
                  label: const Text('关闭', style: TextStyle(fontSize: 13)),
                ),
              ],
            ),
            const SizedBox(height: 8),
            Flexible(
              child: sessionsAsync.when(
                loading: () => const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: CircularProgressIndicator(),
                  ),
                ),
                error: (error, _) => Text(
                  '会话列表加载失败：$error',
                  style: const TextStyle(fontSize: 13, color: AppColors.danger),
                ),
                data: (sessions) {
                  if (sessions.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.all(24),
                      child: Text('还没有会话', style: TextStyle(fontSize: 13, color: AppColors.neutral)),
                    );
                  }
                  return ListView.builder(
                    shrinkWrap: true,
                    itemCount: sessions.length,
                    itemBuilder: (context, index) {
                      final meta = sessions[index];
                      return ListTile(
                        dense: true,
                        leading: Icon(
                          meta.id == activeId ? Icons.chat : Icons.chat_bubble_outline,
                          size: 18,
                          color: meta.id == activeId ? AppColors.info : AppColors.neutral,
                        ),
                        title: Text(meta.title, maxLines: 1, overflow: TextOverflow.ellipsis),
                        subtitle: Text(
                          '${_shortDate(meta.updatedAt)} · ${meta.messageCount} 条',
                          style: const TextStyle(fontSize: 11, color: AppColors.neutral),
                        ),
                        trailing: IconButton(
                          icon: const Icon(Icons.delete_outline, size: 18),
                          onPressed: () => _remove(context, ref, meta),
                        ),
                        onTap: () => _open(context, ref, meta),
                      );
                    },
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _open(BuildContext context, WidgetRef ref, ChatSessionMeta meta) async {
    ref.read(activeSessionIdProvider.notifier).select(meta.id);
    ref.invalidate(chatMessagesProvider);
    if (context.mounted) Navigator.of(context).pop();
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, ChatSessionMeta meta) async {
    final ok = await ConfirmDialog.show(
      context,
      title: '删除会话？',
      message: '「${meta.title}」及其全部消息将被删除，不可恢复。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!ok) return;
    if (!context.mounted) return;
    await ref.read(chatSessionsProvider.notifier).removeSession(meta.id);
    if (!context.mounted) return;
    AppFeedback.show(context, '会话已删除', tone: FeedbackTone.info);
  }
}
