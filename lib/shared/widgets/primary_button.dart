import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_theme.dart';

/// 主操作按钮变体。
enum PrimaryButtonVariant {
  /// 主操作（连接、保存、生成）：金底黑字。
  primary,

  /// 次要操作（测试、复制、扫描）：深底描边。
  secondary,

  /// 破坏性操作（断开、删除）。
  danger,
}

/// 统一的操作按钮。复用点 ≥8。
///
/// ## 为什么自带 `loading`
///
/// BLE 连接、BF 写入、模型请求都是异步且可能耗时数秒的操作。若由各页面自己
/// 管「按钮变 loading 圈」，最常见的漏网情况是**用户连点两次**：
/// 第二次连接请求会打断第一次（`connect()` 内部会先 teardown），
/// 表现是「连接很久然后失败」。把 loading 做进按钮，页面只需要把
/// Future 挂上去，连点天然被 `onPressed == null` 挡住。
///
/// 2026-11 增：按下时 0.96 缩放的触感反馈。用 `Listener` 而不是
/// `GestureDetector` —— 后者会与 `FilledButton` 自己的手势竞技场抢事件，
/// 而 `Listener` 只旁听原始指针，不改变点击语义。
class PrimaryButton extends StatefulWidget {
  const PrimaryButton({
    super.key,
    required this.label,
    required this.onPressed,
    this.loading = false,
    this.icon,
    this.variant = PrimaryButtonVariant.primary,
    this.expanded = false,
    this.compact = false,
  });

  final String label;

  /// 为 null 或 [loading] 为 true 时按钮禁用。
  final VoidCallback? onPressed;

  final bool loading;
  final IconData? icon;
  final PrimaryButtonVariant variant;

  /// 是否撑满可用宽度。
  final bool expanded;

  final bool compact;

  @override
  State<PrimaryButton> createState() => _PrimaryButtonState();
}

class _PrimaryButtonState extends State<PrimaryButton> {
  bool _pressed = false;

  bool get _interactive =>
      AppMotion.enabled && widget.onPressed != null && !widget.loading;

  void _setPressed(bool value) {
    if (!_interactive || _pressed == value) return;
    setState(() => _pressed = value);
  }

  @override
  Widget build(BuildContext context) {
    final (bg, fg, side) = _colors();
    final effectivePressed = widget.loading ? null : widget.onPressed;

    final child = Row(
      mainAxisSize: widget.expanded ? MainAxisSize.max : MainAxisSize.min,
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        if (widget.loading)
          SizedBox(
            width: 14,
            height: 14,
            child: CircularProgressIndicator(strokeWidth: 2, color: fg),
          )
        else if (widget.icon != null)
          Icon(widget.icon, size: 16, color: fg),
        if (widget.loading || widget.icon != null) const SizedBox(width: 8),
        Text(
          widget.label,
          style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: fg),
        ),
      ],
    );

    final button = FilledButton(
      onPressed: effectivePressed,
      style: FilledButton.styleFrom(
        backgroundColor: bg,
        foregroundColor: fg,
        disabledBackgroundColor: bg.withValues(alpha: 0.38),
        disabledForegroundColor: fg.withValues(alpha: 0.55),
        minimumSize: Size(widget.compact ? 0 : 64, widget.compact ? 32 : 42),
        padding: EdgeInsets.symmetric(
          horizontal: widget.compact ? 12 : 18,
          vertical: widget.compact ? 6 : 10,
        ),
        side: side,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
      ),
      child: child,
    );

    return Listener(
      onPointerDown: (_) => _setPressed(true),
      onPointerUp: (_) => _setPressed(false),
      onPointerCancel: (_) => _setPressed(false),
      child: AnimatedScale(
        scale: _pressed ? 0.96 : 1,
        duration: AppMotion.quick,
        curve: Curves.easeOut,
        child: button,
      ),
    );
  }

  (Color, Color, BorderSide?) _colors() => switch (widget.variant) {
        PrimaryButtonVariant.primary => (
            AppColors.gold,
            AppColors.ink,
            null,
          ),
        PrimaryButtonVariant.secondary => (
            AppColors.surfaceAlt,
            AppColors.goldBright,
            const BorderSide(color: AppColors.borderStrong),
          ),
        PrimaryButtonVariant.danger => (
            AppColors.danger,
            AppColors.textPrimary,
            null,
          ),
      };
}
