import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../providers/output_plan.dart';
import '../../../../shared/widgets/primary_button.dart';
import '../../../../shared/widgets/section_card.dart';

/// 「自动计划进行中」面板。
///
/// 只在计划运行时出现 —— 它要回答用户两个问题：「现在到哪一步了」
/// 与「我怎么马上停」。所以进度、下一步、取消按钮必须同屏，不能折叠。
///
/// 数据 1Hz 刷新（计划状态刻意压到每秒一次），因此这里 watch 整份状态
/// 也不会把设备页拖进高频重建。
class OutputPlanPanel extends ConsumerWidget {
  const OutputPlanPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final plan = ref.watch(outputPlanProvider);
    if (!plan.isRunning) return const SizedBox.shrink();

    final nextSummary = plan.nextStepSummary;
    final untilNext = plan.untilNextStepMs;

    return Padding(
      // 间距放在组件内部：计划不在运行时整块消失（返回 shrink），
      // 若把 SizedBox 放在外层列表里，会留下 12px 的空隙。
      padding: const EdgeInsets.only(bottom: 12),
      child: SectionCard(
        title: '自动计划进行中',
        subtitle: plan.name,
        tone: SectionTone.info,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '第 ${plan.executedSteps}/${plan.totalSteps} 步',
                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
                ),
              ),
              Text(
                '剩余 ${_format(plan.remaining)}',
                style: const TextStyle(fontSize: 12, color: AppColors.textSecondary),
              ),
            ],
          ),
          const SizedBox(height: 8),
          ClipRRect(
            borderRadius: BorderRadius.circular(3),
            child: LinearProgressIndicator(
              value: plan.progress,
              minHeight: 5,
              backgroundColor: AppColors.surfaceAlt,
              valueColor: const AlwaysStoppedAnimation<Color>(AppColors.gold),
            ),
          ),
          if (nextSummary != null) ...<Widget>[
            const SizedBox(height: 10),
            Text(
              untilNext == null
                  ? '下一步：$nextSummary'
                  : '下一步（${(untilNext / 1000).ceil()}s 后）：$nextSummary',
              style: const TextStyle(fontSize: 12, height: 1.5, color: AppColors.textPrimary),
            ),
          ],
          const SizedBox(height: 12),
          PrimaryButton(
            label: '取消计划',
            icon: Icons.stop_circle_outlined,
            variant: PrimaryButtonVariant.danger,
            onPressed: () => ref.read(outputPlanProvider.notifier).cancel(),
          ),
        ],
      ),
    );
  }

  static String _format(Duration value) {
    final minutes = value.inMinutes;
    final seconds = value.inSeconds % 60;
    return minutes > 0 ? '$minutes:${seconds.toString().padLeft(2, '0')}' : '${seconds}s';
  }
}
