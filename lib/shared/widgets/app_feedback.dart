import 'package:flutter/material.dart';

import '../../core/error/result.dart';
import '../../core/theme/app_theme.dart';

/// 提示语义。与 `AppColors` 的语义色一一对应。
enum FeedbackTone {
  info(AppColors.info),
  success(AppColors.success),
  warn(AppColors.warn),
  danger(AppColors.danger);

  const FeedbackTone(this.color);

  final Color color;
}

/// 轻提示统一出口。复用点 ≥12（设置模块的每个写操作、对话页的错误回填）。
///
/// ## 为什么必须统一（而不是各处自己 `showSnackBar`）
///
/// 本应用所有写操作都返回 `Result`，而 `AppFailure.message` **已经是面向用户的
/// 中文描述**（「内置角色不可删除，可以「复制」出一个自己的版本再改」）。
/// 各页面自己写提示时最常犯两个错：
///
/// 1. **忘了提示** —— 写失败后界面毫无变化，用户以为按钮坏了；
/// 2. **把不该给用户看的东西抛出去** —— `ERR:` 前缀、异常 `toString()`、
///    甚至整段堆栈。
///
/// 收敛到一处之后，「失败必提示、提示必是人话」就成了结构上的事实。
/// 另外 [reportResult] 让「成功也给一句」变得零成本 —— 否则用户看到列表
/// 数字变了却不知道刚才是成功还是失败。
abstract final class AppFeedback {
  /// 报告一次写操作的结果。
  ///
  /// [successMessage] 为 null 时成功静默（用于「界面本身已经能看出成功」的操作，
  /// 例如开关翻转、列表项增删）。
  static void reportResult<T>(
    BuildContext context,
    Result<T> result, {
    String? successMessage,
  }) {
    final failure = result.failureOrNull;
    if (failure != null) {
      show(context, failure.message, tone: FeedbackTone.danger);
      return;
    }
    if (successMessage != null) {
      show(context, successMessage, tone: FeedbackTone.success);
    }
  }

  /// 通用提示。
  ///
  /// ⚠️ 用 `maybeOf` 而不是 `of`：后者在没有 `ScaffoldMessenger` 的上下文里
  /// （widget 测试里直接 `pumpWidget` 一个卡片、或对话框自身的 builder 上下文）
  /// 会抛断言，而那会让「提示」这件事本身变成一次崩溃。
  static void show(
    BuildContext context,
    String message, {
    FeedbackTone tone = FeedbackTone.info,
    Duration duration = const Duration(seconds: 3),
  }) {
    if (!context.mounted) return;
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) return;

    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            message,
            style: const TextStyle(fontSize: 13, height: 1.5, color: AppColors.ink),
          ),
          backgroundColor: tone.color,
          duration: duration,
          behavior: SnackBarBehavior.floating,
        ),
      );
  }
}
