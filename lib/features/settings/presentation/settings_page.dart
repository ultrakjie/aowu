import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/llm/provider_presets.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../../providers/device_link_providers.dart';
import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/connection_badge.dart';
import '../../../shared/widgets/info_row.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../shared/widgets/settings_tile.dart';

/// 设置首页：只做分区导航 + 关键状态回显。
///
/// ## 为什么首页不直接放编辑控件
///
/// 「服务商 / 模型 / 角色 / 安全」四类的编辑界面都不是一两个字段能放下的
/// （模型有 6 个参数、角色有白名单与提示词）。把它们摊在首页的结果是：
/// 用户每次只想改个温度，都要先滚过另外三块内容。
///
/// 所以首页只回答两个问题：**「现在什么状态」和「点哪里去改」**。
/// 每行的 `trailingText` 直接给出当前值（已配置几家 / 当前用哪个模型 /
/// 上限是多少），让用户在跳转之前就能判断要不要进去。
class SettingsPage extends ConsumerWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final providers = ref.watch(llmProvidersProvider).value ?? const [];
    final usable = ref.watch(usableProvidersProvider);
    final activeModel = ref.watch(activeModelProvider);
    final activeRole = ref.watch(activeRoleProvider);
    final roles = ref.watch(chatRolesProvider).value ?? const [];
    final safety = ref.watch(safetyConfigProvider);

    return AppScaffold(
      title: '设置',
      actions: <Widget>[
        if (ref.watch(demoModeProvider))
          const Padding(
            padding: EdgeInsets.only(right: 12),
            child: Center(
              child: Text(
                '演示模式',
                style: TextStyle(fontSize: 12, color: AppColors.warn),
              ),
            ),
          ),
      ],
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: <Widget>[
          const _SetupEntryCard(),
          const SizedBox(height: 12),
          SectionCard(
            title: '模型',
            subtitle: '配置服务商与 API Key；模型名可以一键从服务商拉取，不必手抄',
            children: <Widget>[
              SettingsTile(
                icon: Icons.cloud_outlined,
                title: '服务商',
                subtitle: usable.isEmpty
                    ? '还没有可用于对话的服务商'
                    : '${usable.length} 家可用',
                trailingText: providers.isEmpty ? '未配置' : '${providers.length} 家',
                onTap: () => context.go(RoutePaths.providerList),
              ),
              SettingsTile(
                icon: Icons.memory_outlined,
                title: '当前模型',
                subtitle: activeModel == null
                    ? '未配置可用模型 —— 对话页会提示去添加服务商'
                    : '${activeModel.label} @ ${activeModel.providerId}',
                trailingText: activeModel == null ? '无' : '已就位',
                onTap: () => context.go(RoutePaths.providerList),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '角色',
            subtitle: '角色决定人设、**能用哪些工具**、以及强度策略。授权边界在角色上，不是全局开关',
            children: <Widget>[
              SettingsTile(
                icon: Icons.theater_comedy_outlined,
                title: '角色列表',
                subtitle: activeRole == null
                    ? '没有角色 —— 首次启动会自动导入 3 个内置角色'
                    : '当前：${activeRole.displayName}',
                trailingText: '${roles.length} 个',
                onTap: () => context.go(RoutePaths.roleList),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '安全',
            tone: SectionTone.warn,
            subtitle: '这里的上限是**唯一可信的天花板**：AI、手动滑条、设备物理滚轮都突破不了它',
            children: <Widget>[
              SettingsTile(
                icon: Icons.shield_outlined,
                title: '强度上限与策略',
                subtitle: 'AI 策略：${safety.aiPolicy.label}',
                trailingText: 'A${safety.hardMaxStrengthA} / B${safety.hardMaxStrengthB}',
                onTap: () => context.go(RoutePaths.safety),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '设备',
            subtitle: '连接管理在设备页；这里只放与「应用行为」有关的开关',
            children: <Widget>[
              SettingsTile(
                icon: Icons.bluetooth,
                title: '设备连接',
                subtitle: '扫描、连接、软上限、帧日志',
                trailingText: '去设备页',
                onTap: () => context.go(RoutePaths.device),
              ),
              const ConnectionStatusRow(),
              SettingsTile(                icon: Icons.science_outlined,
                title: '演示模式（无设备）',
                subtitle: '用假设备替代真实蓝牙，可完整走通界面与日志',
                trailing: Switch(
                  value: ref.watch(demoModeProvider),
                  onChanged: (on) => ref.read(demoModeProvider.notifier).set(on),
                ),
              ),
              SettingsTile(
                icon: Icons.rule_outlined,
                title: '协议层自检',
                subtitle: '逐字节核对 B0 / BF / B1 的编解码（真机联调时的第一站）',
                onTap: () => context.go(RoutePaths.protocolSelfCheck),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '日志',
            subtitle: '密钥永远不进日志缓冲（脱敏兜底 + 构造上不传两道防线）',
            children: <Widget>[
              SettingsTile(
                icon: Icons.article_outlined,
                title: '打开日志面板',
                subtitle: 'BLE 帧、LLM 请求、安全层介入都在这里',
                trailingText: '去设备页',
                onTap: () => context.go(RoutePaths.deviceLog),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '关于',
            subtitle: '版本、预置目录核对日期、隐私说明',
            children: <Widget>[
              SettingsTile(
                icon: Icons.info_outline,
                title: '关于 AOWU',
                trailingText: ProviderPresets.verifiedAt,
                onTap: () => context.go(RoutePaths.about),
              ),
            ],
          ),
          const SizedBox(height: 20),
          const InfoRow(
            label: '提示',
            value: '所有密钥仅保存在本机加密存储中，不会上传到任何服务器。',
          ),
        ],
      ),
    );
  }
}

/// 连接状态只读行。
///
/// 单独抽出来是因为它要 `watch` 连接摘要，而 `SettingsPage` 的其它部分不需要 ——
/// 混在一个 `build` 里会让每次 B1 回报都重建整页。
///
/// 数据来自 wiring 层的 [deviceLinkProvider]（**不是** `features/device` 的
/// provider）：设置页与设备页之间不许有跨 feature import，见该文件头部的说明。
class ConnectionStatusRow extends ConsumerWidget {
  const ConnectionStatusRow({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final link = ref.watch(deviceLinkProvider);

    return SettingsTile(
      icon: Icons.link,
      title: '当前连接',
      subtitle: link.isConnected
          ? (link.bfConfigured ? '软上限已写入，可以出力' : '软上限尚未写入设备，暂不允许出力')
          : '未连接设备 —— 连接控制在设备页',
      trailing: ConnectionBadge(
        status: link.status,
        batteryLevel: link.batteryLevel,
        bfConfigured: link.bfConfigured,
        compact: true,
      ),
    );
  }
}


/// 配置向导入口（2026-11）。
///
/// 未配置时用金色高亮把「下一步该点哪」直接怼到眼前；已配置后降级成
/// 一张普通卡，避免每次进设置页都被引导打扰。判断只用 `activeModelProvider`：
/// 它同时覆盖「没服务商」「没密钥」「没模型」三种情况，比自己拼三个条件准。
class _SetupEntryCard extends ConsumerWidget {
  const _SetupEntryCard();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final configured = ref.watch(activeModelProvider) != null;

    return Container(
      padding: const EdgeInsets.fromLTRB(14, 14, 12, 14),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: <Color>[
            AppColors.gold.withValues(alpha: configured ? 0.06 : 0.16),
            AppColors.surface,
          ],
        ),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: AppColors.gold.withValues(alpha: configured ? 0.22 : 0.5)),
      ),
      child: Row(
        children: <Widget>[
          Container(
            width: 36,
            height: 36,
            decoration: BoxDecoration(
              color: AppColors.gold.withValues(alpha: 0.14),
              borderRadius: BorderRadius.circular(10),
            ),
            child: const Icon(Icons.auto_awesome, size: 19, color: AppColors.goldBright),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(
                  configured ? 'AI 已就绪' : '还没配置大模型',
                  style: const TextStyle(
                      fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textPrimary),
                ),
                const SizedBox(height: 4),
                Text(
                  configured
                      ? '想换服务商或重跑一遍引导，随时可以。'
                      : '三步开始对话，不需要懂接口地址与模型名。',
                  style: const TextStyle(
                      fontSize: 11, height: 1.5, color: AppColors.textSecondary),
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          PrimaryButton(
            label: configured ? '重新配置' : '一键配置',
            icon: Icons.auto_awesome,
            compact: true,
            onPressed: () => context.go(RoutePaths.setupWizard),
          ),
        ],
      ),
    );
  }
}
