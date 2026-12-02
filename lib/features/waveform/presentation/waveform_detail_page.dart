import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/protocol/coyote_frame_codec.dart';
import '../../../core/protocol/waveform_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../core/utils/hex.dart';
import '../../../providers/app_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/info_row.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';
import '../domain/waveform_synthesizer.dart';
import '../providers/waveform_providers.dart';
import 'widgets/playback_controls.dart';

/// 波形详情：预览 · 播放控制 · 参数 · 逐帧 HEX · 另存为变体。
///
/// ## 为什么要把逐帧 HEX 显示出来
///
/// 波形出问题时的现象只有一种：「感觉不对」。而「不对」可能是频率、强度、
/// 帧数、通道映射中的任何一个 —— 只看一条曲线图无法判断。
/// 把每帧编码后的字节摆出来，就能和协议文档的样例逐字节对比，
/// 也能在真机联调时一眼看出「我以为是 20，实际发出去的是 12」。
class WaveformDetailPage extends ConsumerWidget {
  const WaveformDetailPage({super.key, this.pattern, this.patternId});

  /// 由列表页通过 `extra` 传入。
  final WavePattern? pattern;

  /// 深链场景下按 id 解析。
  final String? patternId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final resolved = _resolve(ref);
    if (resolved == null) {
      return AppScaffold(
        title: '波形详情',
        body: EmptyState(
          icon: Icons.waves_outlined,
          title: '找不到这条波形',
          description: patternId == null ? '缺少波形参数' : 'id: $patternId',
        ),
      );
    }

    final fromLibrary = ref.watch(waveformLibraryProvider).any((p) => p.id == resolved.id);

    return AppScaffold(
      title: resolved.name,
      actions: <Widget>[
        if (fromLibrary)
          IconButton(
            tooltip: '删除',
            icon: const Icon(Icons.delete_outline),
            onPressed: () async {
              final confirmed = await ConfirmDialog.show(
                context,
                title: '删除波形',
                message: '删除后不可恢复。正在播放的波形需要先停止。',
                confirmLabel: '删除',
                destructive: true,
              );
              if (!confirmed) return;
              ref.read(wavePlaybackProvider.notifier).stop(reason: '波形已删除');
              ref.read(waveformLibraryProvider.notifier).remove(resolved.id);
              if (context.mounted) Navigator.of(context).maybePop();
            },
          ),
      ],
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: <Widget>[
          const WavePlaybackBanner(),
          SectionCard(
            title: '预览',
            subtitle: '上轨为波形频率编码值（10–240），下轨为波形强度（0–100）',
            children: <Widget>[
              WaveChannelPreviews(pattern: resolved),
            ],
          ),
          const SizedBox(height: 12),
          PlaybackControls(pattern: resolved),
          const SizedBox(height: 12),
          _ParameterCard(pattern: resolved),
          const SizedBox(height: 12),
          _FrameHexCard(pattern: resolved),
          const SizedBox(height: 12),
          PrimaryButton(
            label: '编辑参数',
            icon: Icons.tune,
            variant: PrimaryButtonVariant.secondary,
            onPressed: () => context.goNamed(RouteNames.waveformEdit, extra: resolved),
          ),
          const SizedBox(height: 8),
          PrimaryButton(
            label: '另存为变体',
            icon: Icons.content_copy_outlined,
            variant: PrimaryButtonVariant.secondary,
            onPressed: () {
              final spec = WaveformSynthesizer.inferSpec(resolved);
              final outcome = WaveformSynthesizer.synthesize(
                spec.copyWith(name: '${resolved.name} 变体'),
                guard: ref.read(safetyGuardProvider),
              );
              ref.read(waveformLibraryProvider.notifier).add(
                    outcome.pattern.copyWith(description: '由「${resolved.name}」推断出的可调参数版本'),
                  );
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(
                  content: Text(
                    '已按推断参数生成「${outcome.pattern.name}」并存入波形库'
                    '${outcome.clamped ? '（强度已按上限削减）' : ''}',
                  ),
                ),
              );
            },
          ),
        ],
      ),
    );
  }

  WavePattern? _resolve(WidgetRef ref) {
    final direct = pattern;
    if (direct != null) return direct;
    final id = patternId;
    if (id == null) return null;
    for (final candidate in ref.watch(waveformLibraryProvider)) {
      if (candidate.id == id) return candidate;
    }
    for (final candidate in ref.watch(builtinWaveformPatternsProvider).values) {
      if (candidate.id == id) return candidate;
    }
    return null;
  }
}

