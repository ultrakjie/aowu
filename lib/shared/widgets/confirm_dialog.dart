import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';

/// 二次确认对话框。复用点 7 处（删除角色/模型/服务商、断开设备、清空会话、
/// 手动应用设备软上限、覆盖已有波形）。
///
/// ## 什么时候该弹，什么时候不该
///
/// 本项目的确认原则是**只对「不可逆或影响设备物理输出」的操作弹窗**：
/// - 断开设备 ✅（会中断当前输出）
/// - 写入手动软上限 ✅（写入即生效、无返回值，写错要重连才能确认）
/// - **急停 ❌** —— 它是反向操作（立刻降下来），确认框只会延误
/// - **AI 下发强度 ❌** —— 上限配置一次即生效，逐次确认会让对话不可用（F9 决策）
class ConfirmDialog {
  const ConfirmDialog._();

  static Future<bool> show(
    BuildContext context, {
    required String title,
    required String message,
    String confirmLabel = '确认',
    String cancelLabel = '取消',
    bool destructive = false,
    List<String> details = const <String>[],
  }) async {
    final result = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title, style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(message, style: const TextStyle(fontSize: 13, height: 1.6)),
            if (details.isNotEmpty) ...[
              const SizedBox(height: 12),
              for (final line in details)
                Padding(
                  padding: const EdgeInsets.symmetric(vertical: 2),
                  child: Text(
                    '· $line',
                    style: const TextStyle(
                      fontSize: 12,
                      height: 1.6,
                      color: AppColors.neutral,
                      fontFamily: AppColors.mono,
                    ),
                  ),
                ),
            ],
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: Text(cancelLabel, style: const TextStyle(fontSize: 13)),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: destructive ? AppColors.danger : AppColors.gold,
              foregroundColor: destructive ? AppColors.textPrimary : AppColors.ink,
              minimumSize: const Size(64, 36),
            ),
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: Text(confirmLabel, style: const TextStyle(fontSize: 13)),
          ),
        ],
      ),
    );
    // 用户点击遮罩关闭 → null，按「取消」处理。
    return result ?? false;
  }
}
