import 'package:flutter/material.dart';

import '../../core/theme/app_theme.dart';

/// `标签：值` 的两列表格行。复用点 ≥8（设备状态、波形参数、工具返回详情、模型信息、关于页）。
///
/// 固定标签列宽是刻意的：设备页同时有十几行，靠 `Row` 自然撑开会让右列
/// 起止位置每行都不一样，扫读成本极高。
class InfoRow extends StatelessWidget {
  const InfoRow({
    super.key,
    required this.label,
    required this.value,
    this.valueWidget,
    this.monospace = false,
    this.labelWidth = 104,
    this.valueColor,
    this.onTap,
  });

  final String label;
  final String value;

  /// 需要交互（复制、展开）时传入，优先于 [value]。
  final Widget? valueWidget;

  final bool monospace;
  final double labelWidth;
  final Color? valueColor;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final content = Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: labelWidth,
            child: Text(
              label,
              style: const TextStyle(fontSize: 12, color: AppColors.neutral, height: 1.6),
            ),
          ),
          Expanded(
            child: valueWidget ??
                Text(
                  value,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    fontFamily: monospace ? AppColors.mono : null,
                    color: valueColor,
                  ),
                ),
          ),
        ],
      ),
    );
    if (onTap == null) return content;
    return InkWell(onTap: onTap, child: content);
  }
}
