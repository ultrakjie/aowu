import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/llm/llm_model.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_feedback.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../shared/widgets/settings_tile.dart';

/// 某服务商下的模型清单。
///
/// ## 三条能拿到模型名的路，都要留着
///
/// 1. **导入预置种子**（只有预置目录里有的话才有）—— 零网络、最快；
/// 2. **拉取 `/models`** —— 覆盖平台新上架的模型，是「不被写死的模型名困住」的关键；
/// 3. **手动新增** —— 服务商没实现 `/models`、或模型名要给接入点 ID（火山方舟）时唯一的路。
///
/// 只留其中一条都会在某些服务商上直接卡死。
class ModelListPage extends ConsumerWidget {
  const ModelListPage({required this.providerId, super.key});

  final String providerId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final providers = ref.watch(llmProvidersProvider).value ?? const [];
    final provider = providers.where((p) => p.id == providerId).firstOrNull;
    final models = ref.watch(modelsOfProviderProvider(providerId));

    if (provider == null) {
      return AppScaffold(
        title: '模型',
        body: EmptyState(
          icon: Icons.search_off,
          title: '服务商不存在',
          description: '它可能已经被删除了，它的模型也随之被清理。',
          actionLabel: '回到服务商列表',
          onAction: () => context.go(RoutePaths.providerList),
        ),
      );
    }

    return AppScaffold(
      title: '${provider.name} · 模型',
      fab: FloatingActionButton.extended(
        onPressed: () => context.go('${RoutePaths.modelEdit}?providerId=$providerId'),
        icon: const Icon(Icons.add, size: 20),
        label: const Text('手动新增', style: TextStyle(fontSize: 13)),
      ),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
        children: <Widget>[
          SectionCard(
            title: '批量获取',
            subtitle: '先试「导入预置」，它不需要网络；预置里没有就「拉取模型」。'
                '两者都是**只增不删** —— 已有模型不会被清单里没出现的名字带走。',
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: PrimaryButton(
                      label: '导入预置种子',
                      icon: Icons.inventory_2_outlined,
                      compact: true,
                      expanded: true,
                      variant: PrimaryButtonVariant.secondary,
                      onPressed: () async {
                        final result =
                            await ref.read(llmModelsProvider.notifier).importSeeds(providerId);
                        if (!context.mounted) return;
                        final added = result.valueOrNull;
                        AppFeedback.reportResult(
                          context,
                          result,
                          successMessage:
                              added == 0 ? '没有可导入的种子模型' : '新增 $added 个模型',
                        );
                      },
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: PrimaryButton(
                      label: '拉取模型清单',
                      icon: Icons.download_outlined,
                      compact: true,
                      expanded: true,
                      variant: PrimaryButtonVariant.secondary,
                      onPressed: () async {
                        final result =
                            await ref.read(llmProvidersProvider.notifier).fetchModels(providerId);
                        if (!context.mounted) return;
                        final added = result.valueOrNull;
                        AppFeedback.reportResult(
                          context,
                          result,
                          successMessage: added == 0 ? '清单已是最新（没有新增）' : '新增 $added 个模型',
                        );
                      },
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (models.isEmpty)
            const SectionCard(
              title: '模型清单',
              subtitle: '还没有任何模型。没有模型的对话页只会给出「未配置可用模型」。',
              children: <Widget>[
                EmptyState(
                  icon: Icons.memory_outlined,
                  title: '一个模型都没有',
                  description: '用上面的「导入预置种子」或「拉取模型清单」，'
                      '也可以右下角手动新增。',
                  compact: true,
                ),
              ],
            )
          else
            for (final model in models) ...<Widget>[
              _ModelCard(providerId: providerId, model: model),
              const SizedBox(height: 12),
            ],
        ],
      ),
    );
  }
}

class _ModelCard extends ConsumerWidget {
  const _ModelCard({required this.providerId, required this.model});

  final String providerId;
  final LlmModel model;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final bindingRoles = <String>[
      for (final role in ref.watch(chatRolesProvider).value ?? const [])
        if (role.modelId == model.id) role.displayName,
    ];

