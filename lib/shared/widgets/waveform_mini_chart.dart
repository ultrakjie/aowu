import 'package:flutter/material.dart';

import '../../core/ble/ble_constants.dart';
import '../../core/protocol/waveform_models.dart';
import '../../core/theme/app_theme.dart';

/// 波形缩略图布局。
enum WaveformChartLayout {
  /// 单通道：上轨频率、下轨强度（`docs/04` W7 原始形态）。
  singleChannel,

  /// **按通道分行**：A/B 各占一行强度包络，行首带通道标签 ——
  /// 用于「双通道独立调参」的波形（如 A 渐强 + B 静音），一眼能看出
  /// 两个通道各自的节奏，而不是把 B 的信息完全藏掉。
  strengthByChannel,
}

/// 波形缩略图：上轨频率、下轨强度（`docs/04` W7）。
///
/// ## 为什么是 `CustomPainter` 而不是一排 `Container`
///
/// 一条 300 帧的波形如果每帧一个 Widget，光布局就要几万次 measure ——
/// 消息列表里滚动时会直接卡住。一次 `paint` 画完整条曲线是唯一可行的做法。
///
/// ## 为什么外面必须包 `RepaintBoundary`
///
/// 它会被放进**会频繁重建**的容器里（聊天气泡、列表项）。没有独立的层，
/// 任何一次兄弟节点变化都会让它跟着重绘；有它之后重绘范围被限制在自身。
/// 这一层由本组件自己提供，调用方不需要记得加。
class WaveformMiniChart extends StatelessWidget {
  const WaveformMiniChart({
    super.key,
    required this.pattern,
    this.channel = ChannelId.a,
    this.height = 64,
    this.showEnvelopeOnly = false,
    this.layout = WaveformChartLayout.singleChannel,
  });

  final WavePattern pattern;
  final ChannelId channel;
  final double height;

  /// 只画强度包络（聊天气泡里更紧凑）。
  final bool showEnvelopeOnly;

  /// 布局模式；`strengthByChannel` 时忽略 [channel]（两通道都画）。
  final WaveformChartLayout layout;

  @override
  Widget build(BuildContext context) {
    final frames = pattern.frames;
    return RepaintBoundary(
      child: SizedBox(
        height: height,
        width: double.infinity,
        child: frames.isEmpty
            ? const _EmptyChart()
            : CustomPaint(
                painter: _WaveformPainter(
                  frames: frames,
                  channel: channel,
                  showEnvelopeOnly: showEnvelopeOnly,
                  layout: layout,
                ),
              ),
      ),
    );
  }
}

class _EmptyChart extends StatelessWidget {
  const _EmptyChart();

  @override
  Widget build(BuildContext context) => Center(
        child: Text(
          '无波形数据',
          style: TextStyle(fontSize: 11, color: AppColors.neutral.withValues(alpha: 0.8)),
        ),
      );
}

class _WaveformPainter extends CustomPainter {
  const _WaveformPainter({
    required this.frames,
    required this.channel,
    required this.showEnvelopeOnly,
    required this.layout,
  });

  final List<WaveFrame> frames;
  final ChannelId channel;
  final bool showEnvelopeOnly;
  final WaveformChartLayout layout;

  static const Color _freqColor = AppColors.freq;
  static const Color _strengthColor = AppColors.info;
  static const Color _gridColor = AppColors.border;

  /// A/B 各自的行色：蓝 vs 绿，色盲友好且与频率紫区分明显。
  static const Color _channelAColor = AppColors.info;
  static const Color _channelBColor = AppColors.channelB;

  @override
  bool shouldRepaint(covariant _WaveformPainter oldDelegate) =>
      !identical(oldDelegate.frames, frames) ||
      oldDelegate.channel != channel ||
      oldDelegate.showEnvelopeOnly != showEnvelopeOnly ||
      oldDelegate.layout != layout;

