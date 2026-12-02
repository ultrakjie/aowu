import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ble/ble_constants.dart';
import '../../../core/protocol/waveform_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/info_row.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../shared/widgets/waveform_mini_chart.dart';
import '../domain/wave_spec.dart';
import '../domain/waveform_synthesizer.dart';
import '../providers/waveform_providers.dart';

/// 自定义波形编辑器（新建 / 修改已有）。
///
/// ## 为什么是「强度关键点」而不是逐帧画布
///
/// 一条波形最多 300 帧，逐帧编辑在人手机上不可用（8 个数字 × 300 行）。
/// 而用户真正想表达的是**包络**：「从 30 慢慢涨到 85，最后收一下」——
/// 用等间距的若干强度关键点线性插值，既够表达力，又能一眼看懂。
///
/// 关键点**等分**整段时长（4 个点 = 0% / 33% / 66% / 100%），
/// 不允许自由拖动时间轴：那会把「调强度」变成「调两件事」，
/// 而后者需要的是真正的曲线编辑器，不是这个页面该承担的范围。
///
/// ## 频率为什么只有一个值
///
/// 绝大多数自定义需求是「形状变化」而不是「频率漂移」。一个恒定频率 + 包络
/// 已经能覆盖「渐强 / 脉冲感 / 一波一波」的直觉；需要频率轨迹时用 AI 生成，
/// 那条路径的 spec 表达能力比手动编辑器强得多。
class WaveformEditorPage extends ConsumerStatefulWidget {
  const WaveformEditorPage({super.key, this.pattern});

  /// 要编辑的波形；`null` 表示新建。
  final WavePattern? pattern;

  @override
  ConsumerState<WaveformEditorPage> createState() => _WaveformEditorPageState();
}

class _WaveformEditorPageState extends ConsumerState<WaveformEditorPage> {
  static const int _pointCount = 4;
  static const List<double> _pointRatios = <double>[0, 1 / 3, 2 / 3, 1];

  late final TextEditingController _name;
  late double _seconds;
  late bool _enabledA;
  late bool _enabledB;
  late int _freqA;
  late int _freqB;
  late List<int> _pointsA;
  late List<int> _pointsB;
  bool _saving = false;

  bool get _isEditing => widget.pattern != null;

  @override
  void initState() {
    super.initState();
    final source = widget.pattern;
    _name = TextEditingController(text: source?.name ?? '我的波形');
    _seconds = ((source?.duration.inMilliseconds ?? 2000) / 1000).clamp(1.0, 30.0);
    _enabledA = source == null || source.peakStrength(ChannelId.a) > 0;
    _enabledB = source == null || source.peakStrength(ChannelId.b) > 0;
    _freqA = _inferFreq(source, ChannelId.a);
    _freqB = _inferFreq(source, ChannelId.b);
    _pointsA = _inferPoints(source, ChannelId.a);
    _pointsB = _inferPoints(source, ChannelId.b);
  }

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final spec = _buildSpec();
    final outcome = WaveformSynthesizer.synthesize(spec, guard: ref.read(safetyGuardProvider));

