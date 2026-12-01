import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../../core/theme/app_theme.dart';
import '../../../../providers/app_providers.dart';
import '../../../../routes/route_paths.dart';
import '../../../../shared/widgets/log_console.dart';
import '../../../../shared/widgets/section_card.dart';

/// 设备页内嵌的 BLE 日志面板（最近若干条 + 跳转完整日志页）。
///
/// ## 为什么日志要出现在设备页
///
/// 排查「连不上 / 软上限没生效 / 强度不听话」时，唯一的事实来源就是日志。
/// 让用户先切到另一个页面再切回来，会丢掉现场（尤其是断线瞬间的那几行）。
/// 因此设备页常驻一个尾部窗口，完整日志另开一页。
class BleLogPanel extends ConsumerWidget {
  const BleLogPanel({super.key, this.maxLines = 60});

  final int maxLines;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final logger = ref.watch(appLoggerProvider);

    return SectionCard(
      title: 'BLE 日志',
      subtitle: '最近 $maxLines 条（含订阅前已产生的记录）',
      trailing: TextButton(
        onPressed: () => context.go(RoutePaths.deviceLog),
        child: const Text('查看全部', style: TextStyle(fontSize: 12)),
      ),
      children: [
        SizedBox(
          height: 220,
          child: DecoratedBox(
            decoration: BoxDecoration(
              color: AppColors.surfaceAlt,
              borderRadius: BorderRadius.circular(8),
            ),
            child: LogConsole(
              source: logger.entries,
              initial: logger.recent,
              maxLines: maxLines,
              autoScroll: true,
            ),
          ),
        ),
      ],
    );
  }
}

/// 设备页顶部的「写入日志」开关。
///
/// 单独抽出来是因为它必须离日志面板近、又必须能影响管理器：
/// 每帧写一条 10Hz 的日志会把环形缓冲冲干净，所以默认关闭，
/// 只在用户主动排查时打开。
class FrameLogSwitch extends ConsumerWidget {
  const FrameLogSwitch({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final logger = ref.watch(appLoggerProvider);
    final manager = ref.watch(bleConnectionManagerProvider);
    // 订阅这个空 provider 的唯一目的：让开关的状态能回显。
    // 见文件末尾对 deviceFrameLogMirrorProvider 的说明。
    ref.watch(deviceFrameLogMirrorProvider);

    return SectionCard(
      title: '帧级日志',
      subtitle: '开启后每次写入/接收都会记一条。10Hz 的帧流会很快冲掉更早的日志，排查完请关掉。',
      tone: SectionTone.warn,
      children: [
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: manager.logOutgoingFrames,
          title: const Text('记录发出的帧（TX）', style: TextStyle(fontSize: 13)),
          subtitle: const Text('包含完整 HEX', style: TextStyle(fontSize: 11)),
          onChanged: (on) {
            manager.logOutgoingFrames = on;
            logger.info('BLE', '发出帧日志已${on ? '开启' : '关闭'}');
            // 管理器不是不可变状态对象，改完需要触发一次重建才能让开关回显。
            ref.invalidate(deviceFrameLogMirrorProvider);
          },
        ),
        SwitchListTile(
          dense: true,
          contentPadding: EdgeInsets.zero,
          value: manager.logIncomingFrames,
          title: const Text('记录收到的帧（RX）', style: TextStyle(fontSize: 13)),
          subtitle: const Text('B1 强度回报通常会记在通知条目里', style: TextStyle(fontSize: 11)),
          onChanged: (on) {
            manager.logIncomingFrames = on;
            logger.info('BLE', '接收帧日志已${on ? '开启' : '关闭'}');
            ref.invalidate(deviceFrameLogMirrorProvider);
          },
        ),
      ],
    );
  }
}

/// 一个「只用于触发重建」的 provider。
///
/// `BleConnectionManager` 的日志开关是可变字段而不是 provider 状态 ——
/// 它本身是被 app 级单例持有的普通对象。为了让开关的 UI 能回显，
/// 用 `ref.invalidate` 打一个空 provider 来强制重建。
/// 这比把两个布尔搬进 provider 更简单，也不会让「谁是真值来源」变得模糊。
final deviceFrameLogMirrorProvider = Provider<void>((ref) {});

/// 日志行的级别色（供完整日志页的筛选条复用）。
Color logLevelColor(int severity) => switch (severity) {
      0 => AppColors.neutral,
      1 => AppColors.info,
      2 => AppColors.warn,
      _ => AppColors.danger,
    };