  @override
  void paint(Canvas canvas, Size size) {
    final contentHeight = size.height;
    final contentWidth = size.width;
    if (contentWidth <= 0 || contentHeight <= 0) return;

    if (layout == WaveformChartLayout.strengthByChannel) {
      _paintPerChannel(canvas, size);
      return;
    }

    final showFreq = !showEnvelopeOnly;
    final rowCount = showFreq ? 2 : 1;
    final gap = rowCount == 2 ? 6.0 : 0.0;
    final rowHeight = (contentHeight - gap) / rowCount;
    if (rowHeight <= 0) return;

    final step = contentWidth / frames.length;

    if (showFreq) {
      _paintRow(
        canvas,
        size,
        rowHeight: rowHeight,
        top: 0,
        step: step,
        color: _freqColor,
        valueOf: (frame) {
          final buffer = frame.channel(channel);
          // 被作废的通道返回 0（无输出），在图上就是「贴着底」——
          // 这正是它实际的听感：没有输出。
          return (buffer.minFreq - WaveFreqRange.min) / (WaveFreqRange.max - WaveFreqRange.min);
        },
      );
      _paintGridLine(canvas, size, top: rowHeight + gap / 2);
    }

    _paintRow(
      canvas,
      size,
      rowHeight: rowHeight,
      top: showFreq ? rowHeight + gap : 0,
      step: step,
      color: _strengthColor,
      valueOf: (frame) => frame.channel(channel).peakStrength / WaveStrengthRange.max,
    );
  }

  /// strengthByChannel 布局：A/B 各一行强度包络 + 行首通道标签。
  void _paintPerChannel(Canvas canvas, Size size) {
    const rowCount = 2;
    const gap = 5.0;
    final rowHeight = (size.height - gap * (rowCount - 1)) / rowCount;
    if (rowHeight <= 0) return;
    final step = size.width / frames.length;

    for (var i = 0; i < ChannelId.values.length; i++) {
      final id = ChannelId.values[i];
      final color = id == ChannelId.a ? _channelAColor : _channelBColor;
      final top = i * (rowHeight + gap);
      _paintRow(
        canvas,
        size,
        rowHeight: rowHeight,
        top: top,
        step: step,
        color: color,
        valueOf: (frame) => frame.channel(id).peakStrength / WaveStrengthRange.max,
      );
      _paintChannelLabel(canvas, id, top: top, color: color);
      if (i != rowCount - 1) {
        _paintGridLine(canvas, size, top: top + rowHeight + gap / 2);
      }
    }
  }

  /// 行首「A」/「B」标签：小字叠在行左上角，底色用行色描边圆角矩形，
  /// 保证深浅曲线上都读得清。
  void _paintChannelLabel(Canvas canvas, ChannelId id,
      {required double top, required Color color}) {
    final textPainter = TextPainter(
      text: TextSpan(
        text: id.label,
        style: const TextStyle(
          fontSize: 9,
          height: 1.0,
          fontWeight: FontWeight.w700,
          color: AppColors.textPrimary,
        ),
      ),
      textDirection: TextDirection.ltr,
    )..layout();
    const padH = 3.0;
    final rect = Rect.fromLTWH(1.5, top + 1.5, textPainter.width + padH * 2, textPainter.height + 3);
    canvas.drawRRect(
      RRect.fromRectAndRadius(rect, const Radius.circular(3)),
      Paint()..color = color.withValues(alpha: 0.85),
    );
    textPainter.paint(canvas, Offset(rect.left + padH, rect.top + 1.5));
  }

  /// 画一条归一化到 0–1 的曲线。用面积填充而不是折线：
  /// 强度包络的「浓淡」与体感更接近，缩略图尺寸下一眼就能分辨。
  void _paintRow(
    Canvas canvas,
    Size size, {
    required double rowHeight,
    required double top,
    required double step,
    required Color color,
    required double Function(WaveFrame frame) valueOf,
  }) {
    final baseline = top + rowHeight;
    final path = Path()..moveTo(0, baseline);
    var anyOutput = false;

    for (var i = 0; i < frames.length; i++) {
      final value = valueOf(frames[i]).clamp(0.0, 1.0);
      if (value > 0.001) anyOutput = true;
      final x = i * step;
      final y = baseline - value * rowHeight;
      path.lineTo(x, y);
      path.lineTo(x + step, y);
    }
    path.lineTo(size.width, baseline);
    path.close();

    final fill = Paint()
      ..style = PaintingStyle.fill
      ..color = color.withValues(alpha: anyOutput ? 0.22 : 0.06);
    canvas.drawPath(path, fill);

    final stroke = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2
      ..color = color.withValues(alpha: anyOutput ? 0.9 : 0.3);
    canvas.drawPath(path, stroke);
  }

  void _paintGridLine(Canvas canvas, Size size, {required double top}) {
    final paint = Paint()
      ..color = _gridColor
      ..strokeWidth = 0.6;
    canvas.drawLine(Offset(0, top), Offset(size.width, top), paint);
  }
}
