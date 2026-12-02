import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/protocol/waveform_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../shared/widgets/waveform_mini_chart.dart';
import '../data/builtin_waveforms.dart';
import '../providers/waveform_providers.dart';
import 'widgets/playback_controls.dart';

/// 波形库：内置波形 + 用户保存的波形。
///
/// 列表项**直接可以播**（右下角按钮），不必先进详情页 ——
/// 「试试这条波形什么感觉」是最高频的操作，中间多一次跳转就多一次摩擦。
class WaveformLibraryPage extends ConsumerWidget {
  const WaveformLibraryPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final builtin = ref.watch(builtinWaveformPatternsProvider);
    final mine = ref.watch(waveformLibraryProvider);

    return AppScaffold(
      title: '波形库',
      actions: <Widget>[
        IconButton(
          tooltip: '新建波形',
          icon: const Icon(Icons.add),
          onPressed: () => context.goNamed(RouteNames.waveformEdit),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          const WavePlaybackBanner(),
          SectionCard(
            title: '内置波形',
            subtitle: '官方数据，逐字节核对过。点击查看帧数据与参数',
            children: <Widget>[
              for (final waveform in BuiltinWaveform.values)
                _PatternTile(
                  pattern: builtin[waveform]!,
                  footnote: waveform.description,
                ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '我的波形',
            subtitle: 'AI 生成的结果、内置波形的变体、自己捏的波形，都会出现在这里',
            trailing: TextButton(
              onPressed: () => context.goNamed(RouteNames.waveformEdit),
              child: const Text('新建', style: TextStyle(fontSize: 12)),
            ),
            children: mine.isEmpty
                ? <Widget>[
                    const EmptyState(
                      icon: Icons.waves_outlined,
                      title: '还没有保存的波形',
                      description: '点右上角「＋」自己捏一条，或在对话里让 AI 生成后保存',
                    ),
                  ]
                : <Widget>[
                    for (final pattern in mine)
                      _PatternTile(
                        pattern: pattern,
                        footnote: pattern.source == WavePatternSource.ai
                            ? 'AI 生成${pattern.seed == null ? '' : ' · seed ${pattern.seed}'}'
                            : '用户保存',
                      ),
                  ],
          ),
        ],
      ),
    );
  }
}

class _PatternTile extends ConsumerWidget {
  const _PatternTile({required this.pattern, this.footnote});

  final WavePattern pattern;
  final String? footnote;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final isPlaying = ref.watch(isPatternPlayingProvider(pattern.id));
    final controller = ref.read(wavePlaybackProvider.notifier);

    return InkWell(
      borderRadius: BorderRadius.circular(8),
      onTap: () => context.goNamed(RouteNames.waveformDetail, extra: pattern),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 8),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Text(
                    pattern.name,
                    style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 2),
                  Text(
                    '${pattern.frameCount} 帧 · ${pattern.duration.inMilliseconds}ms · '
                    '峰值 A${pattern.peakStrength(ChannelId.a)} / B${pattern.peakStrength(ChannelId.b)}',
                    style: const TextStyle(fontSize: 11, color: AppColors.neutral),
                  ),
                  if (footnote != null) ...<Widget>[
                    const SizedBox(height: 2),
                    Text(
                      footnote!,
                      style: TextStyle(
                        fontSize: 11,
                        height: 1.4,
                        color: AppColors.neutral.withValues(alpha: 0.85),
                      ),
                    ),
                  ],
                  const SizedBox(height: 6),
                  WaveformMiniChart(
                    pattern: pattern,
                    height: 56,
                    showEnvelopeOnly: true,
                    layout: WaveformChartLayout.strengthByChannel,
                  ),
                ],
              ),
            ),
            if (pattern.source != WavePatternSource.builtin)
              IconButton(
                tooltip: '编辑',
                onPressed: () => context.goNamed(RouteNames.waveformEdit, extra: pattern),
                icon: const Icon(Icons.edit_outlined, size: 18),
                color: AppColors.neutral,
              ),
            IconButton(
              tooltip: isPlaying ? '停止' : '播放',
              onPressed: pattern.frames.isEmpty
                  ? null
                  : () {
                      if (isPlaying) {
                        controller.stop(reason: '用户在波形库停止');
                      } else {
                        controller.play(pattern);
                      }
                    },
              icon: Icon(
                isPlaying ? Icons.stop_circle_outlined : Icons.play_circle_outline,
                color: isPlaying ? AppColors.danger : AppColors.info,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
