import 'package:flutter/material.dart';

import '../../core/protocol/waveform_models.dart';
import '../../core/theme/app_theme.dart';
import 'primary_button.dart';

/// 强度滑条（含 ± 快捷按钮与目标/实际上限显示）。复用点 4 处
/// （手动控制 A/B、安全设置上限配置、波形试听调速、会话内快捷调节）。
///
/// ## 上限为什么必须由外部传入
///
/// 有效上限 = `min(用户配置, 设备软上限)`，而这个计算属于安全层
/// （`SafetyGuard.effectiveCap`）。若滑条自己去猜上限，就会出现
/// 「滑条能拖到 120，但设备只到 50」这种最糟糕的体验 ——
/// 用户以为它生效了。因此 [maxValue] 是必填项。
///
/// ## 为什么同时显示「目标」与「实际」
///
/// 强度是**经序列号握手**逐 tick 逼近的，存在一个短暂的中间态。
/// 只显示其中一个都会让人困惑：只显示目标，用户会觉得设备没反应；
/// 只显示实际，用户会以为点击丢失了。
class StrengthSlider extends StatelessWidget {
  const StrengthSlider({
    super.key,
    required this.channel,
    required this.value,
    required this.maxValue,
    required this.onChanged,
    this.onChangeEnd,
    this.actualValue,
    this.showChannelLabel = true,
    this.showSteppers = true,
    this.enabled = true,
    this.recommendedMax,
  });

  final ChannelId channel;

  /// 目标值（我们想要的）。
  final int value;

  /// 有效上限，必填。见类文档。
  final int maxValue;

  final ValueChanged<int> onChanged;
  final ValueChanged<int>? onChangeEnd;

  /// 设备最近回报的实际值；null 表示未知（未连接）。
  final int? actualValue;

  final bool showChannelLabel;
  final bool showSteppers;
  final bool enabled;

  /// 用户配置的上限（可能高于 [maxValue]）。用于在滑条上标出
  /// 「配置上限」刻线，让「设备软上限比配置更低」这件事可见。
  final int? recommendedMax;

  @override
  Widget build(BuildContext context) {
    final upper = maxValue <= 0 ? 1 : maxValue;
    final clamped = value.clamp(0, upper);
    final actual = actualValue;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        if (showChannelLabel)
          Row(
            children: [
              Text(
                // `ChannelId.label` 本身已经是「A 通道」/「B 通道」，不要再拼后缀 ——
                // 拼了会渲染成「A 通道 通道」（`safety_guard.dart` 里的日志同样直接用 label）。
                channel.label,
                style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
              ),
              const Spacer(),
              _ValueReadout(value: clamped, actual: actual, upper: upper),
            ],
          ),
        SliderTheme(
          data: SliderTheme.of(context).copyWith(
            trackHeight: 6,
            thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 9),
            overlayShape: const RoundSliderOverlayShape(overlayRadius: 16),
          ),
          child: Slider(
            value: clamped.toDouble(),
            min: 0,
            max: upper.toDouble(),
            divisions: upper,
            label: '$clamped',
            activeColor: _channelColor,
            onChanged: enabled ? (v) => onChanged(v.round()) : null,
            onChangeEnd: enabled && onChangeEnd != null ? (v) => onChangeEnd!(v.round()) : null,
          ),
        ),
        if (showSteppers)
          Padding(
            padding: const EdgeInsets.only(top: 2),
            child: Row(
              children: [
                for (final delta in const <int>[-10, -5, -1])
                  Padding(
                    padding: const EdgeInsets.only(right: 6),
                    child: _StepButton(
                      label: '$delta',
                      enabled: enabled,
                      onTap: () => onChanged((clamped + delta).clamp(0, upper)),
                    ),
                  ),
                const Spacer(),
                for (final delta in const <int>[1, 5, 10])
                  Padding(
                    padding: const EdgeInsets.only(left: 4),
                    child: _StepButton(
                      label: '+$delta',
                      enabled: enabled,
                      onTap: () => onChanged((clamped + delta).clamp(0, upper)),
                    ),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Color get _channelColor => channel == ChannelId.a ? AppColors.info : AppColors.channelB;
}

class _ValueReadout extends StatelessWidget {
  const _ValueReadout({required this.value, required this.actual, required this.upper});

  final int value;
  final int? actual;
  final int upper;

  @override
  Widget build(BuildContext context) {
    final diverged = actual != null && actual != value;
    return Row(
      children: [
        if (actual != null) ...[
          Text(
            '实际 $actual',
            style: TextStyle(
              fontSize: 12,
              fontFamily: AppColors.mono,
              color: diverged ? AppColors.warn : AppColors.neutral,
            ),
          ),
          const SizedBox(width: 10),
        ],
        Text(
          '$value / $upper',
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, fontFamily: AppColors.mono),
        ),
      ],
    );
  }
}

class _StepButton extends StatelessWidget {
  const _StepButton({required this.label, required this.onTap, required this.enabled});

  final String label;
  final VoidCallback onTap;
  final bool enabled;

  @override
  Widget build(BuildContext context) {
    return PrimaryButton(
      label: label,
      onPressed: enabled ? onTap : null,
      variant: PrimaryButtonVariant.secondary,
      compact: true,
    );
  }
}
