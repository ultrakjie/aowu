import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';

/// 带标题的分组卡片。复用点 6 处（设备页、设置页、各编辑页）。
///
/// [tone] 决定标题与边框的语义色，用于把「安全相关」「错误相关」的分组
/// 在视觉上从普通设置里区分出来 —— 设备页里这一点很重要，
/// 因为「软上限」和「平衡参数」长得很像，但一个是安全项、一个只是手感微调。
class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.title,
    this.subtitle,
    this.children = const <Widget>[],
    this.trailing,
    this.tone,
    this.dense = false,
  });

  final String title;
  final String? subtitle;
  final List<Widget> children;

  /// 标题行右侧的自定义内容（开关、状态徽标、按钮）。
  final Widget? trailing;

  /// 语义色调。null 表示中性。
  final SectionTone? tone;

  final bool dense;

  @override
  Widget build(BuildContext context) {
    final accent = tone?.color ?? AppColors.gold;
    // 用 `Material` 而不是 `Container(decoration:)` 承载底色与圆角。
    //
    // 这不是风格问题：`ListTile` / `SwitchListTile` / `InkWell` 会把背景与水波纹
    // 画到**最近的 `Material` 祖先**上。若中间夹一层带底色的 `DecoratedBox`
    // （`Container(decoration:)` 就会生成它），那些效果会被这层底色盖住 ——
    // Flutter 在 debug 下会直接抛断言，真机上则表现为「点开关没有任何反馈」。
    // 卡片的子项里本来就有 `SwitchListTile`，所以这里必须让卡片自己就是那个 `Material`。
    return Material(
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: tone == null
              ? AppColors.gold.withValues(alpha: 0.13)
              : accent.withValues(alpha: 0.55),
        ),
      ),
      child: Padding(
        padding: EdgeInsets.all(dense ? 12 : 16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 标题前的金色短竖条：给密集的设置页一个稳定的视觉锚点。
                Padding(
                  padding: const EdgeInsets.only(top: 2, right: 8),
                  child: Container(
                    width: 3,
                    height: 14,
                    decoration: BoxDecoration(
                      color: accent.withValues(alpha: 0.85),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                ),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        style: TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w600,
                          color: tone == null ? AppColors.textPrimary : accent,
                        ),
                      ),
                      if (subtitle != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            subtitle!,
                            style: const TextStyle(
                              fontSize: 12,
                              height: 1.5,
                              color: AppColors.textSecondary,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                ?trailing,
              ],
            ),
            if (children.isNotEmpty) ...[
              SizedBox(height: dense ? 8 : 12),
              ...children,
            ],
          ],
        ),
      ),
    );
  }
}

/// 分组卡片的语义色调。
enum SectionTone {
  info(AppColors.info),
  success(AppColors.success),
  warn(AppColors.warn),
  danger(AppColors.danger);

  const SectionTone(this.color);

  final Color color;
}
