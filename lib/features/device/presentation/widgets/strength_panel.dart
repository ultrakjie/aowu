import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/protocol/waveform_models.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/primary_button.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../../../shared/widgets/strength_slider.dart';
import '../../domain/device_runtime_state.dart';
import '../../providers/device_providers.dart';
import '../../providers/manual_control_controller.dart';

/// 手动强度面板（A/B 双通道）。
///
/// 三个必须让用户看见的事：
/// 1. **上限是设备软上限与用户配置的较小者** —— 滑条拖不动不是 bug；
/// 2. **设备被物理滚轮改过** —— 握手会把 `seq=0` 的回报接管为目标值，
///    滑条会自动跟着动，这里给出文字说明以免用户以为界面在乱跳；
/// 3. **停摆** —— 连发多次都没收到确认，已停止调整强度，需要手动重新同步。
class StrengthPanel extends ConsumerWidget {
  const StrengthPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final control = ref.watch(manualControlProvider);
    final runtime = ref.watch(deviceRuntimeProvider);
    final enabled = runtime.readyForOutput;

    return SectionCard(
      title: '手动强度',
      tone: runtime.isEmergencyStopped ? SectionTone.danger : null,
      subtitle: enabled
          ? '上限取「用户配置」与「设备软上限」中更严的一个；调整会经序列号握手逐帧逼近。'
          : _disabledHint(runtime),
      children: [
        if (control.isStalled) ...[
          _Banner(
            color: AppColors.warn,
            fill: AppColors.warnFill,
            text: '强度已停摆：连续多次下发均未收到设备确认，已停止调整以免超调。',
            action: PrimaryButton(
              label: '重新同步',
              compact: true,
              variant: PrimaryButtonVariant.secondary,
              onPressed: () => ref.read(manualControlProvider.notifier).resync(),
            ),
          ),
          const SizedBox(height: 12),
        ],
        if (control.capA == 0 || control.capB == 0) ...[
          const _Banner(
            color: AppColors.danger,
            fill: AppColors.dangerFill,
            text: '设备软上限为 0，无法出力。请在上方「软上限」里改写一个大于 0 的值。',
          ),
          const SizedBox(height: 12),
        ],
        _ChannelRow(
          channel: ChannelId.a,
          enabled: enabled,
          converging: control.isConverging(ChannelId.a),
        ),
        const SizedBox(height: 14),
        _ChannelRow(
          channel: ChannelId.b,
          enabled: enabled,
          converging: control.isConverging(ChannelId.b),
        ),
      ],
    );
  }

  String _disabledHint(DeviceRuntimeState runtime) {
    if (runtime.isEmergencyStopped) return '急停中：强度被强制为 0，解除后从 0 重新开始。';
    if (!runtime.isConnected) return '未连接设备，强度控制不可用。';
    return '软上限尚未写入设备，为安全起见暂不允许调整强度。';
  }
}

/// 单通道一行：滑条 + 「正在逼近」提示。
///
/// `enabled` 由父级传入而不是自己去读运行态：面板已经知道「能不能调」，
/// 让每一行各自再判断一次，迟早会出现两行结论不一致。
class _ChannelRow extends ConsumerWidget {
  const _ChannelRow({required this.channel, required this.enabled, required this.converging});

  final ChannelId channel;
  final bool enabled;

  /// 正在逼近目标（实际 ≠ 目标）。为 true 时用琥珀色提示，避免用户以为点击丢了。
  final bool converging;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final control = ref.watch(manualControlProvider);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        StrengthSlider(
          channel: channel,
          value: control.desired(channel),
          actualValue: control.actual(channel),
          maxValue: control.cap(channel),
          enabled: enabled,
          onChanged: (value) => ref.read(manualControlProvider.notifier).setTarget(channel, value),
        ),
        if (converging)
          Padding(
            padding: const EdgeInsets.only(top: 2, left: 2),
            child: Text(
              '正在${control.actual(channel) < control.desired(channel) ? '爬升' : '下降'}'
              '（${control.actual(channel)} → ${control.desired(channel)}）',
              style: const TextStyle(fontSize: 11, color: AppColors.warn),
            ),
          ),
      ],
    );
  }
}

class _Banner extends StatelessWidget {
  const _Banner({required this.color, required this.fill, required this.text, this.action});

  final Color color;
  final Color fill;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: color.withValues(alpha: 0.4)),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(text, style: TextStyle(fontSize: 12, height: 1.5, color: color)),
          ),
          if (action != null) ...[const SizedBox(width: 10), action!],
        ],
      ),
    );
  }
}
