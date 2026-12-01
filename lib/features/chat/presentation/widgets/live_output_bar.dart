import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../providers/device_link_providers.dart';
import '../../../../shared/widgets/waveform_mini_chart.dart';

/// 对话页的「实时输出条」：A/B 两路强度 + 当前波形 + 暂停/继续。
///
/// ## 为什么放在输入框上方而不是做成悬浮层
///
/// 它是一个**状态指示**，不是操作面板的重心：
/// - 悬浮层会盖住消息，而用户一边看 AI 描述一边感受输出是主要场景；
/// - 放输入框上方时，它只在真的输出时出现，不输出时完全消失（返回 shrink），
///   不会长期占用屏幕。
///
/// ## 强度为什么显示「实际值」而不是目标值
///
/// 安全层的爬升限速意味着两者常有一两拍的差距。用户看的应该是
/// 「设备现在到底有多大」，而不是「我设了多少」—— 后者他刚点过，记得。
class LiveOutputBar extends ConsumerWidget {
  const LiveOutputBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final snapshot = ref.watch(chatOutputProvider);
    final paused = ref.watch(pausedOutputProvider) != null;

    if (!snapshot.hasOutput) return const SizedBox.shrink();

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 6),
      padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(
          color: paused
              ? AppColors.warn.withValues(alpha: 0.55)
              : AppColors.gold.withValues(alpha: 0.22),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Expanded(
                child: _ChannelMeter(
                  label: 'A',
                  value: snapshot.strengthA,
                  cap: snapshot.capA,
                  color: AppColors.channelA,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: _ChannelMeter(
                  label: 'B',
                  value: snapshot.strengthB,
                  cap: snapshot.capB,
                  color: AppColors.channelB,
                ),
              ),
              const SizedBox(width: 4),
              _PauseButton(paused: paused),
            ],
          ),
          if (snapshot.hasWaveform) ...<Widget>[
            const SizedBox(height: 6),
            Row(
              children: <Widget>[
                const _LiveWaveform(),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Text(
                        snapshot.waveName ?? '波形',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 11,
                          color: AppColors.textSecondary,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const _PlaybackProgress(),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// 单个通道：`A ▓▓▓░░░ 32`
class _ChannelMeter extends StatelessWidget {
  const _ChannelMeter({
    required this.label,
    required this.value,
    required this.cap,
    required this.color,
  });

  final String label;
  final int value;
  final int cap;
  final Color color;

  @override
  Widget build(BuildContext context) {
    final ratio = cap <= 0 ? 0.0 : (value / cap).clamp(0.0, 1.0);
    return Row(
      children: <Widget>[
        Text(
          label,
          style: TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: color),
        ),
        const SizedBox(width: 6),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(2),
            child: LinearProgressIndicator(
              value: ratio,
              minHeight: 4,
              backgroundColor: AppColors.surfaceAlt,
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
        const SizedBox(width: 6),
        SizedBox(
          width: 30,
          child: Text(
            '$value',
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 11, color: AppColors.textPrimary),
          ),
        ),
      ],
    );
  }
}

/// 暂停 / 继续。文案随状态切换 —— 图标按钮单独一个 `pause` 在真机上
/// 并不总是能被理解成「暂停」，这个位置值得多占 6 个字符。
class _PauseButton extends ConsumerWidget {
  const _PauseButton({required this.paused});

  final bool paused;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return TextButton.icon(
      style: TextButton.styleFrom(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        minimumSize: const Size(0, 32),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        foregroundColor: paused ? AppColors.goldBright : AppColors.textSecondary,
      ),
      onPressed: () {
        if (paused) {
          ref.read(resumeOutputActionProvider)();
        } else {
          ref.read(pauseOutputActionProvider)();
        }
      },
      icon: Icon(paused ? Icons.play_arrow_rounded : Icons.pause_rounded, size: 18),
      label: Text(paused ? '继续' : '暂停', style: const TextStyle(fontSize: 11)),
    );
  }
}

/// 当前波形的缩略图。只在波形换了时重建（不随帧重建）。
class _LiveWaveform extends ConsumerWidget {
  const _LiveWaveform();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final pattern = ref.watch(chatWavePatternProvider);
    if (pattern == null || pattern.frames.isEmpty) return const SizedBox(width: 96, height: 36);
    return SizedBox(
      width: 96,
      child: WaveformMiniChart(
        pattern: pattern,
        layout: WaveformChartLayout.strengthByChannel,
        height: 36,
      ),
    );
  }
}

/// 播放进度条。唯一跟着 10Hz 重建的部件。
class _PlaybackProgress extends ConsumerWidget {
  const _PlaybackProgress();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final progress = ref.watch(chatPlaybackProgressProvider);
    return ClipRRect(
      borderRadius: BorderRadius.circular(2),
      child: LinearProgressIndicator(
        value: progress,
        minHeight: 2,
        backgroundColor: AppColors.surfaceAlt,
        valueColor: const AlwaysStoppedAnimation<Color>(AppColors.textMuted),
      ),
    );
  }
}
