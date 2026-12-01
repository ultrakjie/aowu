import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/ble/ble_constants.dart';
import '../../../../core/protocol/coyote_frame_codec.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../core/utils/hex.dart';
import '../../../../providers/app_providers.dart';
import '../../../../shared/widgets/confirm_dialog.dart';
import '../../../../shared/widgets/info_row.dart';
import '../../../../shared/widgets/labeled_text_field.dart';
import '../../../../shared/widgets/primary_button.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../providers/device_providers.dart';

/// BF 配置面板：软上限 + 波形平衡参数 + 「写入设备」。
///
/// ## 为什么两组参数放在同一张卡、共用一个写入按钮
///
/// 因为协议里它们**本来就是同一个 7 字节帧**（B0 是 20 字节，BF 是 7 字节）：
/// `BF | 软上限A | 软上限B | 频率平衡A | 频率平衡B | 强度平衡A | 强度平衡B`。
/// 拆成两次写入 = 发两个 BF 帧，第二个会覆盖第一个 ——
/// 表面上是两个独立设置，实际上是「后点的那个赢」。合并成一个按钮之后，
/// 「一次写入 = 一个帧」这件事在 UI 上就是可见的。
///
/// ## 为什么输入框不即时生效
///
/// 输入「120」的过程中会经过 `1` 和 `12`。若每次 `onChanged` 都往设备写，
/// 设备的软上限会在几十毫秒内经历 1 → 12 → 120 三次变更，而 BF **无返回值**，
/// 我们无法知道最终落在哪个值上。因此这里采用「改完 → 点写入 → 确认」三步，
/// 并在写之前把将要写入的字节展示出来。
///
/// ## 为什么写入前要确认
///
/// 这是全应用唯一会**持久改变设备安全行为**的操作：软上限写小会让设备出力不足，
/// 写大意味着物理滚轮可以推得更高。而且写完之后 App 侧无法读回校验，
/// 唯一的纠错手段是「再写一次」—— 值得一次确认。
class BfConfigPanel extends ConsumerStatefulWidget {
  const BfConfigPanel({super.key});

  @override
  ConsumerState<BfConfigPanel> createState() => _BfConfigPanelState();
}

class _BfConfigPanelState extends ConsumerState<BfConfigPanel> {
  late final TextEditingController _limitA;
  late final TextEditingController _limitB;
  late final TextEditingController _freqA;
  late final TextEditingController _freqB;
  late final TextEditingController _strengthA;
  late final TextEditingController _strengthB;

  bool _writing = false;

  @override
  void initState() {
    super.initState();
    final config = ref.read(bfConfigProvider);
    _limitA = TextEditingController(text: '${config.softLimitA}');
    _limitB = TextEditingController(text: '${config.softLimitB}');
    _freqA = TextEditingController(text: '${config.freqBalanceA}');
    _freqB = TextEditingController(text: '${config.freqBalanceB}');
    _strengthA = TextEditingController(text: '${config.strengthBalanceA}');
    _strengthB = TextEditingController(text: '${config.strengthBalanceB}');
  }

  @override
  void dispose() {
    for (final controller in <TextEditingController>[_limitA, _limitB, _freqA, _freqB, _strengthA, _strengthB]) {
      controller.dispose();
    }
    super.dispose();
  }

  /// 从输入框读出当前想写入的配置。空值/非数字回落为 0，再按值域夹紧。
  BFConfig get _pending => BFConfig(
        softLimitA: _read(_limitA, min: ChannelStrengthRange.min, max: ChannelStrengthRange.max),
        softLimitB: _read(_limitB, min: ChannelStrengthRange.min, max: ChannelStrengthRange.max),
        freqBalanceA: _read(_freqA, min: BalanceRange.min, max: BalanceRange.max),
        freqBalanceB: _read(_freqB, min: BalanceRange.min, max: BalanceRange.max),
        strengthBalanceA: _read(_strengthA, min: BalanceRange.min, max: BalanceRange.max),
        strengthBalanceB: _read(_strengthB, min: BalanceRange.min, max: BalanceRange.max),
      );

  int _read(TextEditingController controller, {required int min, required int max}) {
    final parsed = int.tryParse(controller.text.trim()) ?? 0;
    return parsed.clamp(min, max);
  }

  void _applyFromProvider() {
    final config = ref.read(bfConfigProvider);
    _limitA.text = '${config.softLimitA}';
    _limitB.text = '${config.softLimitB}';
    _freqA.text = '${config.freqBalanceA}';
    _freqB.text = '${config.freqBalanceB}';
    _strengthA.text = '${config.strengthBalanceA}';
    _strengthB.text = '${config.strengthBalanceB}';
    setState(() {});
  }

