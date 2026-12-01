import 'package:flutter/material.dart';

import '../../core/theme/app_motion.dart';
import '../../core/theme/app_theme.dart';
import 'reveal_on_mount.dart';

/// 统一页面骨架：AppBar + body + 可选的底栏 / FAB / actions。
///
/// 复用点 ≥15（全部页面）。存在的理由是**一致性**：如果各页面自己写 `Scaffold`，
/// 「标题要不要居中」「返回箭头怎么处理」「bottomBar 要不要加安全区」
/// 就会随页面作者的心情变化，而这些东西一旦不一致，用户就会觉得应用是拼起来的。
///
/// 2026-11 黑金改版：标题前的金色竖条、body 统一淡入。
/// 淡入**不做位移**（页面转场已提供位移），否则动画未结束时
/// 表单里的点击坐标会偏几个像素。
class AppScaffold extends StatelessWidget {
  const AppScaffold({
    super.key,
    required this.title,
    required this.body,
    this.actions,
    this.leading,
    this.bottomBar,
    this.fab,
    this.centerTitle = false,
    this.resizeToAvoidBottomInset,
    this.padding,
    this.revealBody = true,
  });

  final String title;
  final Widget body;

  /// AppBar 右侧动作。
  final List<Widget>? actions;

  /// 自定义返回按钮。为 null 时由 `AppBar` 按路由栈自动决定。
  final Widget? leading;

  /// 底部固定区域（自动包裹 `SafeArea`）。
  final Widget? bottomBar;

  final Widget? fab;
  final bool centerTitle;
  final bool? resizeToAvoidBottomInset;

  /// body 的外边距；为 null 表示由页面自己控制（列表页通常自己带 padding）。
  final EdgeInsetsGeometry? padding;

  /// 是否给 body 加入场动画。含长列表/表单的页面可置 false。
  final bool revealBody;

  @override
  Widget build(BuildContext context) {
    final content = padding == null ? body : Padding(padding: padding!, child: body);
    final animated = revealBody
        ? RevealOnMount(
            duration: AppMotion.normal,
            offsetY: 0,
            child: content,
          )
        : content;
    final bar = bottomBar;
    return Scaffold(
      appBar: AppBar(
        title: Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Container(
              width: 3,
              height: 17,
              decoration: BoxDecoration(
                gradient: const LinearGradient(
                  begin: Alignment.topCenter,
                  end: Alignment.bottomCenter,
                  colors: <Color>[AppColors.goldBright, AppColors.goldDim],
                ),
                borderRadius: BorderRadius.circular(2),
              ),
            ),
            const SizedBox(width: 10),
            Flexible(
              child: Text(
                title,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.w600,
                  color: AppColors.textPrimary,
                ),
              ),
            ),
          ],
        ),
        leading: leading,
        centerTitle: centerTitle,
        actions: actions,
      ),
      body: animated,
      floatingActionButton: fab,
      resizeToAvoidBottomInset: resizeToAvoidBottomInset,
      bottomNavigationBar: bar == null ? null : SafeArea(child: bar),
    );
  }
}