    return SectionCard(
      dense: true,
      tone: model.isDefault ? SectionTone.success : null,
      title: model.label,
      subtitle: model.modelName,
      trailing: model.isDefault
          ? const Text('默认', style: TextStyle(fontSize: 11, color: AppColors.success))
          : null,
      children: <Widget>[
        if (model.label != model.modelName)
          Padding(
            padding: const EdgeInsets.only(bottom: 6),
            child: Text(
              '别名仅用于展示；请求里发的是上面那行模型名。',
              style: TextStyle(fontSize: 11, color: AppColors.neutral.withValues(alpha: 0.9)),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 8),
          child: Text(
            '温度 ${model.temperature.toStringAsFixed(1)} · '
            'maxTokens ${model.maxTokens} · '
            '${model.sendsTopP ? 'topP ${model.topP.toStringAsFixed(2)}' : 'topP 不发送'} · '
            '${model.supportsTools ? '支持工具调用' : '⚠️ 不支持工具调用'} · '
            '上下文 ${model.contextWindow > 0 ? model.contextWindow : '未知'}',
            style: const TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
          ),
        ),
        if (!model.supportsTools)
          const Padding(
            padding: EdgeInsets.only(bottom: 8),
            child: Text(
              '本应用的波形下发完全依赖工具调用。不支持工具的模型只能退化成「JSON 约定」模式，可靠性明显下降。',
              style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.warn),
            ),
          ),
        if (bindingRoles.isNotEmpty)
          Padding(
            padding: const EdgeInsets.only(bottom: 8),
            child: Text(
              '被 ${bindingRoles.length} 个角色绑定：${bindingRoles.join('、')}',
              style: const TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
            ),
          ),
        Row(
          children: <Widget>[
            Expanded(
              child: PrimaryButton(
                label: model.isDefault ? '已是默认' : '设为默认',
                icon: Icons.star_outline,
                compact: true,
                expanded: true,
                variant: PrimaryButtonVariant.secondary,
                onPressed: model.isDefault
                    ? null
                    : () async {
                        final result =
                            await ref.read(llmModelsProvider.notifier).setDefault(model.id);
                        if (!context.mounted) return;
                        AppFeedback.reportResult(context, result, successMessage: '已设为该服务商的默认模型');
                      },
              ),
            ),
            const SizedBox(width: 8),
            PrimaryButton(
              label: '编辑',
              icon: Icons.edit_outlined,
              compact: true,
              variant: PrimaryButtonVariant.secondary,
              onPressed: () => context.go(
                '${RoutePaths.modelEdit}?providerId=$providerId&modelId=${model.id}',
              ),
            ),
            const SizedBox(width: 8),
            PrimaryButton(
              label: '删除',
              icon: Icons.delete_outline,
              compact: true,
              variant: PrimaryButtonVariant.danger,
              onPressed: () async {
                final confirmed = await ConfirmDialog.show(
                  context,
                  title: '删除模型',
                  message: '删除「${model.label}」后：',
                  confirmLabel: '删除',
                  destructive: true,
                  details: <String>[
                    if (bindingRoles.isEmpty)
                      '当前没有角色绑定它'
                    else
                      '${bindingRoles.join('、')} 会解掉绑定，回落到默认模型',
                  ],
                );
                if (!confirmed || !context.mounted) return;
                final result = await ref.read(llmModelsProvider.notifier).remove(model.id);
                if (!context.mounted) return;
                AppFeedback.reportResult(context, result, successMessage: '已删除');
              },
            ),
          ],
        ),
      ],
    );
  }
}

/// 模型参数摘要行（供将来的模型选择器复用）。
class ModelSummaryTile extends StatelessWidget {
  const ModelSummaryTile({required this.model, this.onTap, super.key});

  final LlmModel model;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return SettingsTile(
      icon: Icons.memory_outlined,
      title: model.label,
      subtitle: 'temp ${model.temperature.toStringAsFixed(1)} · '
          '${model.supportsTools ? '支持工具' : '不支持工具'}',
      trailingText: model.isDefault ? '默认' : null,
      onTap: onTap,
    );
  }
}
