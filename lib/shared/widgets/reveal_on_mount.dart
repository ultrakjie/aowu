import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';

/// 首次挂载时的淡入 + 轻微上移（`docs/04` W16）。
///
/// ## 为什么是「首次挂载」而不是每次 build
///
/// `State` 里的 `AnimationController` 只在 `initState` 起一次，
/// 因此 Riverpod 状态刷新、父组件重建都不会让内容重新抖一遍。
/// 列表滚动时想保持这一点，调用方要给 widget 一个稳定的 [Key]
/// （例如消息 id），否则 Flutter 按位置复用 State，滚回来会重播。
///
/// ## 为什么能按 index 错峰
///
/// [delay] 由调用方按列表下标算（`AppMotion.stagger(index)`）。
/// 组件不自己猜序号 —— 同一个页面里往往有若干组卡片，全局序号
/// 会让第二组永远「迟到」。
class RevealOnMount extends StatefulWidget {
  const RevealOnMount({
    super.key,
    required this.child,
    this.delay = Duration.zero,
    this.duration = AppMotion.normal,
    this.offsetY = 8,
  });

  final Widget child;
  final Duration delay;
  final Duration duration;

  /// 上移幅度，按自身高度的百分比（8 ≈ 8%）。0 表示只淡入 ——
  /// 内含可点按钮的列表项建议用 0，避免「动画未结束时点击坐标偏了几个像素」。
  final double offsetY;

  @override
  State<RevealOnMount> createState() => _RevealOnMountState();
}

class _RevealOnMountState extends State<RevealOnMount>
    with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: widget.duration,
  );

  @override
  void initState() {
    super.initState();
    if (!AppMotion.enabled) {
      _controller.value = 1;
      return;
    }
    if (widget.delay == Duration.zero) {
      _controller.forward();
    } else {
      // 延迟期间页面可能已经被 pop 掉；forward 前必须复查 mounted。
      Future<void>.delayed(widget.delay).then((_) {
        if (mounted) _controller.forward();
      });
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (!AppMotion.enabled) return widget.child;

    final curved = CurvedAnimation(
      parent: _controller,
      curve: Curves.easeOutCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: widget.offsetY == 0
          ? widget.child
          : SlideTransition(
              position: Tween<Offset>(
                begin: Offset(0, widget.offsetY / 100),
                end: Offset.zero,
              ).animate(curved),
              child: widget.child,
            ),
    );
  }
}
