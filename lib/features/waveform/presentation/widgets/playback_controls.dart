import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/protocol/waveform_models.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/primary_button.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../../../shared/widgets/waveform_mini_chart.dart';
import '../../providers/waveform_providers.dart';

/// 全局播放状态条：有波形在播时显示在页面顶部。
///
/// **不整体 watch 播放状态**：位置每秒变十次，整条 banner 跟着重建没有意义。
/// 这里只取「在播哪条 + 是否结束」，进度条单独由 [_PlaybackProgress] 订阅。
class WavePlaybackBanner extends ConsumerWidget {
  const WavePlaybackBanner({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final session = ref.watch(
      wavePlaybackProvider.select((s) => (s.patternId, s.name, s.frameCount, s.isFinished)),
    );
    final patternId = session.$1;
    if (patternId == null || session.$4) return const SizedBox.shrink();

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: SectionCard(
        title: '正在播放',
        subtitle: session.$2 ?? '未命名波形',
        tone: SectionTone.info,
        children: <Widget>[
          _PlaybackProgress(frameCount: session.$3),
          const SizedBox(height: 8),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  '${session.$3} 帧 · 单遍 ${session.$3 * 100} ms',
                  style: const TextStyle(fontSize: 12, color: AppColors.neutral),
                ),
              ),
              TextButton.icon(
                onPressed: () => ref.read(wavePlaybackProvider.notifier).stop(reason: '用户手动停止'),
                icon: const Icon(Icons.stop_circle_outlined, size: 18),
                label: const Text('停止'),
                style: TextButton.styleFrom(foregroundColor: AppColors.danger),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 进度条。**唯一**订阅 10Hz `position` 的地方。
class _PlaybackProgress extends ConsumerWidget {
  const _PlaybackProgress({required this.frameCount});

  final int frameCount;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final position = ref.watch(wavePlaybackProvider.select((s) => s.position));
    final value = frameCount == 0 ? 0.0 : (position / frameCount).clamp(0.0, 1.0);
    return ClipRRect(
      borderRadius: BorderRadius.circular(4),
      child: LinearProgressIndicator(value: value, minHeight: 6),
    );
  }
}

/// 波形详情的播放控制：通道选择 / 循环 / 播放 / 重播 / 停止。
class PlaybackControls extends ConsumerStatefulWidget {
  const PlaybackControls({super.key, required this.pattern});

  final WavePattern pattern;

  @override
  ConsumerState<PlaybackControls> createState() => _PlaybackControlsState();
}

class _PlaybackControlsState extends ConsumerState<PlaybackControls> {
  /// null = 双通道都播。单通道驱动是常用玩法，因此它是一等选项而不是隐藏开关。
  ChannelId? _single;
  bool _loop = false;

  /// 把播放器实际开启的通道对齐到 UI 选择。
  ///
  /// 「停一个通道」必须在**播放开始之后**执行：`play()` 每次都会新建播放器，
  /// 而新建的播放器两个通道都是开的。
  void _applyChannelSelection() {
    final controller = ref.read(wavePlaybackProvider.notifier);
    final single = _single;
    for (final id in ChannelId.values) {
      if (single == null || id == single) {
        controller.resumeChannel(id);
      } else {
        controller.stopChannel(id);
      }
    }
  }

  void _start() {
    final controller = ref.read(wavePlaybackProvider.notifier);
    controller.play(widget.pattern, loopCount: _loop ? 0 : 1);
    _applyChannelSelection();
  }

  void _restart() {
    ref.read(wavePlaybackProvider.notifier).restart();
    _applyChannelSelection();
  }

  @override
  Widget build(BuildContext context) {
    final isPlaying = ref.watch(
      wavePlaybackProvider.select(
        (s) => s.patternId == widget.pattern.id && !s.isFinished,
      ),
    );
    final stopped = ref.watch(wavePlaybackProvider.select((s) => s.stoppedChannels));
    final controller = ref.read(wavePlaybackProvider.notifier);

    return SectionCard(
      title: '播放',
      subtitle: '先连接设备；波形会以 100ms 一帧持续下发，停止无需确认',
      children: <Widget>[
        SegmentedButton<ChannelId?>(
          segments: const <ButtonSegment<ChannelId?>>[
            ButtonSegment<ChannelId?>(value: null, label: Text('双通道')),
            ButtonSegment<ChannelId?>(value: ChannelId.a, label: Text('只 A')),
            ButtonSegment<ChannelId?>(value: ChannelId.b, label: Text('只 B')),
          ],
          selected: <ChannelId?>{_single},
          onSelectionChanged: (selection) {
            final next = selection.first;
            setState(() => _single = next);
            if (isPlaying) _applyChannelSelection();
          },
        ),
        const SizedBox(height: 12),
        SwitchListTile(
          contentPadding: EdgeInsets.zero,
          value: _loop,
          onChanged: (on) => setState(() => _loop = on),
          title: const Text('循环播放', style: TextStyle(fontSize: 13)),
          subtitle: const Text(
            '无限循环受「单次授权时长」约束，到期自动归零',
            style: TextStyle(fontSize: 11),
          ),
        ),
        const SizedBox(height: 4),
        Row(
          children: <Widget>[
            Expanded(
              child: PrimaryButton(
                label: isPlaying ? '停止' : '播放',
                icon: isPlaying ? Icons.stop_rounded : Icons.play_arrow_rounded,
                variant: isPlaying ? PrimaryButtonVariant.danger : PrimaryButtonVariant.primary,
                onPressed: () {
                  if (isPlaying) {
                    controller.stop(reason: '用户手动停止');
                  } else {
                    _start();
                  }
                },
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: PrimaryButton(
                label: '重播',
                icon: Icons.replay_rounded,
                variant: PrimaryButtonVariant.secondary,
                onPressed: isPlaying ? _restart : _start,
              ),
            ),
          ],
        ),
        if (isPlaying && stopped.isNotEmpty) ...<Widget>[
          const SizedBox(height: 8),
          Text(
            '已停止通道：${stopped.map((c) => c.label).join('、')}',
            style: const TextStyle(fontSize: 11, color: AppColors.neutral),
          ),
        ],
      ],
    );
  }
}

/// 波形预览（两个通道各一张）。
///
/// 单通道驱动时另一通道整条被作废（图上是一条贴底的静音线）——
/// 这不是缺陷而是协议语义，因此两张图都要画出来。
class WaveChannelPreviews extends StatelessWidget {
  const WaveChannelPreviews({super.key, required this.pattern, this.height = 64});

  final WavePattern pattern;
  final double height;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        for (final id in ChannelId.values) ...<Widget>[
          Padding(
            padding: const EdgeInsets.only(bottom: 4),
            child: Text(
              '${id.label} · 峰值 ${pattern.peakStrength(id)} · '
              '频率 ${_freqLabel(id)}',
              style: const TextStyle(fontSize: 11, color: AppColors.neutral),
            ),
          ),
          _WaveformPreview(pattern: pattern, channel: id, height: height),
          if (id != ChannelId.values.last) const SizedBox(height: 10),
        ],
      ],
    );
  }

  String _freqLabel(ChannelId id) {
    if (pattern.frames.isEmpty) return '-';
    final buffer = pattern.frames.first.channel(id);
    if (buffer.isSilenced) return '静音';
    var low = buffer.minFreq;
    var high = buffer.maxFreq;
    for (final frame in pattern.frames) {
      final channel = frame.channel(id);
      if (channel.isSilenced) continue;
      if (channel.minFreq < low) low = channel.minFreq;
      if (channel.maxFreq > high) high = channel.maxFreq;
    }
    return low == high ? '$low' : '$low~$high';
  }
}

class _WaveformPreview extends StatelessWidget {
  const _WaveformPreview({required this.pattern, required this.channel, required this.height});

  final WavePattern pattern;
  final ChannelId channel;
  final double height;

  @override
  Widget build(BuildContext context) => Container(
        decoration: BoxDecoration(
          color: AppColors.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: AppColors.border),
        ),
        padding: const EdgeInsets.all(6),
        child: WaveformMiniChart(pattern: pattern, channel: channel, height: height),
      );
}