  Future<void> _write() async {
    final pending = _pending;
    final safety = ref.read(safetyConfigProvider);
    final confirmed = await ConfirmDialog.show(
      context,
      title: '写入设备软上限',
      message: 'BF 帧写入后立即生效且设备不回报结果，App 也无法读回当前值。请确认写入内容：',
      confirmLabel: '写入设备',
      details: <String>[
        '软上限 A/B：${pending.softLimitA} / ${pending.softLimitB}',
        '频率平衡 A/B：${pending.freqBalanceA} / ${pending.freqBalanceB}',
        '强度平衡 A/B：${pending.strengthBalanceA} / ${pending.strengthBalanceB}',
        '安全上限（用户配置）：A=${safety.hardMaxStrengthA} / B=${safety.hardMaxStrengthB}',
      ],
    );
    if (!confirmed || !mounted) return;

    setState(() => _writing = true);
    ref.read(bfConfigProvider.notifier).replace(pending);
    final result = await ref.read(deviceRuntimeProvider.notifier).applyBfConfig();
    if (!mounted) return;
    setState(() => _writing = false);

    final messenger = ScaffoldMessenger.of(context);
    result.fold(
      (failure) => messenger.showSnackBar(SnackBar(content: Text('写入失败：${failure.message}'))),
      (_) => messenger.showSnackBar(
        const SnackBar(content: Text('软上限已写入设备并已保存到本地，重连时会自动重写')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final runtime = ref.watch(deviceRuntimeProvider);
    final safety = ref.watch(safetyConfigProvider);
    final pending = _pending;
    final frame = HexUtil.toSpacedHex(CoyoteFrameCodec.encodeBF(pending));
    final exceedsSafety = pending.softLimitA > safety.hardMaxStrengthA ||
        pending.softLimitB > safety.hardMaxStrengthB;

    return SectionCard(
      title: '设备软上限（BF 帧）',
      tone: SectionTone.warn,
      subtitle: '写入即生效、无返回值，且每次重连都要重写 —— App 会保存它并在重连时自动写回。',
      children: [
        const Text('通道软上限（0–200）', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _NumberField(label: 'A 通道', controller: _limitA, onChanged: _onEdited)),
            const SizedBox(width: 10),
            Expanded(child: _NumberField(label: 'B 通道', controller: _limitB, onChanged: _onEdited)),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          children: [
            PrimaryButton(
              label: '跟随安全上限',
              compact: true,
              variant: PrimaryButtonVariant.secondary,
              onPressed: _writing
                  ? null
                  : () {
                      ref.read(bfConfigProvider.notifier).followSafetyCap(safety);
                      _applyFromProvider();
                    },
            ),
            const SizedBox(width: 8),
            const Expanded(
              child: Text(
                '把软上限对齐到设置页配置的强度上限（默认 50）',
                style: TextStyle(fontSize: 11, color: AppColors.neutral),
              ),
            ),
          ],
        ),
        const Divider(height: 26),
        const Text('波形平衡参数（0–255）', style: TextStyle(fontSize: 12, fontWeight: FontWeight.w600)),
        const SizedBox(height: 4),
        const Text(
          '影响不同频率下的体感强度：频率平衡越大、低频冲击感越强；强度平衡越大、低频刺激越强。',
          style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
        ),
        const SizedBox(height: 8),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _NumberField(label: '频率平衡 A', controller: _freqA, onChanged: _onEdited)),
            const SizedBox(width: 10),
            Expanded(child: _NumberField(label: '频率平衡 B', controller: _freqB, onChanged: _onEdited)),
          ],
        ),
        const SizedBox(height: 10),
        Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Expanded(child: _NumberField(label: '强度平衡 A', controller: _strengthA, onChanged: _onEdited)),
            const SizedBox(width: 10),
            Expanded(child: _NumberField(label: '强度平衡 B', controller: _strengthB, onChanged: _onEdited)),
          ],
        ),
        const SizedBox(height: 14),
        if (exceedsSafety)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: AppColors.warnFill,
                borderRadius: BorderRadius.circular(8),
                border: Border.all(color: AppColors.warn.withValues(alpha: 0.4)),
              ),
              child: const Text(
                '软上限高于安全上限：设备物理滚轮可推到的位置会比 App 允许的更高。'
                'App 侧仍会被安全层夹紧，但建议把两者对齐。',
                style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.warn),
              ),
            ),
          ),
        InfoRow(label: '将写入的帧', value: frame, monospace: true),
        InfoRow(label: '帧长', value: '7 字节（BF）', monospace: true),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: PrimaryButton(
                label: runtime.isConnected ? '写入设备' : '未连接（不可写入）',
                icon: Icons.upload,
                loading: _writing,
                expanded: true,
                onPressed: runtime.isConnected ? _write : null,
              ),
            ),
          ],
        ),
      ],
    );
  }

  void _onEdited(String _) => setState(() {});
}

class _NumberField extends StatelessWidget {
  const _NumberField({required this.label, required this.controller, required this.onChanged});

  final String label;
  final TextEditingController controller;
  final ValueChanged<String> onChanged;

  @override
  Widget build(BuildContext context) {
    return LabeledTextField(
      label: label,
      controller: controller,
      keyboardType: TextInputType.number,
      inputFormatters: digitsOnly,
      monospace: true,
      onChanged: onChanged,
    );
  }
}