    return AppScaffold(
      title: _isEditing ? '编辑波形' : '新建波形',
      actions: <Widget>[
        TextButton(
          onPressed: _saving ? null : () => _save(spec),
          child: const Text('保存'),
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: <Widget>[
          SectionCard(
            title: '基本信息',
            children: <Widget>[
              TextField(
                controller: _name,
                maxLength: 24,
                decoration: const InputDecoration(
                  labelText: '名称',
                  isDense: true,
                  border: OutlineInputBorder(),
                  counterText: '',
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              _LabeledSlider(
                label: '时长',
                value: _seconds,
                min: 1,
                max: 30,
                divisions: 58,
                display: '${_seconds.toStringAsFixed(1)} 秒',
                onChanged: (v) => setState(() => _seconds = v),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _ChannelEditor(
            label: 'A 通道',
            color: AppColors.channelA,
            enabled: _enabledA,
            onEnabledChanged: (v) => setState(() => _enabledA = v),
            freq: _freqA,
            onFreqChanged: (v) => setState(() => _freqA = v),
            points: _pointsA,
            onPointChanged: (index, value) => setState(() => _pointsA = _replace(_pointsA, index, value)),
            ratios: _pointRatios,
            seconds: _seconds,
          ),
          const SizedBox(height: 12),
          _ChannelEditor(
            label: 'B 通道',
            color: AppColors.channelB,
            enabled: _enabledB,
            onEnabledChanged: (v) => setState(() => _enabledB = v),
            freq: _freqB,
            onFreqChanged: (v) => setState(() => _freqB = v),
            points: _pointsB,
            onPointChanged: (index, value) => setState(() => _pointsB = _replace(_pointsB, index, value)),
            ratios: _pointRatios,
            seconds: _seconds,
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '预览',
            subtitle: outcome.clamped
                ? '强度峰值已按当前安全上限削减 —— 保存的是削减后的结果'
                : '上轨为频率编码值，下轨为波形强度',
            children: <Widget>[
              WaveformMiniChart(
                pattern: outcome.pattern,
                height: 96,
                layout: WaveformChartLayout.strengthByChannel,
              ),
              const SizedBox(height: 8),
              InfoRow(label: '帧数', value: '${outcome.pattern.frames.length} 帧'),
              InfoRow(label: '峰值 A', value: '${outcome.pattern.peakStrength(ChannelId.a)}'),
              InfoRow(label: '峰值 B', value: '${outcome.pattern.peakStrength(ChannelId.b)}'),
            ],
          ),
          const SizedBox(height: 16),
          PrimaryButton(
            label: _saving ? '保存中…' : (_isEditing ? '保存修改' : '保存到波形库'),
            icon: Icons.save_outlined,
            expanded: true,
            onPressed: _saving ? null : () => _save(spec),
          ),
          const SizedBox(height: 8),
          const Text(
            '保存后可以在对话里让 AI 直接播放它（它会出现在「我的波形」列表里）。',
            style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
          ),
        ],
      ),
    );
  }

  // ------------------------------------------------------------ 保存

  Future<void> _save(WaveSpec spec) async {
    final outcome = WaveformSynthesizer.synthesize(spec, guard: ref.read(safetyGuardProvider));
    final pattern = outcome.pattern.copyWith(
      // 编辑时沿用原 id → 同 id 覆盖（波形库的 add 是 upsert）。
      id: widget.pattern?.id,
      source: WavePatternSource.manual,
      description: _isEditing ? '手动编辑' : '手动创建',
    );

    setState(() => _saving = true);
    await ref.read(waveformLibraryProvider.notifier).add(pattern);
    if (!mounted) return;
    setState(() => _saving = false);

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          '已保存「${pattern.name}」'
          '${outcome.clamped ? '（强度已按上限削减）' : ''}',
        ),
      ),
    );
    Navigator.of(context).maybePop();
  }

  // ------------------------------------------------------------ 规格构造

  WaveSpec _buildSpec() {
    final frames = (_seconds * 1000 / WaveSpecLimits.frameMs).ceil().clamp(1, WaveSpecLimits.maxFrames);
    final durationMs = frames * WaveSpecLimits.frameMs;
    final name = _name.text.trim();

    return WaveSpec(
      kind: WaveSpecKind.spec,
      name: name.isEmpty ? '我的波形' : name,
      seed: 0,
      durationMs: durationMs,
      channels: <ChannelId, ChannelSpec>{
        if (_enabledA)
          ChannelId.a: ChannelSpec(
            strength: CurveSpec.keyframes(_sample(_pointsA, frames)),
            freq: CurveSpec(type: CurveType.plateau, value: _freqA),
          ),
        if (_enabledB)
          ChannelId.b: ChannelSpec(
            strength: CurveSpec.keyframes(_sample(_pointsB, frames)),
            freq: CurveSpec(type: CurveType.plateau, value: _freqB),
          ),
      },
    );
  }

  /// 把等间距关键点线性插值成逐帧值（`CurveType.keyframes` 语义：每帧取一个）。
  List<int> _sample(List<int> points, int frames) {
    if (points.isEmpty) return List<int>.filled(frames, 0);
    if (points.length == 1) return List<int>.filled(frames, points.first);

    return <int>[
      for (var i = 0; i < frames; i++)
        () {
          final t = frames == 1 ? 0.0 : i / (frames - 1);
          final position = t * (points.length - 1);
          final index = position.floor().clamp(0, points.length - 2);
          final fraction = position - index;
          final value = points[index] + (points[index + 1] - points[index]) * fraction;
          return value.round().clamp(WaveStrengthRange.min, WaveStrengthRange.max);
        }(),
    ];
  }

  static List<int> _replace(List<int> values, int index, int value) {
    final next = List<int>.of(values);
    next[index] = value.clamp(WaveStrengthRange.min, WaveStrengthRange.max);
    return next;
  }

  /// 从已有波形反推关键点强度（按位置采样逐帧峰值）。
  List<int> _inferPoints(WavePattern? pattern, ChannelId channel) {
    if (pattern == null || pattern.frames.isEmpty) {
      return <int>[30, 50, 70, 85];
    }
    final frames = pattern.frames;
    return <int>[
      for (var i = 0; i < _pointCount; i++)
        _peakAt(frames[(i * (frames.length - 1) / (_pointCount - 1)).round()], channel),
    ];
  }

  int _peakAt(WaveFrame frame, ChannelId channel) {
    final buffer = channel == ChannelId.a ? frame.a : frame.b;
    if (buffer.isSilenced || buffer.segments.isEmpty) return 0;
    return buffer.segments.map((s) => s.strength).reduce((a, b) => a > b ? a : b);
  }

  int _inferFreq(WavePattern? pattern, ChannelId channel) {
    if (pattern == null || pattern.frames.isEmpty) return 60;
    final buffer = channel == ChannelId.a ? pattern.frames.first.a : pattern.frames.first.b;
    if (buffer.isSilenced || buffer.segments.isEmpty) return 60;
    final sum = buffer.segments.fold<int>(0, (acc, s) => acc + s.freq);
    final average = sum ~/ buffer.segments.length;
    return average.clamp(WaveFreqRange.min, WaveFreqRange.max);
  }
}

// ---------------------------------------------------------------- 子组件

class _ChannelEditor extends StatelessWidget {
  const _ChannelEditor({
    required this.label,
    required this.color,
    required this.enabled,
    required this.onEnabledChanged,
    required this.freq,
    required this.onFreqChanged,
    required this.points,
    required this.onPointChanged,
    required this.ratios,
    required this.seconds,
  });

  final String label;
  final Color color;
  final bool enabled;
  final ValueChanged<bool> onEnabledChanged;
  final int freq;
  final ValueChanged<int> onFreqChanged;
  final List<int> points;
  final void Function(int index, int value) onPointChanged;
  final List<double> ratios;
  final double seconds;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      title: label,
      trailing: Switch(
        value: enabled,
        onChanged: onEnabledChanged,
      ),
      children: <Widget>[
        if (!enabled)
          const Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              '该通道保持静音',
              style: TextStyle(fontSize: 12, color: AppColors.neutral),
            ),
          )
        else ...<Widget>[
          _LabeledSlider(
            label: '频率',
            value: freq.toDouble(),
            min: WaveFreqRange.min.toDouble(),
            max: WaveFreqRange.max.toDouble(),
            divisions: WaveFreqRange.max - WaveFreqRange.min,
            display: '$freq · ${_freqHint(freq)}',
            onChanged: (v) => onFreqChanged(v.round()),
          ),
          const SizedBox(height: 8),
          const Text(
            '强度包络（从左到右 = 从开始到结束）',
            style: TextStyle(fontSize: 11, color: AppColors.neutral),
          ),
          const SizedBox(height: 6),
          for (var i = 0; i < points.length; i++)
            _PointRow(
              timeLabel: '${(ratios[i] * seconds).toStringAsFixed(1)}s',
              value: points[i],
              color: color,
              onChanged: (v) => onPointChanged(i, v),
            ),
        ],
      ],
    );
  }

  static String _freqHint(int freq) {
    if (freq <= 40) return '很密（刺痛感）';
    if (freq <= 80) return '偏密';
    if (freq <= 140) return '中等';
    if (freq <= 200) return '偏疏（节拍感）';
    return '很疏（敲击感）';
  }
}

