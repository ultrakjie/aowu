import 'package:dglab/core/ble/ble_transport.dart';
import 'package:dglab/core/theme/app_theme.dart';
import 'package:dglab/core/protocol/waveform_models.dart';
import 'package:dglab/features/chat/presentation/widgets/tool_call_card.dart';
import 'package:dglab/features/waveform/data/builtin_waveforms.dart';
import 'package:dglab/features/waveform/domain/waveform_synthesizer.dart';
import 'package:dglab/shared/widgets/connection_badge.dart';
import 'package:dglab/shared/widgets/waveform_mini_chart.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 共享组件的 golden 回归（docs/05 §P6）。
///
/// golden 图在 **Windows + 默认测试字体（Ahem，文字渲染为色块）** 下生成，
/// 因此对「文字内容」不敏感、对「布局 / 颜色 / 尺寸」敏感 —— 这正是
/// 回归保护想要覆盖的。换机器 / 换字体后需要 `--update-goldens` 重新生成。
///
/// 生成：`flutter test --update-goldens test/golden`
void main() {
  testWidgets('golden: WaveformMiniChart 完整曲线 + 强度包络', (tester) async {
    final pattern =
        WaveformSynthesizer.fromBuiltin(BuiltinWaveform.values.first).pattern;

    await tester.pumpWidget(
      _harness(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            SizedBox(
              width: 280,
              child: WaveformMiniChart(pattern: pattern, channel: ChannelId.a),
            ),
            const SizedBox(height: 12),
            SizedBox(
              width: 280,
              child: WaveformMiniChart(
                pattern: pattern,
                channel: ChannelId.a,
                showEnvelopeOnly: true,
                height: 40,
              ),
            ),
          ],
        ),
      ),
    );
    await expectLater(
      find.byType(Column),
      matchesGoldenFile('goldens/waveform_mini_chart.png'),
    );
  });

  testWidgets('golden: WaveformMiniChart A/B 分行（strengthByChannel）', (tester) async {
    // 手搓 12 帧：A 渐强、B 反向渐弱 —— 两通道差异一眼可辨。
    final frames = <WaveFrame>[
      for (var i = 0; i < 12; i++)
        WaveFrame(
          a: ChannelBuffer.uniform(freq: 100, strength: 20 + i * 5),
          b: ChannelBuffer.uniform(freq: 60, strength: 80 - i * 5),
        ),
    ];
    final pattern = WavePattern(
      id: 'golden_ab',
      name: 'AB 分行',
      source: WavePatternSource.manual,
      frames: List<WaveFrame>.unmodifiable(frames),
    );

    await tester.pumpWidget(
      _harness(
        SizedBox(
          key: const ValueKey('ab-chart'),
          width: 280,
          child: WaveformMiniChart(
            pattern: pattern,
            height: 64,
            showEnvelopeOnly: true,
            layout: WaveformChartLayout.strengthByChannel,
          ),
        ),
      ),
    );
    await expectLater(
      find.byKey(const ValueKey('ab-chart')),
      matchesGoldenFile('goldens/waveform_mini_chart_ab.png'),
    );
  });

  testWidgets('golden: ConnectionBadge 三态', (tester) async {
    await tester.pumpWidget(
      _harness(
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: const <Widget>[
            ConnectionBadge(status: ConnectionStatus.idle),
            ConnectionBadge(status: ConnectionStatus.connected, batteryLevel: 86),
            ConnectionBadge(status: ConnectionStatus.reconnecting),
          ],
        ),
      ),
    );
    // 呼吸动画会让「重连中」的圆点透明度随帧变化 —— 固定在动画中段。
    await tester.pump(const Duration(milliseconds: 450));
    await expectLater(
      find.byType(Column),
      matchesGoldenFile('goldens/connection_badge.png'),
    );
  });

  testWidgets('golden: ToolCallCard 三态', (tester) async {
    await tester.pumpWidget(
      _harness(
        Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: const <Widget>[
            ToolCallCard(
              toolName: 'play_waveform',
              state: ToolCallCardState.pending,
            ),
            ToolCallCard(
              toolName: 'play_waveform',
              state: ToolCallCardState.ok,
              summary: '渐强脉冲雨',
            ),
            ToolCallCard(
              toolName: 'set_strength',
              state: ToolCallCardState.fail,
              detail: '设备未连接',
            ),
          ],
        ),
      ),
    );
    await expectLater(
      find.byType(Column),
      matchesGoldenFile('goldens/tool_call_card.png'),
    );
  });
}

Widget _harness(Widget child) => MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      home: Scaffold(
        body: Center(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: child,
          ),
        ),
      ),
    );
