import 'package:flutter/material.dart';

import '../../core/ble/ble_transport.dart';
import '../../core/theme/app_theme.dart';

/// 连接状态徽标。复用点 4 处（聊天页 / 设备页 / 设置页 AppBar、扫描页）。
///
/// ## 为什么是纯展示组件（自己不去读 provider）
///
/// `shared/widgets/**` 的定位是「跨 feature 复用 UI」。若它 `ref.watch` 设备 feature 的
/// provider，就等于让 `shared` 依赖某一个 feature —— 那正是架构红线
/// 「`features/*` 之间禁止互相 import」想避免的耦合，只不过绕了一层。
/// 因此这里只接收数据，由各页面（或后续的 `ConnectionBadge` 连接层）注入。
class ConnectionBadge extends StatelessWidget {
  const ConnectionBadge({
    super.key,
    required this.status,
    this.batteryLevel,
    this.bfConfigured = true,
    this.showBattery = true,
    this.compact = false,
    this.onTap,
  });

  final ConnectionStatus status;

  /// 电量百分比；null 表示未知（未连接或尚未读到）。
  final int? batteryLevel;

  /// 软上限是否已写入。未写入时在徽标上给出提示 ——
  /// 它意味着**设备的物理滚轮可能突破用户设定的上限**，值得当场看见。
  final bool bfConfigured;

  final bool showBattery;
  final bool compact;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final (color, fill, label) = _visual();
    final battery = showBattery ? batteryLevel : null;

    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(20),
      child: Container(
        margin: const EdgeInsets.symmetric(horizontal: 4, vertical: 6),
        padding: EdgeInsets.symmetric(horizontal: compact ? 8 : 10, vertical: compact ? 4 : 5),
        decoration: BoxDecoration(
          color: fill,
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: color.withValues(alpha: 0.5)),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _StatusDot(color: color, pulsing: status.isBusy),
            const SizedBox(width: 6),
            Text(
              label,
              style: TextStyle(fontSize: compact ? 11 : 12, fontWeight: FontWeight.w500, color: color),
            ),
            if (battery != null) ...[
              const SizedBox(width: 8),
              Icon(_batteryIcon(battery), size: compact ? 13 : 15, color: color),
              const SizedBox(width: 2),
              Text('$battery%', style: TextStyle(fontSize: compact ? 11 : 12, color: color)),
            ],
            if (status.isConnected && !bfConfigured) ...[
              const SizedBox(width: 8),
              const Icon(Icons.warning_amber_rounded, size: 14, color: AppColors.warn),
            ],
          ],
        ),
      ),
    );
  }

  (Color, Color, String) _visual() => switch (status) {
        ConnectionStatus.idle => (AppColors.neutral, AppColors.neutralFill, '未连接'),
        ConnectionStatus.scanning => (AppColors.info, AppColors.infoFill, '扫描中'),
        ConnectionStatus.connecting => (AppColors.info, AppColors.infoFill, '连接中'),
        ConnectionStatus.connected => (AppColors.success, AppColors.successFill, '已连接'),
        ConnectionStatus.reconnecting => (AppColors.warn, AppColors.warnFill, '重连中'),
        ConnectionStatus.failed => (AppColors.danger, AppColors.dangerFill, '连接失败'),
      };

  IconData _batteryIcon(int level) {
    if (level >= 90) return Icons.battery_full;
    if (level >= 60) return Icons.battery_5_bar;
    if (level >= 35) return Icons.battery_3_bar;
    if (level >= 15) return Icons.battery_2_bar;
    return Icons.battery_alert;
  }
}

/// 状态圆点。进行中的状态带呼吸动画 —— 静止的圆点无法区分
/// 「正在连接」和「连接失败后停住」。
class _StatusDot extends StatefulWidget {
  const _StatusDot({required this.color, required this.pulsing});

  final Color color;
  final bool pulsing;

  @override
  State<_StatusDot> createState() => _StatusDotState();
}

class _StatusDotState extends State<_StatusDot> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  );

  @override
  void initState() {
    super.initState();
    if (widget.pulsing) _controller.repeat(reverse: true);
  }

  @override
  void didUpdateWidget(covariant _StatusDot oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.pulsing && !_controller.isAnimating) {
      _controller.repeat(reverse: true);
    } else if (!widget.pulsing && _controller.isAnimating) {
      _controller.stop();
      _controller.value = 1;
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return FadeTransition(
      opacity: widget.pulsing ? Tween<double>(begin: 0.35, end: 1).animate(_controller) : const AlwaysStoppedAnimation<double>(1),
      child: Container(
        width: 8,
        height: 8,
        decoration: BoxDecoration(color: widget.color, shape: BoxShape.circle),
      ),
    );
  }
}