class _PointRow extends StatelessWidget {
  const _PointRow({
    required this.timeLabel,
    required this.value,
    required this.color,
    required this.onChanged,
  });

  final String timeLabel;
  final int value;
  final Color color;
  final ValueChanged<int> onChanged;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        SizedBox(
          width: 38,
          child: Text(
            timeLabel,
            style: const TextStyle(fontSize: 11, color: AppColors.neutral),
          ),
        ),
        Expanded(
          child: SliderTheme(
            data: SliderTheme.of(context).copyWith(
              trackHeight: 3,
              thumbShape: const RoundSliderThumbShape(enabledThumbRadius: 7),
              overlayShape: const RoundSliderOverlayShape(overlayRadius: 14),
            ),
            child: Slider(
              value: value.toDouble(),
              min: WaveStrengthRange.min.toDouble(),
              max: WaveStrengthRange.max.toDouble(),
              divisions: WaveStrengthRange.max - WaveStrengthRange.min,
              activeColor: color,
              onChanged: (v) => onChanged(v.round()),
            ),
          ),
        ),
        SizedBox(
          width: 28,
          child: Text(
            '$value',
            textAlign: TextAlign.right,
            style: const TextStyle(fontSize: 12, fontFamily: AppColors.mono),
          ),
        ),
      ],
    );
  }
}

class _LabeledSlider extends StatelessWidget {
  const _LabeledSlider({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String display;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(label, style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            Text(
              display,
              style: const TextStyle(fontSize: 12, fontFamily: AppColors.mono, color: AppColors.info),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
