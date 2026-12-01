import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/ble/ble_transport.dart';
import '../../../core/error/result.dart';
import '../../../providers/app_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../../shared/widgets/connection_badge.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/info_row.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../shared/widgets/settings_tile.dart';
import '../providers/device_providers.dart';
import 'widgets/bf_config_panel.dart';
import 'widgets/ble_log_panel.dart';
import 'widgets/device_status_panel.dart';
import 'widgets/emergency_stop_panel.dart';
import 'widgets/output_plan_panel.dart';
import 'widgets/strength_panel.dart';

/// 设备页：连接管理 + 手动强度 + 软上限（BF）+ 日志。
///
/// ## 这一页的排版顺序是刻意的
///
/// 1. **连接动作**在最上面 —— 没连上时它是唯一有意义的操作；
/// 2. **急停**紧随其后 —— 从进入页面到能按到它，中间不能隔任何滚动；
/// 3. 状态 → 强度 → 软上限 → 日志，按「看 → 调 → 配置 → 排查」的次序。
class DevicePage extends ConsumerWidget {
  const DevicePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runtime = ref.watch(deviceRuntimeProvider);

    return AppScaffold(
      title: '设备',
      actions: <Widget>[
        ConnectionBadge(
          status: runtime.status,
          batteryLevel: runtime.batteryLevel,
          bfConfigured: runtime.bfConfigured,
          compact: true,
        ),
        PopupMenuButton<String>(
          icon: const Icon(Icons.more_vert, size: 20),
          onSelected: (value) {
            if (value == 'protocol') context.go(RoutePaths.protocolSelfCheck);
            if (value == 'forget') ref.read(lastDeviceProvider.notifier).forget();
          },
          itemBuilder: (context) => const <PopupMenuEntry<String>>[
            PopupMenuItem<String>(
              value: 'protocol',
              child: Text('协议层自检', style: TextStyle(fontSize: 13)),
            ),
            PopupMenuItem<String>(
              value: 'forget',
              child: Text('忘记上次设备', style: TextStyle(fontSize: 13)),
            ),
          ],
        ),
      ],
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: const <Widget>[
          _ConnectionActionsPanel(),
          SizedBox(height: 12),
          EmergencyStopPanel(),
          SizedBox(height: 12),
          // 紧跟急停之后：计划运行中是一个「会自己动」的状态，
          // 必须和停止入口挨在一起，不能滚到下面才看得到。
          OutputPlanPanel(),
          DeviceStatusPanel(),
          SizedBox(height: 12),
          StrengthPanel(),
          SizedBox(height: 12),
          BfConfigPanel(),
          SizedBox(height: 12),
          FrameLogSwitch(),
          SizedBox(height: 12),
          BleLogPanel(),
          SizedBox(height: 12),
          _SafetySummaryPanel(),
        ],
      ),
    );
  }
}

/// 连接动作区：扫描 / 连接上次 / 断开 + 两个开关。
class _ConnectionActionsPanel extends ConsumerStatefulWidget {
  const _ConnectionActionsPanel();

  @override
  ConsumerState<_ConnectionActionsPanel> createState() => _ConnectionActionsPanelState();
}

class _ConnectionActionsPanelState extends ConsumerState<_ConnectionActionsPanel> {
  bool _busy = false;

