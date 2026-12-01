import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_feedback.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/async_value_view.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../shared/widgets/settings_tile.dart';
import '../domain/chat_role.dart';

/// 角色列表：内置（可复制不可删）+ 自定义。
///
/// ## 为什么「新建」是先落盘再编辑
///
/// 用户点「＋」时先写入一条空白角色，再进编辑页。代价是「点错了会多一条空白」，
/// 收益是**填到一半退出去不会丢**。在没有草稿箱的产品里，
/// 「输入了两百字人设、返回键一按全没了」是最容易激怒用户的一类丢失。
/// 空白角色在列表里一眼能认出来（名字为空），删掉只要两下。
class RoleListPage extends ConsumerWidget {
  const RoleListPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final roles = ref.watch(chatRolesProvider);
    final activeId = ref.watch(activeRoleIdProvider);

    return AppScaffold(
      title: '角色',
      actions: <Widget>[
        IconButton(
          tooltip: '恢复内置角色',
          icon: const Icon(Icons.restore, size: 20),
          onPressed: () async {
            final confirmed = await ConfirmDialog.show(
              context,
              title: '恢复内置角色',
              message: '把 3 个内置角色恢复成出厂文案（人设与工具白名单）。'
                  '**你自己新建的角色不受影响**。',
              confirmLabel: '恢复',
            );
            if (!confirmed || !context.mounted) return;
            final result = await ref.read(chatRolesProvider.notifier).restoreBuiltins();
            if (!context.mounted) return;
            AppFeedback.reportResult(context, result, successMessage: '内置角色已恢复');
          },
        ),
      ],
      fab: FloatingActionButton.extended(
        onPressed: () async {
          final result = await ref.read(chatRolesProvider.notifier).createBlank();
          if (!context.mounted) return;
          final role = result.valueOrNull;
          if (role == null) {
            AppFeedback.reportResult(context, result);
            return;
          }
          context.go('${RoutePaths.roleEdit}?id=${role.id}');
        },
        icon: const Icon(Icons.person_add_alt, size: 20),
        label: const Text('新建角色', style: TextStyle(fontSize: 13)),
      ),
      body: AsyncValueView<List<ChatRole>>(
        value: roles,
        isEmpty: (list) => list.isEmpty,
        empty: const EmptyState(
          icon: Icons.theater_comedy_outlined,
          title: '一个角色都没有',
          description: '正常情况下首次启动会自动导入 3 个内置角色。'
              '如果这里是空的，点右上角的「恢复内置角色」。',
        ),
        data: (list) {
          final builtin = <ChatRole>[for (final role in list) if (role.isBuiltin) role];
          final custom = <ChatRole>[for (final role in list) if (!role.isBuiltin) role];

          return ListView(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 96),
            children: <Widget>[
              SectionCard(
                title: '内置角色',
                subtitle: '不可删除（但可以复制出一个自己的版本再改）。'
                    '提示词里的安全规则**不可被覆盖** —— 它拼在角色人设之后一起下发。',
                children: <Widget>[
                  for (final role in builtin)
                    _RoleTile(role: role, isActive: role.id == activeId),
                ],
              ),
              const SizedBox(height: 12),
              SectionCard(
                title: '我的角色',
                subtitle: '工具白名单是**授权边界**：空集表示「什么工具都不能调」，'
                    '只有急停例外（它只会让输出变小）。',
                children: custom.isEmpty
                    ? const <Widget>[
                        EmptyState(
                          icon: Icons.person_outline,
                          title: '还没有自定义角色',
                          description: '点右下角「新建角色」，或从内置角色复制一个再改。',
                          compact: true,
                        ),
                      ]
                    : <Widget>[
                        for (final role in custom)
                          _RoleTile(role: role, isActive: role.id == activeId),
                      ],
              ),
            ],
          );
        },
      ),
    );
  }
}

class _RoleTile extends ConsumerWidget {
  const _RoleTile({required this.role, required this.isActive});

  final ChatRole role;
  final bool isActive;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tools = role.effectiveTools.length;

    return SettingsTile(
      icon: Icons.face_retouching_natural_outlined,
      title: role.name.isEmpty ? '（未命名角色）' : role.displayName,
      subtitle: <String>[
        '$tools 个工具 · 强度策略：${role.strengthPolicy.label}',
        if (role.modelId != null) '绑定模型：${role.modelId}',
        if (role.systemPrompt.trim().isEmpty) '⚠️ 提示词为空：对话会退化成没有角色设定',
      ].join('\n'),
      trailingText: isActive ? '当前' : null,
      onTap: () => context.go('${RoutePaths.roleEdit}?id=${role.id}'),
    );
  }
}

/// 角色选择行（对话页的 AppBar 与设置页共用）。
///
/// 单独抽出来是因为它要被多处复用，而那些地方都不该各自实现一遍
/// 「切换角色 = 写 prefs + 重建 system prompt」。
class RolePickerTile extends ConsumerWidget {
  const RolePickerTile({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final active = ref.watch(activeRoleProvider);

    return SettingsTile(
      icon: Icons.record_voice_over_outlined,
      title: '当前角色',
      subtitle: active == null
          ? '没有可用角色'
          : '${active.effectiveTools.length} 个工具 · ${active.strengthPolicy.label}',
      trailingText: active?.displayName ?? '无',
      onTap: () => context.go(RoutePaths.roleList),
    );
  }
}
