import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ble/ble_constants.dart';
import '../../../core/ble/safety_config.dart';
import '../../../core/protocol/waveform_models.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../../providers/device_link_providers.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';

/// 安全上限与 AI 策略设置页。
///
/// ## 改动立即生效，没有「保存」按钮
///
/// [SafetyConfigController.replace] 每次都 `sanitized()` + 持久化 + 通知
/// `SafetyGuard.updateConfig`，因此滑条抬手即生效。设置页的其它编辑页
/// （服务商/模型/角色）都有保存按钮 —— 那些是「草稿型」数据，改一半退出很常见；
/// 而安全上限改一半是没有意义的中间态，且**尽快生效本身是安全收益**
/// （用户想收紧时不应被「忘了按保存」卡住）。
///
/// ## 越界值在这里不可能出现
///
/// 滑条的 min/max 就是 [ChannelStrengthRange.userCapMin] / [userCapMax]，
/// 且 [SafetyConfig.sanitizeCap] 对越界值回落默认 —— 就算 prefs 被手工改坏，
/// 页面也只会显示回落后的默认值。
///
/// ## 放宽方向有二次确认，收紧方向没有
///
/// 调高上限（A/B 强度、单帧变化量）会先弹确认：滑条上误拖一下就是真实的
/// 身体刺激，而这类误触在手机上非常容易发生。调低不弹 —— 它是收紧方向，
/// 多一步只会让用户放弃收紧，反而更危险。
class SafetyPage extends ConsumerWidget {
  const SafetyPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final config = ref.watch(safetyConfigProvider);
    final controller = ref.read(safetyConfigProvider.notifier);