  /// 执行一次可能失败的操作，并把失败原因展示给用户。
  ///
  /// 统一走 `Result` 而不是 try/catch：`BleConnectionManager` 的契约就是
  /// 「内部把异常收敛成 `AppFailure` 并返回 `Result`」，UI 层因此不需要处理异常。
  Future<void> _run(Future<Result<void>> Function() action) async {
    setState(() => _busy = true);
    final result = await action();
    if (!mounted) return;
    setState(() => _busy = false);
    final failure = result.failureOrNull;
    if (failure != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(failure.message)));
    }
  }

  Future<void> _disconnect() async {
    final confirmed = await ConfirmDialog.show(
      context,
      title: '断开设备',
      message: '断开后当前输出会立即停止（App 会在断开前停止帧循环），'
          '自动重连也会被取消，直到你重新连接。',
      confirmLabel: '断开',
      destructive: true,
    );
    if (!confirmed || !mounted) return;
    await _run(() async {
      await ref.read(deviceRuntimeProvider.notifier).disconnect();
      return const Result.ok(null);
    });
  }

  @override
  Widget build(BuildContext context) {
    final runtime = ref.watch(deviceRuntimeProvider);
    final last = ref.watch(lastDeviceProvider);
    final logger = ref.watch(appLoggerProvider);
    final connected = runtime.status == ConnectionStatus.connected;
    final busy = _busy || runtime.status.isBusy;

    return SectionCard(
      title: '连接',
      subtitle: last == null
          ? '尚未连接过任何设备。先扫描并连接郊狼脉冲主机（广播名 47L121000）。'
          : '上次连接：${last.name}（${last.id}）',
      children: [
        Row(
          children: [
            Expanded(
              child: PrimaryButton(
                label: '扫描并选择设备',
                icon: Icons.bluetooth_searching,
                expanded: true,
                variant: connected ? PrimaryButtonVariant.secondary : PrimaryButtonVariant.primary,
                onPressed: busy ? null : () => context.go(RoutePaths.deviceScan),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        Row(
          children: [
            Expanded(
              child: PrimaryButton(
                label: '连接上次设备',
                icon: Icons.link,
                expanded: true,
                variant: PrimaryButtonVariant.secondary,
                loading: busy && !connected,
                onPressed: (busy || connected || last == null)
                    ? null
                    : () => _run(() => ref.read(deviceRuntimeProvider.notifier).connectLast()),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: PrimaryButton(
                label: connected ? '断开连接' : '已断开',
                icon: Icons.link_off,
                expanded: true,
                variant: PrimaryButtonVariant.danger,
                onPressed: connected && !_busy ? _disconnect : null,
              ),
            ),
          ],
        ),
        const SizedBox(height: 14),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: runtime.autoReconnect,
          title: const Text('自动重连', style: TextStyle(fontSize: 13)),
          subtitle: const Text(
            '断线后退避重连（1s→2s→4s→8s，共 6 次）；每次重连都会重写软上限与归零帧',
            style: TextStyle(fontSize: 11),
          ),
          onChanged: (on) => ref.read(deviceRuntimeProvider.notifier).setAutoReconnect(on),
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: ref.watch(demoModeProvider),
          title: const Text('演示模式（无设备）', style: TextStyle(fontSize: 13)),
          subtitle: const Text('用假设备替代真实蓝牙，可完整走通界面与日志', style: TextStyle(fontSize: 11)),
          onChanged: (on) {
            ref.read(demoModeProvider.notifier).set(on);
            logger.warn('BLE', '演示模式切换为 ${on ? '开' : '关'}（会重建连接管理器）');
          },
        ),
      ],
    );
  }
}

/// 安全上限摘要。
///
/// 编辑入口在设置页（P4），这里只做**只读回显**：用户在设备页调强度时
/// 最需要知道的就是「天花板在哪、为什么拖不动」。
class _SafetySummaryPanel extends ConsumerWidget {
  const _SafetySummaryPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final safety = ref.watch(safetyConfigProvider);
    final runtime = ref.watch(deviceRuntimeProvider);

    return SectionCard(
      title: '安全上限（只读）',
      tone: SectionTone.info,
      subtitle: '上限由设置页配置（默认 50，可配 1–200），AI 与手动控制都不能突破它。编辑入口在 P4 的设置模块。',
      children: [
        InfoRow(label: '用户配置上限', value: 'A=${safety.hardMaxStrengthA} / B=${safety.hardMaxStrengthB}'),
        InfoRow(
          label: '设备软上限',
          value: runtime.softLimitKnown ? 'A=${runtime.softLimitA} / B=${runtime.softLimitB}' : '未知（未连接）',
        ),
        InfoRow(label: '单帧限速', value: '${safety.maxRampPer100ms} / 100ms', monospace: true),
        InfoRow(label: '会话上限', value: '${safety.maxSessionDuration.inSeconds}s（波形播放用，P3 接入）'),
        InfoRow(label: 'AI 策略', value: safety.aiPolicy.label),
        const Divider(height: 22),
        SettingsTile(
          icon: Icons.bolt,
          title: '理论上 AI 能达到的最大强度',
          subtitle: '取两通道中更严的一个：${safety.strictestMax}',
          trailingText: '',
        ),
        if (!runtime.softLimitKnown)
          const EmptyState(
            icon: Icons.shield_outlined,
            title: '设备软上限未知',
            description: '连接成功后软上限才会被写入并记录。未连接时 App 只用用户配置的上限。',
            compact: true,
          ),
      ],
    );
  }
}
