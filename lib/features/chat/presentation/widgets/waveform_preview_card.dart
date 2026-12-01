import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/protocol/waveform_models.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../providers/ai_waveforms.dart';
import '../../../../shared/widgets/waveform_mini_chart.dart';

/// 对话气泡内的 AI 波形预览卡：缩略图 + 「保存到我的波形」。
///
/// ## 设计要点
///
/// - **不依赖设备**：pattern 来自会话级注册表（`aiWaveformsProvider`），
///   未连接设备时生成的波形照样能预览、能保存 —— 这正是本卡片存在的目的。
/// - **保存经 wiring 出口**：波形库控制器住在 waveform feature，
///   chat 只认 `saveToLibraryActionProvider` 的闭包（红线 1）。
/// - 保存后按钮变「已保存」态（按 pattern.id 查库），防重复点击。
class WaveformPreviewCard extends ConsumerStatefulWidget {
  const WaveformPreviewCard({super.key, required this.pattern});

  final WavePattern pattern;

  @override
  ConsumerState<WaveformPreviewCard> createState() => _WaveformPreviewCardState();
}

class _WaveformPreviewCardState extends ConsumerState<WaveformPreviewCard> {
  bool _justSaved = false;

  @override
  Widget build(BuildContext context) {
    final pattern = widget.pattern;
    final saved = _justSaved ||
        ref.watch(savedWaveformIdsProvider).contains(pattern.id);
    final durationS = (pattern.frames.length * 0.1).toStringAsFixed(1);

    return Container(
      margin: const EdgeInsets.only(top: 6, bottom: 4),
      padding: const EdgeInsets.all(8),
      decoration: BoxDecoration(
        color: AppColors.neutralFill,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(Icons.waves, size: 13, color: AppColors.info),
              const SizedBox(width: 4),
              Expanded(
                child: Text(
                  pattern.name,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                ),
              ),
              Text(
                '${pattern.frames.length} 帧 · ${durationS}s',
                style: const TextStyle(fontSize: 10, color: AppColors.neutral),
              ),
            ],
          ),
          const SizedBox(height: 6),
          WaveformMiniChart(
            pattern: pattern,
            height: 64,
            showEnvelopeOnly: true,
            layout: WaveformChartLayout.strengthByChannel,
          ),
          const SizedBox(height: 6),
          SizedBox(
            height: 28,
            child: saved
                ? const Align(
                    alignment: Alignment.centerLeft,
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: <Widget>[
                        Icon(Icons.check_circle_outline, size: 14, color: AppColors.success),
                        SizedBox(width: 4),
                        Text(
                          '已在我的波形',
                          style: TextStyle(fontSize: 11, color: AppColors.success),
                        ),
                      ],
                    ),
                  )
                : OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      padding: const EdgeInsets.symmetric(horizontal: 10),
                      minimumSize: const Size(0, 28),
                      side: const BorderSide(color: AppColors.info),
                    ),
                    onPressed: _save,
                    icon: const Icon(Icons.bookmark_add_outlined, size: 14),
                    label: const Text(
                      '保存到我的波形',
                      style: TextStyle(fontSize: 11),
                    ),
                  ),
          ),
        ],
      ),
    );
  }

  Future<void> _save() async {
    final added = await ref.read(saveToLibraryActionProvider)(widget.pattern);
    // 重复保存（库中已有同 id）也落到「已保存」态 —— 对用户来说目标已达成。
    if (mounted) setState(() => _justSaved = added || _justSaved);
  }
}
