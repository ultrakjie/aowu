import 'package:flutter/material.dart';

/// 全局动效约定（2026-11 黑金改版引入）。
///
/// ## 为什么把时长收在一个地方
///
/// 动画不一致比没有动画更廉价：同一层级的页面一个 180ms、一个 500ms，
/// 用户只会觉得「有的地方卡、有的地方飘」。所有转场/入场都从这里取时长，
/// 调整时一次改完。
///
/// ## 为什么留一个静态开关
///
/// `flutter_test` 的 widget 测试常常 `pumpWidget` 后立刻 `tap` 指定坐标，
/// 而入场位移会让控件在那几十毫秒里偏移几个像素。测试可以把
/// [enabled] 设为 false 关掉所有装饰性动画（不影响 `ConnectionBadge`
/// 的呼吸动画 —— 那是语义动画，golden 里本来就要固定到中段）。
abstract final class AppMotion {
  /// 按压反馈（按钮微缩放）。
  static const Duration quick = Duration(milliseconds: 120);

  /// 页面/卡片入场。
  static const Duration normal = Duration(milliseconds: 280);

  /// 完成态、向导步骤切换等需要被看清的过渡。
  static const Duration slow = Duration(milliseconds: 420);

  /// 列表项错峰的步长。
  static const int staggerStepMs = 45;

  /// 错峰延迟上限：第 N 项之后不再继续累加，否则长列表底部要等好几秒才出现。
  static const int staggerMaxMs = 360;

  /// 装饰性动画总开关（默认开；测试里可置 false）。
  static bool enabled = true;

  /// 第 [index] 个列表项的入场延迟（纯函数，便于单测）。
  static Duration stagger(int index) {
    final ms = (index < 0 ? 0 : index) * staggerStepMs;
    return Duration(milliseconds: ms > staggerMaxMs ? staggerMaxMs : ms);
  }
}

/// 全局页面转场：淡入 + 极小的上移。
///
/// 挂在 `ThemeData.pageTransitionsTheme` 而不是给每个 `GoRoute` 写
/// `CustomTransitionPage`：路由表里有 20 多个页面，逐个挂等于制造 20 个
/// 「忘了挂」的机会；而 GoRouter 的默认 `MaterialPage` 本来就会读主题。
///
/// ⚠️ 位移刻意只有 2%：转场期间后一页已经能接收点击，位移太大时
/// 用户在动画末尾点到的是「上一帧的位置」。
class GoldPageTransitionsBuilder extends PageTransitionsBuilder {
  const GoldPageTransitionsBuilder();

  @override
  Widget buildTransitions<T>(
    PageRoute<T> route,
    BuildContext context,
    Animation<double> animation,
    Animation<double> secondaryAnimation,
    Widget child,
  ) {
    final curved = CurvedAnimation(
      parent: animation,
      curve: Curves.easeOutCubic,
      reverseCurve: Curves.easeInCubic,
    );
    return FadeTransition(
      opacity: curved,
      child: SlideTransition(
        position: Tween<Offset>(
          begin: const Offset(0, 0.02),
          end: Offset.zero,
        ).animate(curved),
        child: child,
      ),
    );
  }
}
