import 'package:flutter/material.dart';

import '../../../../core/theme/app_theme.dart';

/// 工具调用卡片（docs/04 W 表 · 对话气泡内嵌）。
///
/// ## 三态
///
/// - [ToolCallCardState.pending]：工具正在执行（循环里的同步执行瞬间，
///   降级模式的 20s 超时窗口内可见）；
/// - [ToolCallCardState.ok]：执行成功，[summary] 显示结果摘要
///   （如波形名、「已下发」）；
/// - [ToolCallCardState.fail]：执行失败，[detail] 显示失败原因
///   （来自 `ToolFail.message`）。
///
/// ## 为什么不做动画
///
/// 工具执行在多轮循环里是**串行**的，一条卡片从 pending 到终态通常
/// 不到 100ms —— 动画还没播完状态就变了。静默切换反而是对的。
enum ToolCallCardState { pending, ok, fail }

class ToolCallCard extends StatelessWidget {
  const ToolCallCard({
    super.key,
    required this.toolName,
    required this.state,
    this.summary,
    this.detail,
    this.maxWidth = 300,
  });

  final String toolName;
  final ToolCallCardState state;

  /// 成功时的一行摘要（波形名 / 「已下发」等）。
  final String? summary;

  /// 失败时的原因（对用户可见，不展示原始 JSON）。
  final String? detail;

  final double maxWidth;

  @override
  Widget build(BuildContext context) {
    final (Color color, IconData icon) = switch (state) {
      ToolCallCardState.pending => (AppColors.neutral, Icons.hourglass_top),
      ToolCallCardState.ok => (AppColors.success, Icons.build_outlined),
      ToolCallCardState.fail => (AppColors.danger, Icons.error_outline),
    };
    final line = state == ToolCallCardState.fail
        ? (detail ?? '失败')
        : (summary == null || summary!.isEmpty ? '完成' : summary!);

    return RepaintBoundary(
      child: Align(
        alignment: Alignment.centerLeft,
        child: Container(
          constraints: BoxConstraints(maxWidth: maxWidth),
          margin: const EdgeInsets.only(bottom: 4),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: AppColors.neutralFill,
            borderRadius: BorderRadius.circular(8),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Icon(icon, size: 13, color: color),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  '$toolName · $line',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 11, color: color),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
