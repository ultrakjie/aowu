import 'package:flutter/material.dart';

import '../../core/ble/ble_constants.dart';
import '../../core/protocol/coyote_frame_codec.dart';
import '../../core/protocol/freq_compressor.dart';
import '../../core/protocol/strength_parse_mode.dart';
import '../../core/protocol/waveform_models.dart';
import '../../core/theme/app_theme.dart';
import '../../core/utils/hex.dart';
import '../widgets/app_scaffold.dart';
import '../widgets/info_row.dart';
import '../widgets/section_card.dart';

/// 协议层自检页。
///
/// P1 阶段它是应用入口，用于在无设备、无密钥的环境下做一次端到端自检；
/// 现在退居为**可随时打开的诊断页**（设备页 → 右上角菜单 → 协议自检）。
///
/// 保留它的价值很实在：真机上「波形不对」这类问题，第一步就是把期望字节与实际
/// 字节摆在一起看。删掉它会把这一步变成一次重新编译。
class ProtocolSelfCheckPage extends StatelessWidget {
  const ProtocolSelfCheckPage({super.key});

  /// 协议文档样例 1 的期望 HEX。
  static const String _expectedSampleHex = 'B00000000A0A0A0A000A141E0000000000000065';

  /// 样例 1：不修改强度，A 通道连续输出波形（B 通道静音）。
  static B0Payload get _sample => B0Payload(
        wave: WaveFrame(
          a: ChannelBuffer.envelope(freq: 10, strengths: const [0, 10, 20, 30]),
          b: ChannelBuffer.muted,
        ),
      );

  @override
  Widget build(BuildContext context) {
    final b0 = CoyoteFrameCodec.encodeB0(_sample);
    final actualHex = HexUtil.toHex(b0);
    final passed = actualHex == _expectedSampleHex;
    final bf = CoyoteFrameCodec.encodeBF(const BFConfig());
    final zero = CoyoteFrameCodec.encodeB0(B0Payload.zeroStrength);

    return AppScaffold(
      title: '协议层自检',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 32),
        children: [
          _StatusBanner(passed: passed, expected: _expectedSampleHex, actual: actualHex, frameLength: b0.length),
          const SizedBox(height: 14),
          SectionCard(
            title: 'B0 帧（20 字节）',
            children: [
              InfoRow(label: 'HEAD', value: HexUtil.toSpacedHex(b0.sublist(0, 1)), monospace: true),
              InfoRow(
                label: '序列号 / mode',
                value: 'seq=${b0[1] >> 4}  mode=0b${(b0[1] & 0x0F).toRadixString(2).padLeft(4, '0')}',
                monospace: true,
              ),
              InfoRow(label: 'A / B 强度设定值', value: '${b0[2]} / ${b0[3]}', monospace: true),
              InfoRow(label: 'A 波形频率 ×4', value: HexUtil.toSpacedHex(b0.sublist(4, 8)), monospace: true),
              InfoRow(label: 'A 波形强度 ×4', value: HexUtil.toSpacedHex(b0.sublist(8, 12)), monospace: true),
              InfoRow(label: 'B 波形频率 ×4', value: HexUtil.toSpacedHex(b0.sublist(12, 16)), monospace: true),
              InfoRow(label: 'B 波形强度 ×4', value: HexUtil.toSpacedHex(b0.sublist(16, 20)), monospace: true),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: 'BF 帧（7 字节）',
            children: [
              InfoRow(label: '原始字节', value: HexUtil.toSpacedHex(bf), monospace: true),
              InfoRow(
                label: '含义',
                value: '软上限 ${bf[1]}/${bf[2]}，平衡 ${bf[3]}/${bf[4]}/${bf[5]}/${bf[6]}',
              ),
              const InfoRow(
                label: '注意',
                value: '写入即生效且无返回，每次重连必须重写',
                valueColor: AppColors.warn,
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '双通道归零帧（急停 / 重连初始态）',
            tone: SectionTone.danger,
            children: [
              InfoRow(label: '原始字节', value: HexUtil.toSpacedHex(zero), monospace: true),
              const InfoRow(label: '含义', value: 'mode=0b1111，两通道设定值 0'),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '频率压缩（人读值 → 设备值）',
            children: [
              for (final v in const <int>[10, 100, 101, 600, 601, 1000])
                InfoRow(
                  label: '$v ms',
                  value: '→ ${FreqCompressor.compress(v)}   ${FreqCompressor.label(FreqCompressor.compress(v))}',
                  monospace: true,
                ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '强度解读方式（A 取高 2 位，B 取低 2 位）',
            children: [
              for (final mode in StrengthParseMode.values)
                InfoRow(
                  label: '0b${mode.bits.toRadixString(2).padLeft(2, '0')}',
                  value: mode.name,
                  monospace: true,
                ),
            ],
          ),
        ],
      ),
    );
  }
}

class _StatusBanner extends StatelessWidget {
  const _StatusBanner({
    required this.passed,
    required this.expected,
    required this.actual,
    required this.frameLength,
  });

  final bool passed;
  final String expected;
  final String actual;
  final int frameLength;

  @override
  Widget build(BuildContext context) {
    final color = passed ? AppColors.success : AppColors.danger;
    final fill = passed ? AppColors.successFill : AppColors.dangerFill;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: fill,
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${passed ? '通过' : '失败'} · 协议编码自检（文档样例 1）',
            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: color),
          ),
          const SizedBox(height: 8),
          for (final line in <String>[
            '期望  $expected',
            '实际  $actual',
            '帧长  $frameLength 字节（协议要求 ${CoyoteFrameLength.b0}）',
          ])
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 1),
              child: Text(
                line,
                style: const TextStyle(fontSize: 11, fontFamily: AppColors.mono, height: 1.6),
              ),
            ),
        ],
      ),
    );
  }
}
