import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/llm/llm_provider.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_feedback.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/async_value_view.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/info_row.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';

/// 服务商列表。
///
/// ## 卡片上为什么直接放「测试 / 拉取模型」
///
/// 这两个动作是配置服务商时**必须做**的两步（验证密钥 + 灌满模型清单），
/// 而它们各自也就一次网络请求。塞进二级页的结果是用户配完密钥就以为完事了，
/// 到对话页才发现「没有模型可选」。
class ProviderListPage extends ConsumerWidget {
  const ProviderListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final providers = ref.watch(llmProvidersProvider);

    return AppScaffold(
      title: '服务商',
      fab: FloatingActionButton.extended(
        onPressed: () => context.go(RoutePaths.providerAdd),
        icon: const Icon(Icons.add, size: 20),
        label: const Text('添加', style: TextStyle(fontSize: 13)),
      ),
      body: AsyncValueView<List<LlmProvider>>(
        value: providers,
        isEmpty: (list) => list.isEmpty,
        empty: EmptyState(
          icon: Icons.cloud_off_outlined,
          title: '还没有配置任何服务商',
          description: '不知道选哪家？用配置向导：选服务商、粘贴密钥，其余自动完成。'
              '想直接挑预置目录，点右下角的「添加」。',
          actionLabel: '一键配置',
          onAction: () => context.go(RoutePaths.setupWizard),
        ),
        data: (list) => ListView.separated(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
          itemCount: list.length,
          separatorBuilder: (_, _) => const SizedBox(height: 12),
          itemBuilder: (context, index) => _ProviderCard(provider: list[index]),
        ),
      ),
    );
  }
}

class _ProviderCard extends ConsumerStatefulWidget {
  const _ProviderCard({required this.provider});

  final LlmProvider provider;

  @override
  ConsumerState<_ProviderCard> createState() => _ProviderCardState();
}

class _ProviderCardState extends ConsumerState<_ProviderCard> {
  /// 正在跑的异步动作；用于把按钮置成 loading 并顺带挡住连点。
  String? _busy;

  Future<void> _test() async {
    setState(() => _busy = 'test');
    final result = await ref.read(llmProvidersProvider.notifier).testConnectivity(widget.provider.id);
    if (!mounted) return;
    setState(() => _busy = null);
    // 探活成功/失败都要说一句：这个动作的全部价值就是那句结论。
    AppFeedback.reportResult(
      context,
      result,
      successMessage: '连通正常：地址与密钥都对得上',
    );
  }

  Future<void> _fetchModels() async {
    setState(() => _busy = 'fetch');
    final result = await ref.read(llmProvidersProvider.notifier).fetchModels(widget.provider.id);
    if (!mounted) return;
    setState(() => _busy = null);

    final added = result.valueOrNull;
    AppFeedback.reportResult(
      context,
      result,
      successMessage: added == null
          ? '模型清单已更新'
          : (added == 0 ? '清单已是最新（没有新增）' : '新增 $added 个模型'),
    );
  }

  Future<void> _remove() async {
    final provider = widget.provider;
    final models = ref.read(modelsOfProviderProvider(provider.id));
    final boundRoles = <String>[
      for (final role in ref.read(chatRolesProvider).value ?? const [])
        if (role.modelId != null && models.any((m) => m.id == role.modelId)) role.displayName,
    ];

    final confirmed = await ConfirmDialog.show(
      context,
      title: '删除服务商',
      message: '「${provider.name}」将被删除，下面这些会**连带清掉**：',
      confirmLabel: '删除',
      destructive: true,
      details: <String>[
        '该服务商下的 ${models.length} 个模型',
        if (boundRoles.isNotEmpty) '${boundRoles.length} 个角色的模型绑定：${boundRoles.join('、')}',
        '本机保存的 API Key',
      ],
    );
    if (!confirmed || !mounted) return;

    setState(() => _busy = 'remove');
    final result = await ref.read(llmProvidersProvider.notifier).remove(provider.id);
    if (!mounted) return;
    setState(() => _busy = null);
    AppFeedback.reportResult(context, result, successMessage: '已删除');
  }

