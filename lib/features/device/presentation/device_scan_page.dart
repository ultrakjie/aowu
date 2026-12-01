import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/ble/ble_transport.dart';
import '../../../core/theme/app_theme.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/device_scan_tile.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';
import '../providers/device_providers.dart';

/// 设备扫描页。
///
/// ## 进页面就自动开扫
///
/// 用户点「扫描并选择设备」的意图是「我要连设备」，不是「我要看一个空闲页面」。
/// 因此进入即开扫，同时保留手动「重新扫描」按钮（超时或想重来时用）。
class DeviceScanPage extends ConsumerStatefulWidget {
  const DeviceScanPage({super.key});

  @override
  ConsumerState<DeviceScanPage> createState() => _DeviceScanPageState();
}

class _DeviceScanPageState extends ConsumerState<DeviceScanPage> {
  bool _autoStarted = false;

  /// 正在连接中的设备 id（用于在该行显示 loading）。
  String? _connectingId;

  @override
  void initState() {
    super.initState();
    // 放在首帧之后：在 initState 里直接改 provider 会在 build 期间触发状态变更。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _autoStarted) return;
      _autoStarted = true;
      ref.read(deviceScanProvider.notifier).start();
    });
  }

  Future<void> _connect(BleDeviceInfo device) async {
    setState(() => _connectingId = device.id);
    final result = await ref
        .read(deviceRuntimeProvider.notifier)
        .connect(device.id, deviceName: device.name);
    if (!mounted) return;
    setState(() => _connectingId = null);

    final failure = result.failureOrNull;
    if (failure != null) {
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(failure.message)));
      return;
    }
    // 连接成功后回到设备页：下一步一定是「看状态 / 调强度」。
    context.go(RoutePaths.device);
  }

  @override
  Widget build(BuildContext context) {
    final scan = ref.watch(deviceScanProvider);
    final runtime = ref.watch(deviceRuntimeProvider);
    final targets = scan.targets;
    final others = scan.others;

    return AppScaffold(
      title: '扫描设备',
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (scan.lastFailure != null) _FailureBanner(message: scan.lastFailure!.message),
          if (scan.scanCount > 0 && !scan.isScanning && scan.devices.isEmpty)
            const _DiscoveryHint(),
          Expanded(
            child: ListView(
              padding: const EdgeInsets.symmetric(vertical: 8),
              children: [
                if (targets.isNotEmpty) ...[
                  const _GroupHeader(label: '目标设备'),
                  for (final device in targets)
                    DeviceScanTile(
                      device: device,
                      connected: runtime.deviceId == device.id && runtime.isConnected,
                      busy: _connectingId == device.id,
                      onTap: () => _connect(device),
                    ),
                ],
                if (others.isNotEmpty) ...[
                  const _GroupHeader(label: '其它蓝牙设备（非本应用目标）'),
                  for (final device in others)
                    DeviceScanTile(
                      device: device,
                      isTarget: false,
                      busy: _connectingId == device.id,
                      onTap: () => _connect(device),
                    ),
                ],
                if (scan.isScanning && scan.devices.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 40),
                    child: Center(child: CircularProgressIndicator()),
                  ),
                if (scan.neverScanned && !scan.isScanning)
                  const EmptyState(
                    icon: Icons.bluetooth_searching,
                    title: '还没有开始扫描',
                    description: '点下方按钮开始扫描附近设备',
                  ),
              ],
            ),
          ),
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            decoration: const BoxDecoration(
              color: AppColors.surface,
              border: Border(top: BorderSide(color: AppColors.border)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (_connectingId != null)
                  const Padding(
                    padding: EdgeInsets.only(bottom: 8),
                    child: Text(
                      '正在连接…（连接成功后会自动写入软上限并下发归零帧）',
                      style: TextStyle(fontSize: 11, color: AppColors.neutral),
                    ),
                  ),
                PrimaryButton(
                  label: scan.isScanning ? '停止扫描' : '重新扫描',
                  icon: scan.isScanning ? Icons.stop : Icons.refresh,
                  expanded: true,
                  loading: scan.isScanning && scan.devices.isEmpty,
                  onPressed: _connectingId != null
                      ? null
                      : () {
                          final notifier = ref.read(deviceScanProvider.notifier);
                          if (scan.isScanning) {
                            notifier.stop();
                          } else {
                            notifier.start();
                          }
                        },
                ),
                const SizedBox(height: 6),
                Text(
                  '已扫描 ${scan.scanCount} 轮 · 发现 ${scan.devices.length} 个设备',
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 11, color: AppColors.neutral),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GroupHeader extends StatelessWidget {
  const _GroupHeader({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
      child: Text(
        label,
        style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w600, color: AppColors.neutral),
      ),
    );
  }
}

class _FailureBanner extends StatelessWidget {
  const _FailureBanner({required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: SectionCard(
        title: '扫描失败',
        tone: SectionTone.danger,
        dense: true,
        children: [
          Text(message, style: const TextStyle(fontSize: 12, height: 1.5)),
        ],
      ),
    );
  }
}

/// 「扫到了但一个都没有」——这是最常见的真机问题，因此给出可执行的排查清单，
/// 而不是一句「未发现设备」。
class _DiscoveryHint extends StatelessWidget {
  const _DiscoveryHint();

  @override
  Widget build(BuildContext context) {
    return const Padding(
      padding: EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: SectionCard(
        title: '没有发现设备',
        tone: SectionTone.warn,
        dense: true,
        children: [
          Text(
            '按以下顺序排查：\n'
            '1. 主机是否已开机、指示灯是否亮起；\n'
            '2. 主机是否已被其它手机或官方 App 连着（BLE 一对一，被连走就扫不到）；\n'
            '3. Android 12+ 需授予「附近的设备」权限，Android 11 及以下需授予定位权限；\n'
            '4. 系统蓝牙是否已打开。',
            style: TextStyle(fontSize: 12, height: 1.7),
          ),
        ],
      ),
    );
  }
}