class _ParameterCard extends StatelessWidget {
  const _ParameterCard({required this.pattern});

  final WavePattern pattern;

  @override
  Widget build(BuildContext context) {
    final sourceLabel = switch (pattern.source) {
      WavePatternSource.builtin => '官方内置',
      WavePatternSource.ai => 'AI 生成',
      WavePatternSource.manual => '用户保存',
    };
    final activeChannels = ChannelId.values
        .where((id) => pattern.peakStrength(id) > 0)
        .map((id) => id.label)
        .toList();

    return SectionCard(
      title: '参数',
      children: <Widget>[
        InfoRow(label: '帧数', value: '${pattern.frameCount} 帧'),
        InfoRow(label: '时长', value: '${pattern.duration.inMilliseconds} ms'),
        InfoRow(label: '来源', value: sourceLabel),
        InfoRow(label: '随机种子', value: pattern.seed?.toString() ?? '-', monospace: true),
        InfoRow(label: '输出通道', value: activeChannels.isEmpty ? '全静音' : activeChannels.join(' + ')),
        InfoRow(label: 'A 峰值强度', value: '${pattern.peakStrength(ChannelId.a)}'),
        InfoRow(label: 'B 峰值强度', value: '${pattern.peakStrength(ChannelId.b)}'),
      ],
    );
  }
}

/// 逐帧 HEX。默认只铺前 [visibleFrames] 帧 —— 300 帧的波形全铺出来
/// 只会让页面变成一根无限长的柱子，而前若干帧足以核对编码是否正确。
class _FrameHexCard extends StatefulWidget {
  const _FrameHexCard({required this.pattern});

  static const int visibleFrames = 60;

  final WavePattern pattern;

  @override
  State<_FrameHexCard> createState() => _FrameHexCardState();
}

class _FrameHexCardState extends State<_FrameHexCard> {
  bool _showAll = false;

  @override
  Widget build(BuildContext context) {
    final frames = widget.pattern.frames;
    final limit = _showAll ? frames.length : _FrameHexCard.visibleFrames.clamp(0, frames.length);

    return SectionCard(
      title: '帧数据（B0 波形段）',
      subtitle: '每帧 20 字节 B0 中，A 通道占 [4..11]、B 通道占 [12..19]',
      children: <Widget>[
        for (var i = 0; i < limit; i++) _FrameRow(index: i, frame: frames[i]),
        if (frames.length > limit)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: TextButton(
              onPressed: () => setState(() => _showAll = true),
              child: Text('展开剩余 ${frames.length - limit} 帧'),
            ),
          ),
      ],
    );
  }
}

class _FrameRow extends StatelessWidget {
  const _FrameRow({required this.index, required this.frame});

  final int index;
  final WaveFrame frame;

  @override
  Widget build(BuildContext context) {
    final bytes = CoyoteFrameCodec.encodeB0(B0Payload(wave: frame));
    final a = HexUtil.toHex(bytes.sublist(4, 12));
    final b = HexUtil.toHex(bytes.sublist(12, 20));
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 1.5),
      child: Row(
        children: <Widget>[
          SizedBox(
            width: 34,
            child: Text(
              '#$index',
              style: const TextStyle(fontSize: 10, color: AppColors.neutral),
            ),
          ),
          Expanded(
            child: Text(
              'A $a',
              style: TextStyle(
                fontSize: 10,
                fontFamily: AppColors.mono,
                color: frame.a.isSilenced ? AppColors.neutral : AppColors.textPrimary,
              ),
            ),
          ),
          Expanded(
            child: Text(
              'B $b',
              style: TextStyle(
                fontSize: 10,
                fontFamily: AppColors.mono,
                color: frame.b.isSilenced ? AppColors.neutral : AppColors.textPrimary,
              ),
            ),
          ),
        ],
      ),
    );
  }
}