  @override
  Widget build(BuildContext context) {
    final provider = widget.provider;
    final models = ref.watch(modelsOfProviderProvider(provider.id));
    final busy = _busy != null;

    return SectionCard(
      dense: true,
      tone: provider.isUsable ? SectionTone.success : null,
      title: provider.name,
      subtitle: provider.baseUrl,
      trailing: Switch(
        value: provider.enabled,
        // 用 async/await 而不是 .then：linter 对 .then 闭包里的
        // mounted 守卫做不了流分析，async 版本才能被识别为安全。
        onChanged: (on) async {
          final result = await ref
              .read(llmProvidersProvider.notifier)
              .setEnabled(provider.id, on);
          if (!mounted) return;
          AppFeedback.reportResult(
            // 显式用 State.context：闭包里捕获的是 build 的 context 参数，
            // linter 只认「State.mounted 守卫 + State.context」这一对组合。
            this.context,
            result,
            successMessage: on ? '已启用' : '已停用（配置保留）',
          );
        },
      ),
      children: <Widget>[
        const SizedBox(height: 4),
        InfoRow(
          label: '密钥',
          value: provider.requiresApiKey ? (provider.hasApiKey ? '已配置' : '未配置') : '不需要',
          valueColor: !provider.requiresApiKey || provider.hasApiKey
              ? AppColors.success
              : AppColors.danger,
        ),
        InfoRow(
          label: '连通性',
          value: provider.lastTestStatus == null
              ? '未测试'
              : '${provider.lastTestStatus!.label}'
                  '${provider.lastTestedAt == null ? '' : ' · ${_stamp(provider.lastTestedAt!)}'}',
          valueColor: switch (provider.lastTestStatus) {
            TestStatus.ok => AppColors.success,
            null => AppColors.neutral,
            _ => AppColors.danger,
          },
        ),
        InfoRow(label: '模型', value: '${models.length} 个'),
        if (provider.usesInsecureTransport)
          const Padding(
            padding: EdgeInsets.only(top: 6),
            child: Text(
              '⚠️ 明文 HTTP 发往远程地址：请求内容（含 API Key）在网络上是可见的。',
              style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.danger),
            ),
          ),
        const SizedBox(height: 8),
        // 第一排：两个「必须做」的动作。
        Row(
          children: <Widget>[
            Expanded(
              child: PrimaryButton(
                label: '测试连通性',
                icon: Icons.network_check,
                compact: true,
                expanded: true,
                variant: PrimaryButtonVariant.secondary,
                loading: _busy == 'test',
                onPressed: busy ? null : _test,
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: PrimaryButton(
                label: '拉取模型',
                icon: Icons.download_outlined,
                compact: true,
                expanded: true,
                variant: PrimaryButtonVariant.secondary,
                loading: _busy == 'fetch',
                onPressed: busy ? null : _fetchModels,
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        // 第二排：进二级页 / 删除。
        Row(
          children: <Widget>[
            Expanded(
              child: PrimaryButton(
                label: '模型与密钥',
                icon: Icons.tune,
                compact: true,
                expanded: true,
                variant: PrimaryButtonVariant.primary,
                onPressed: busy ? null : () => context.go('${RoutePaths.providerEdit}?id=${provider.id}'),
              ),
            ),
            const SizedBox(width: 8),
            PrimaryButton(
              label: '删除',
              icon: Icons.delete_outline,
              compact: true,
              variant: PrimaryButtonVariant.danger,
              loading: _busy == 'remove',
              onPressed: busy ? null : _remove,
            ),
          ],
        ),
        if (models.isNotEmpty) ...<Widget>[
          const SizedBox(height: 6),
          InkWell(
            onTap: busy ? null : () => context.go('${RoutePaths.modelList}?providerId=${provider.id}'),
            child: const Padding(
              padding: EdgeInsets.symmetric(vertical: 6),
              child: Text(
                '查看该服务商的模型 →',
                style: TextStyle(fontSize: 12, color: AppColors.info),
              ),
            ),
          ),
        ],
      ],
    );
  }

  /// 测试结果的时间戳。只到分钟 —— 秒级精度对用户没有信息量。
  static String _stamp(DateTime at) {
    final local = at.toLocal();
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(local.month)}-${two(local.day)} ${two(local.hour)}:${two(local.minute)}';
  }
}
