import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';

/// 设置项列表行。复用点 ≥15（设置主页、设备页、安全页）。
///
/// 与 `ListTile` 的区别：图标底色统一、标题/副标题字号固定、
/// [destructive] 直接给出红色语义，并且支持 [trailingText]（右侧灰色小字，
/// 用于「已配置 / 50 / 未连接」这类状态回显）。
class SettingsTile extends StatelessWidget {
  const SettingsTile({
    super.key,
    required this.icon,
    required this.title,
    this.subtitle,
    this.trailing,
    this.trailingText,
    this.onTap,
    this.destructive = false,
    this.enabled = true,
  });

  final IconData icon;
  final String title;
  final String? subtitle;
  final Widget? trailing;

  /// 右侧灰色状态文本；[trailing] 非 null 时忽略。
  final String? trailingText;

  final VoidCallback? onTap;
  final bool destructive;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    final color = destructive ? AppColors.danger : AppColors.info;
    final effectiveEnabled = enabled && (onTap != null || trailing != null);
    return InkWell(
      onTap: enabled ? onTap : null,
      child: Opacity(
        opacity: enabled ? 1 : 0.45,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
          child: Row(
            children: [
              Container(
                width: 30,
                height: 30,
                decoration: BoxDecoration(
                  color: color.withValues(alpha: 0.10),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Icon(icon, size: 17, color: color),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                        color: destructive ? AppColors.danger : null,
                      ),
                    ),
                    if (subtitle != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(
                          subtitle!,
                          style: const TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
                        ),
                      ),
                  ],
                ),
              ),
              if (trailing != null)
                trailing!
              else if (trailingText != null)
                Text(
                  trailingText!,
                  style: const TextStyle(fontSize: 12, color: AppColors.neutral),
                ),
              if (effectiveEnabled && onTap != null) ...[
                const SizedBox(width: 4),
                const Icon(Icons.chevron_right, size: 18, color: AppColors.textMuted),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
