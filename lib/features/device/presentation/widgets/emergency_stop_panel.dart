import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../../core/ble/ble_transport.dart';
import '../../../../core/theme/app_theme.dart';
import '../../../../shared/widgets/primary_button.dart';
import '../../../../shared/widgets/section_card.dart';
import '../../providers/device_providers.dart';
import '../../providers/manual_control_controller.dart';

/// 一键急停。
///
/// ## 为什么它占据整张卡片、而且不弹确认
///
/// 急停是**唯一**在任何情况下都必须能立刻按到的操作，因此：
/// 1. 视觉上必须是页面里最重的一块（整张卡 + 全宽危险色按钮）；
/// 2. **绝不弹确认框** —— 它的方向是「立刻降下来」，确认只会延误；
/// 3. 未连接时也**不禁用** —— 按下它会清空强度目标、触发安全层置位。
///    将来接上波形播放后，这能拦住「已排队但还没发出去的意图」。
///
/// 「解除急停」刻意**不恢复**急停前的强度：用户按停的心智是「停下来」，
/// 重新开始时从 0 爬升才是可预期的（`BleConnectionManager.resumeFromEmergencyStop`）。
class EmergencyStopPanel extends ConsumerWidget {
  const EmergencyStopPanel({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final runtime = ref.watch(deviceRuntimeProvider);
    final control = ref.watch(manualControlProvider);
    final stopped = runtime.isEmergencyStopped;

    return SectionCard(
      title: stopped ? '已急停' : '紧急停止',
      tone: stopped ? SectionTone.danger : null,
      subtitle: stopped
          ? '输出已被强制为 0。解除后强度从 0 重新开始，不会回到急停前的数值。'
          : '按下后立即向设备写入归零帧并清空强度意图。不需要确认，也不需要连接设备。',
      children: [
        Row(
          children: [
            Expanded(
              child: PrimaryButton(
                label: stopped ? '解除急停' : '一键急停',
                icon: stopped ? Icons.play_arrow : Icons.pan_tool,
                variant: stopped ? PrimaryButtonVariant.secondary : PrimaryButtonVariant.danger,
                expanded: true,
                onPressed: () {
                  final notifier = ref.read(manualControlProvider.notifier);
                  if (stopped) {
                    notifier.resumeFromEmergencyStop();
                  } else {
                    notifier.emergencyStop();
                  }
                },
              ),
            ),
          ],
        ),
        if (!stopped && runtime.status == ConnectionStatus.connected && control.desiredA + control.desiredB > 0)
          const Padding(
            padding: EdgeInsets.only(top: 8),
            child: Text(
              '当前有非零强度目标（A/B 合计大于 0），急停会把它清空。',
              style: TextStyle(fontSize: 11, color: AppColors.warn),
            ),
          ),
      ],
    );
  }
}