    return AppScaffold(
      title: '安全上限与策略',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: <Widget>[
          SectionCard(
            title: '这是唯一的天花板',
            tone: SectionTone.warn,
            subtitle: 'AI 下发、手动滑条、设备物理滚轮，全部被这里的上限夹住。'
                '改小立即生效：设备端的实际强度会在 200ms 内收敛到新上限以内。',
            children: <Widget>[
              _CapSlider(
                label: 'A 通道强度上限',
                value: config.hardMaxStrengthA,
                onChanged: (v) => controller.setMaxFor(ChannelId.a, v),
                confirm: (next) => _confirmCapRaise(
                  context,
                  ref,
                  channel: ChannelId.a,
                  channelLabel: ' A 通道',
                  from: config.hardMaxStrengthA,
                  to: next,
                ),
              ),
              const SizedBox(height: 4),
              _CapSlider(
                label: 'B 通道强度上限',
                value: config.hardMaxStrengthB,
                onChanged: (v) => controller.setMaxFor(ChannelId.b, v),
                confirm: (next) => _confirmCapRaise(
                  context,
                  ref,
                  channel: ChannelId.b,
                  channelLabel: ' B 通道',
                  from: config.hardMaxStrengthB,
                  to: next,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '爬升速率',
            subtitle: '每 100ms 允许的强度变化量。默认 10：从 0 到 50 需要 0.5 秒，'
                '能明显感到「爬升」而不是「突刺」。这是唯一能拦住「AI 一帧从 0 跳到上限」的参数。',
            children: <Widget>[
              _CapSlider(
                label: '单帧变化量上限',
                value: config.maxRampPer100ms,
                max: 50,
                onChanged: (v) => controller.setMaxRamp(v),
                confirm: (next) => _confirmRampChange(
                  context,
                  from: config.maxRampPer100ms,
                  to: next,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '单次授权时长',
            subtitle: 'AI 每申请一次输出，最多批这么长时间；到期没有续期就自动归零 —— '
                '这就是「AI 要持续表态才能持续输出」的机制。用户也可以随时手动停止。',
            children: <Widget>[
              // Flutter 3.32 起 RadioListTile 的 groupValue/onChanged 已废弃，
              // 组值统一交给 RadioGroup 祖先管理。
              RadioGroup<Duration>(
                groupValue: _nearestSessionChoice(config.maxSessionDuration),
                // RadioGroup.onChanged 的回调参数是可空的（与 RadioListTile
                // 旧 API 对齐）：null 意味着用户点到的是禁用项，这里不会发生。
                onChanged: (v) => controller.setSessionDuration(v!),
                child: Column(
                  children: <Widget>[
                    for (final entry in _sessionChoices)
                      RadioListTile<Duration>(
                        value: entry.$1,
                        title: Text(entry.$2, style: const TextStyle(fontSize: 14)),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '单次最长输出',
            subtitle: '一次连续输出的绝对上限（含续期）。无论 AI 申请多久，到这里都会强制归零 —— '
                '这是「长时间连续刺激」的最后一道闸。默认 60 分钟，可以往下调。',
            children: <Widget>[
              RadioGroup<Duration>(
                groupValue: _nearestTotalChoice(config.maxSessionTotalDuration),
                onChanged: (v) => controller.setSessionTotalDuration(v!),
                child: Column(
                  children: <Widget>[
                    for (final entry in _totalChoices)
                      RadioListTile<Duration>(
                        value: entry.$1,
                        title: Text(entry.$2, style: const TextStyle(fontSize: 14)),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                  ],
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: 'AI 强度下发策略',
            subtitle: '出厂默认「直接执行」：上限配置一次，AI 在上限内不再逐次询问。'
                '角色可以单独覆盖这个策略（在角色编辑页里设置）。',
            children: <Widget>[
              RadioGroup<AiStrengthPolicy>(
                groupValue: config.aiPolicy,
                onChanged: (v) => controller.setAiPolicy(v!),
                child: Column(
                  children: <Widget>[
                    for (final policy in const <AiStrengthPolicy>[
                      AiStrengthPolicy.auto,
                      AiStrengthPolicy.confirmOver,
                      AiStrengthPolicy.confirmAll,
                    ])
                      RadioListTile<AiStrengthPolicy>(
                        value: policy,
                        title: Text(policy.label, style: const TextStyle(fontSize: 14)),
                        contentPadding: EdgeInsets.zero,
                        dense: true,
                      ),
                  ],
                ),
              ),
              if (config.aiPolicy == AiStrengthPolicy.confirmOver) ...<Widget>[
                const Divider(height: 24),
                _CapSlider(
                  label: '超过该值时询问',
                  value: config.confirmThreshold,
                  onChanged: (v) =>
                      controller.replace(config.copyWith(confirmThreshold: v)),
                ),
              ],
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '说明',
            children: <Widget>[
              Text(
                '· AI 修改设备软上限（BF）的能力默认关闭，且不提供设置入口。\n'
                '· 急停不受任何策略影响：任何角色、任何策略下，emergency_stop 都直接执行。\n'
                '· 断线即停、急停不随重连自动解除 —— 这两条是固定行为，不可配置。',
                style: const TextStyle(fontSize: 12, height: 1.8, color: AppColors.neutral),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '恢复默认',
            tone: SectionTone.danger,
            subtitle: 'A/B 上限回到 50，速率 10，单次授权 30 秒，单次最长输出 60 分钟，策略「直接执行」。',
            children: <Widget>[
              PrimaryButton(
                label: '恢复默认配置',
                variant: PrimaryButtonVariant.danger,
                icon: Icons.restart_alt,
                onPressed: () async {
                  final ok = await ConfirmDialog.show(
                    context,
                    title: '恢复默认安全配置？',
                    message: '所有安全参数将回到出厂默认值。当前已下发的强度不会被抬高，'
                        '设备端软上限会在下次连接时按新配置重写。',
                    destructive: true,
                  );
                  if (ok) controller.resetToDefaults();
                },
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// 强度滑条。拖动过程中只更新本地预览，**抬手才提交**。
///
/// 提交走 [SafetyConfigController.replace] → 持久化 + 通知 SafetyGuard。
/// 若把 `onChanged` 直接接到控制器，一次拖动会触发几十次 prefs 写入。
///
/// **放宽方向的提交还要过一次二次确认**（[confirm]）：上限调高之后，
/// AI 与手动都能推到更高的数值，误拖一下就是真实的身体刺激，
/// 而这类误触在滑条上非常容易发生（尤其在手机上单手操作时）。
class _CapSlider extends StatefulWidget {
  const _CapSlider({
    required this.label,
    required this.value,
    required this.onChanged,
    this.max = ChannelStrengthRange.userCapMax,
    this.confirm,
  });

  final String label;
  final int value;
  final ValueChanged<int> onChanged;
  final int max;

  /// 提交前的确认；返回 false 则放弃本次修改，滑条自动回退到原值。
  ///
  /// 只在「放宽」方向由调用方弹窗（收紧不问）—— 判断放在调用方，
  /// 因为「什么算放宽」取决于是强度上限还是速率上限。
  final Future<bool> Function(int value)? confirm;

  @override
  State<_CapSlider> createState() => _CapSliderState();
}

class _CapSliderState extends State<_CapSlider> {
  /// 拖动中的预览值；null 表示未在拖动，显示外部值。
  double? _drag;

  @override
  Widget build(BuildContext context) {
    final shown = (_drag ?? widget.value.toDouble()).round();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(widget.label, style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500)),
            Text(
              '$shown',
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w600,
                fontFamily: AppColors.mono,
                color: AppColors.info,
              ),
            ),
          ],
        ),
        Slider(
          value: _drag ?? widget.value.toDouble(),
          min: ChannelStrengthRange.userCapMin.toDouble(),
          max: widget.max.toDouble(),
          // 拖动中只动本地预览，不触控制器。
          onChanged: (v) => setState(() => _drag = v),
          onChangeEnd: (v) => unawaited(_commit(v)),
        ),
      ],
    );
  }

  /// 抬手提交。可能在确认弹窗里停留一段时间，因此每一步都要检查 `mounted`。
  Future<void> _commit(double raw) async {
    final committed = raw.round();
    if (committed == widget.value) {
      setState(() => _drag = null);
      return;
    }

    final confirm = widget.confirm;
    if (confirm != null) {
      final accepted = await confirm(committed);
      if (!mounted) return;
      // 先清预览：取消时滑条要立刻弹回原值，而不是停在用户拖到的位置。
      setState(() => _drag = null);
      if (!accepted) return;
    } else {
      setState(() => _drag = null);
    }

    widget.onChanged(committed);
  }
}

// ---------------------------------------------------------------- 二次确认

/// 调高强度上限的完整流程：先确认放宽，再（若设备已连接）问是否同步设备软上限。
///
/// 两次确认是刻意的，不是「多此一举」：
/// 第一次确认的是**App 侧允许多大**（影响 AI 与滑条）；
/// 第二次确认的是**要不要现在动设备**（写入立即生效、设备不回报）。
/// 把两者合成一个弹窗，会让「我只想改 App 上限，不想碰设备」的人没法表达。
Future<bool> _confirmCapRaise(
  BuildContext context,
  WidgetRef ref, {
  required ChannelId channel,
  required String channelLabel,
  required int from,
  required int to,
}) async {
  if (to <= from) return true;

  final accepted = await _confirmCapChange(
    context,
    channelLabel: channelLabel,
    from: from,
    to: to,
  );
  if (!accepted) return false;
  // 第一个弹窗期间页面可能已被销毁（返回上一页），后面还要用 context 再弹一次。
  if (!context.mounted) return false;

  // 未连接时没有「设备软上限」可写，到此为止。
  if (!ref.read(deviceLinkProvider).isConnected) return true;

  final sync = await ConfirmDialog.show(
    context,
    title: '同步设备软上限？',
    message: '设备已连接。把$channelLabel的设备软上限也写成 $to 吗？',
    details: const <String>[
      '不写的话，App 允许的强度会被设备端旧的软上限截断',
      '写入立即生效，设备不会回报确认',
    ],
    confirmLabel: '写入设备',
  );
  // 不写也放行：用户已经确认过 App 侧放宽，这只是「顺带同步设备」的选项。
  if (!sync) return true;

  final result = await ref.read(syncSoftLimitToDeviceProvider)(channel, to);
  if (result.isErr && context.mounted) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('软上限写入失败：${result.failureOrNull?.message}')),
    );
  }
  return true;
}

/// 调高强度上限前的确认。**调低不问** —— 收紧是安全方向，
/// 多一步只会让人放弃收紧；放宽才是「误触代价高」的那一侧。
Future<bool> _confirmCapChange(
  BuildContext context, {
  required String channelLabel,
  required int from,
  required int to,
}) async {
  if (to <= from) return true;

  return ConfirmDialog.show(
    context,
    title: '调高$channelLabel上限？',
    message: '从 $from 提高到 $to。之后 AI 与手动滑条都能把$channelLabel推到 $to。',
    details: const <String>[
      '设备软上限会在下次连接时同步放宽',
      '正在输出的强度会在 ≤200ms 内收敛到新上限',
      '急停、断线归零、单次最长输出都不受影响',
    ],
    confirmLabel: '仍要调高',
    destructive: true,
  );
}

/// 调高单帧变化量前的确认。它也是「上限」，但放宽的是速度而不是数值。
Future<bool> _confirmRampChange(
  BuildContext context, {
  required int from,
  required int to,
}) async {
  if (to <= from) return true;

  return ConfirmDialog.show(
    context,
    title: '调高爬升速率？',
    message: '每 100ms 允许的强度变化从 $from 提高到 $to。AI 一帧能跳得更远，'
        '体感会明显更「突刺」，也更接近设备物理滚轮那种立即到位的手感。',
    details: const <String>[
      '速率上限只影响「多快到达目标」，不改变目标本身与强度上限',
      '上限仍由 A/B 通道上限与设备软上限共同决定',
    ],
    confirmLabel: '仍要调高',
    destructive: true,
  );
}

/// 会话时长的可选档位。范围必须落在
/// [SafetyConfig.minSessionDuration] – [maxSessionDurationLimit] 内。
///
/// 用 `(Duration, String)` 记录列表而不是 `Map<Duration, String>`：
/// `Duration` 覆写了 `==`/`hashCode`，**不能**做 const Map 的键
///（`const_map_key_not_primitive_equality`），而这里整张表必须是 const。
const List<(Duration, String)> _sessionChoices = <(Duration, String)>[
  (Duration(seconds: 10), '10 秒（试用推荐）'),
  (Duration(seconds: 30), '30 秒（默认）'),
  (Duration(minutes: 1), '1 分钟'),
  (Duration(minutes: 5), '5 分钟'),
  (Duration(minutes: 10), '10 分钟'),
  (Duration(minutes: 30), '30 分钟'),
  (Duration(minutes: 60), '60 分钟'),
];

/// 把持久化的时长映射到最近的档位。
///
/// `sanitized()` 只保证落在 1s–1h，不保证恰好等于某个档位
/// （旧版本档位变化、prefs 手工编辑都会造成偏差）—— 映射到最近档位
/// 让 RadioListTile 总有选中项，而不是全部灰着。
Duration _nearestSessionChoice(Duration value) {
  Duration best = SafetyConfig.defaultMaxSessionDuration;
  var bestDelta = value;
  for (final (choice, _) in _sessionChoices) {
    final delta = (value - choice).abs();
    if (delta < bestDelta) {
      bestDelta = delta;
      best = choice;
    }
  }
  return best;
}

/// 单次最长输出的可选档位（范围落在 [SafetyConfig.minSessionTotalDuration]
/// – [SafetyConfig.maxSessionTotalDurationLimit]）。
///
/// 上限就是 60 分钟（默认值也是它）：这是给身体用的设备，
/// 「最长一小时」已经是「一整段完整体验」的量级，再长不是更尽兴而是风险。
/// 用户只能往下调，不能往上放宽 —— 想更久只能分多次重新开始。
const List<(Duration, String)> _totalChoices = <(Duration, String)>[
  (Duration(minutes: 1), '1 分钟（最保守）'),
  (Duration(minutes: 5), '5 分钟'),
  (Duration(minutes: 10), '10 分钟'),
  (Duration(minutes: 30), '30 分钟'),
  (Duration(minutes: 60), '60 分钟（默认 · 最长）'),
];

Duration _nearestTotalChoice(Duration value) {
  Duration best = SafetyConfig.defaultMaxSessionTotalDuration;
  var bestDelta = value;
  for (final (choice, _) in _totalChoices) {
    final delta = (value - choice).abs();
    if (delta < bestDelta) {
      bestDelta = delta;
      best = choice;
    }
  }
  return best;
}
