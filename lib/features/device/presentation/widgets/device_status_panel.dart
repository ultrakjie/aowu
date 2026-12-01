import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/ble/ble_transport.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/info_row.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../providers/device_providers.dart';
import '../../providers/manual_control_controller.dart';

/// 连接状态与运行诊断。
///
/// ## 刷新节拍从哪来
///
/// 帧计数这类数字**不会**自己变化 —— 它们只在「设备回报了 B1」后重新读取
/// （`manualControlProvider` 的 `revision` 每次刷新自增）。
/// 用 `select` 只订阅 `revision` 一个字段：强度值本身没变时，
/// 值相等过滤会让这里安静下来，不会为一次无关的刷新重建整块卡片。
class DeviceStatusPanel extends ConsumerWidget {
  const DeviceStatusPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runtime = ref.watch(deviceRuntimeProvider);
    final revision = ref.watch(manualControlProvider.select((s) => s.revision));
    final last = ref.watch(lastDeviceProvider);

    return SectionCard(
      title: '连接状态',
      tone: _tone(runtime.status),
      trailing: Text(
        runtime.status.name,
        style: const TextStyle(fontSize: 11, fontFamily: AppColors.mono, color: AppColors.neutral),
      ),
      children: [
        InfoRow(label: '设备', value: runtime.deviceId ?? '—', monospace: true),
        InfoRow(
          label: '电量',
          value: runtime.batteryLevel == null ? '—' : '${runtime.batteryLevel}%',
        ),
        InfoRow(
          label: '软上限已写入',
          value: runtime.bfConfigured ? '是 A=${runtime.softLimitA} / B=${runtime.softLimitB}' : '否',
          valueColor: runtime.bfConfigured ? AppColors.success : AppColors.warn,
        ),
        InfoRow(
          label: '100ms 循环',
          value: runtime.tickLoopRunning ? '运行中（抖动 ${runtime.jitterMs.toStringAsFixed(1)}ms）' : '已停止',
          valueColor: runtime.tickLoopRunning ? AppColors.success : AppColors.neutral,
        ),
        InfoRow(
          label: '帧计数',
          // `revision` 作为 key 的一部分：即使数字相同也强制刷新一次文本，
          // 避免 Flutter 复用旧 Text 的 `==` 判断（Element 比对用的是 widget 相等）。
          key: ValueKey<int>(revision),
          value: '已写 ${runtime.framesWritten} · 跳过 ${runtime.skippedWrites} · 失败 ${runtime.writeFailures}',
          monospace: true,
        ),
        InfoRow(label: '调度丢帧', value: '${runtime.droppedTicks}', monospace: true),
        if (runtime.status == ConnectionStatus.reconnecting)
          InfoRow(
            label: '重连',
            value: '第 ${runtime.reconnectAttempt} 次尝试中',
            valueColor: AppColors.warn,
          ),
        if (last != null)
          InfoRow(label: '上次设备', value: '${last.name} / ${last.id}', monospace: true),
      ],
    );
  }

  SectionTone _tone(ConnectionStatus status) => switch (status) {
        ConnectionStatus.connected => SectionTone.success,
        ConnectionStatus.reconnecting => SectionTone.warn,
        ConnectionStatus.failed => SectionTone.danger,
        ConnectionStatus.scanning || ConnectionStatus.connecting => SectionTone.info,
        ConnectionStatus.idle => SectionTone.info,
      };
}
