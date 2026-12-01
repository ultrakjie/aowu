import 'package:flutter/material.dart';

import '../../core/ble/ble_transport.dart';
import '../../core/theme/app_theme.dart';

/// 扫描结果列表项。复用点 3 处（扫描页列表、已连接设备卡片、最近设备列表）。
class DeviceScanTile extends StatelessWidget {
  const DeviceScanTile({
    super.key,
    required this.device,
    this.connected = false,
    this.busy = false,
    this.isTarget = true,
    this.onTap,
  });

  final BleDeviceInfo device;

  /// 是否为当前已连接设备。
  final bool connected;

  /// 该行正在执行连接动作。
  final bool busy;

  /// 是否为本应用的目标设备（郊狼主机 / 无线传感器）。
  /// 非目标设备降低视觉权重 —— 扫描结果里混着耳机、手环是常态。
  final bool isTarget;

  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      onTap: busy ? null : onTap,
      child: Opacity(
        opacity: isTarget ? 1 : 0.55,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
          child: Row(
            children: [
              Icon(
                isTarget ? Icons.bluetooth : Icons.bluetooth_disabled,
                size: 18,
                color: isTarget ? AppColors.info : AppColors.neutral,
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Flexible(
                          child: Text(
                            device.name.isEmpty ? '(未知设备)' : device.name,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500),
                          ),
                        ),
                        if (connected) ...[
                          const SizedBox(width: 8),
                          const _Chip(text: '已连接', color: AppColors.success, fill: AppColors.successFill),
                        ],
                        if (!isTarget) ...[
                          const SizedBox(width: 8),
                          const _Chip(text: '非目标设备', color: AppColors.neutral, fill: AppColors.neutralFill),
                        ],
                      ],
                    ),
                    const SizedBox(height: 3),
                    Text(
                      device.id,
                      style: const TextStyle(fontSize: 11, fontFamily: AppColors.mono, color: AppColors.neutral),
                    ),
                  ],
                ),
              ),
              if (busy)
                const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
              else
                _RssiIndicator(rssi: device.rssi),
            ],
          ),
        ),
      ),
    );
  }
}

class _Chip extends StatelessWidget {
  const _Chip({required this.text, required this.color, required this.fill});

  final String text;
  final Color color;
  final Color fill;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(color: fill, borderRadius: BorderRadius.circular(4)),
      child: Text(text, style: TextStyle(fontSize: 10, color: color)),
    );
  }
}

/// 信号强度：4 格柱状图 + dBm。
///
/// 用柱状而不是数字为主：扫描页里用户是靠**相对强弱**挑设备的，
/// 绝对 dBm 值（-52 / -70）需要额外心算才能比较。
class _RssiIndicator extends StatelessWidget {
  const _RssiIndicator({required this.rssi});

  final int? rssi;

  @override
  Widget build(BuildContext context) {
    final value = rssi;
    if (value == null) {
      return const Text('—', style: TextStyle(fontSize: 11, color: AppColors.neutral));
    }
    final bars = value >= -60
        ? 4
        : value >= -75
            ? 3
            : value >= -88
                ? 2
                : 1;
    final color = bars >= 3 ? AppColors.success : (bars == 2 ? AppColors.warn : AppColors.danger);

    return Row(
      children: [
        for (var i = 1; i <= 4; i++)
          Padding(
            padding: const EdgeInsets.only(left: 2),
            child: Container(
              width: 4,
              height: 4.0 + i * 3,
              decoration: BoxDecoration(
                color: i <= bars ? color : AppColors.border,
                borderRadius: BorderRadius.circular(1),
              ),
            ),
          ),
        const SizedBox(width: 6),
        Text('$value', style: const TextStyle(fontSize: 11, fontFamily: AppColors.mono, color: AppColors.neutral)),
      ],
    );
  }
}
