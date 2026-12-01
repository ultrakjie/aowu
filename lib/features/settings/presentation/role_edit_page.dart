import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/ble/safety_config.dart';
import '../../../core/llm/llm_model.dart';
import '../../../core/llm/tool_names.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_feedback.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/labeled_text_field.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';
import '../domain/chat_role.dart';

/// 角色编辑页：人设 / 工具白名单 / 强度策略 / 绑定模型。
///
/// ## 工具白名单放在这里而不是一个全局开关
///
/// 「陪聊」与「控制设备」是两种完全不同的授权。用户想找个角色纯聊天时，
/// 不该担心它忽然给设备加强度 —— 所以授权边界钉在角色上。
///
/// ## 急停开关是灰的，而且这是刻意的
///
/// `emergency_stop` 只会让输出变小，不存在被滥用的可能。若允许关掉它，
/// 用户在喊「停下！」时就会得到一个只会道歉不会停的助手。
/// 这里用禁用开关 + 一行说明来表达「不是你没找到，是它不可关」。
class RoleEditPage extends ConsumerStatefulWidget {
  const RoleEditPage({required this.roleId, super.key});

  final String roleId;

  @override
  ConsumerState<RoleEditPage> createState() => _RoleEditPageState();
}

class _RoleEditPageState extends ConsumerState<RoleEditPage> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _emoji = TextEditingController();
  final TextEditingController _greeting = TextEditingController();
  final TextEditingController _prompt = TextEditingController();

  Set<String> _tools = <String>{};
  String? _modelId;
  AiStrengthPolicy _policy = AiStrengthPolicy.inherit;

  bool _hydrated = false;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _emoji.dispose();
    _greeting.dispose();
    _prompt.dispose();
    super.dispose();
  }

  void _hydrate(ChatRole role) {
    if (_hydrated) return;
    _hydrated = true;
    _name.text = role.name;
    _emoji.text = role.avatarEmoji ?? '';
    _greeting.text = role.greeting ?? '';
    _prompt.text = role.systemPrompt;
    _tools = Set<String>.of(role.enabledTools);
    _modelId = role.modelId;
    _policy = role.strengthPolicy;
  }

  Future<void> _save(ChatRole role) async {
    final name = _name.text.trim();
    if (name.isEmpty) {
      AppFeedback.show(context, '角色名不能为空：列表全靠它区分', tone: FeedbackTone.danger);
      return;
    }
    final emoji = _emoji.text.trim();
    final greeting = _greeting.text.trim();

    final next = role.copyWith(
      name: name,
      avatarEmoji: emoji.isEmpty ? null : emoji,
      greeting: greeting.isEmpty ? null : greeting,
      systemPrompt: _prompt.text,
      enabledTools: _tools,
      modelId: _modelId,
      strengthPolicy: _policy,
    );

    setState(() => _busy = true);
    final result = await ref.read(chatRolesProvider.notifier).upsert(next);
    if (!mounted) return;
    setState(() => _busy = false);
    AppFeedback.reportResult(context, result, successMessage: '已保存');
  }

  Future<void> _duplicate(ChatRole role) async {
    setState(() => _busy = true);
    final result = await ref.read(chatRolesProvider.notifier).duplicate(role.id);
    if (!mounted) return;
    setState(() => _busy = false);

    final copy = result.valueOrNull;
    if (copy == null) {
      AppFeedback.reportResult(context, result);
      return;
    }
    AppFeedback.show(context, '已复制为「${copy.name}」', tone: FeedbackTone.success);
    context.go('${RoutePaths.roleEdit}?id=${copy.id}');
  }

  Future<void> _remove(ChatRole role) async {
    final confirmed = await ConfirmDialog.show(
      context,
      title: '删除角色',
      message: '删除「${role.displayName}」。如果它正被对话页使用，当前选择会回到自动。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    final result = await ref.read(chatRolesProvider.notifier).remove(role.id);
    if (!mounted) return;
    setState(() => _busy = false);

    if (result.isErr) {
      AppFeedback.reportResult(context, result);
      return;
    }
    AppFeedback.show(context, '已删除', tone: FeedbackTone.success);
    context.go(RoutePaths.roleList);
  }

  @override
  Widget build(BuildContext context) {
    final roles = ref.watch(chatRolesProvider).value ?? const <ChatRole>[];
    final role = roles.where((candidate) => candidate.id == widget.roleId).firstOrNull;

    if (role == null) {
      return AppScaffold(
        title: '角色',
        body: EmptyState(
          icon: Icons.search_off,
          title: '这个角色不存在',
          description: '它可能已经在别处被删除了。',
          actionLabel: '回到角色列表',
          onAction: () => context.go(RoutePaths.roleList),
        ),
      );
    }
    _hydrate(role);

    final globalPolicy = ref.watch(safetyConfigProvider).aiPolicy;

    return AppScaffold(
      title: role.name.isEmpty ? '未命名角色' : role.displayName,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: <Widget>[
          if (role.isBuiltin)
            const Padding(
              padding: EdgeInsets.only(bottom: 12),
              child: SectionCard(
                title: '内置角色',
                tone: SectionTone.info,
                subtitle: '内置角色不可删除。改了它的文案也没关系 —— '
                    '想回到出厂状态用列表页右上角的「恢复内置角色」。'
                    '要一份自己的版本请用下面的「复制为我的角色」。',
                children: <Widget>[],
              ),
            ),
          SectionCard(
            title: '人设',
            subtitle: '提示词会与一段**不可覆盖的安全规则**一起下发（见页面底部说明）',
            children: <Widget>[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  SizedBox(
                    width: 76,
                    child: LabeledTextField(
                      label: '头像',
                      controller: _emoji,
                      hint: '🤝',
                      helper: '一个 emoji',
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: LabeledTextField(
                      label: '角色名',
                      controller: _name,
                      onChanged: (_) => setState(() {}),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              LabeledTextField(
                label: '开场白（可选）',
                controller: _greeting,
                hint: '会话创建时插入的第一句 assistant 消息，不计费',
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              LabeledTextField(
                label: '系统提示词',
                controller: _prompt,
                maxLines: 14,
                minLines: 6,
                helper: '为空时对话会退化成「没有角色设定」，但仍可保存 —— '
                    '用户可能先建角色、回头再填。',
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '工具白名单',
            tone: SectionTone.warn,
            subtitle: '这是**授权边界**。一个白色名单都没勾的角色不能调用任何工具 —— '
                '「什么都没配」绝不能被理解成「什么都能做」。',
            trailing: Text(
              '已授权 ${_tools.length} / ${ToolNames.all.length}',
              style: const TextStyle(fontSize: 11, color: AppColors.neutral),
            ),
            children: <Widget>[
              for (final name in ToolNames.all)
                _ToolSwitch(
                  name: name,
                  enabled: _tools.contains(name),
                  locked: ToolNames.mandatory.contains(name),
                  onChanged: (on) => setState(() {
                    if (on) {
                      _tools.add(name);
                    } else {
                      _tools.remove(name);
                    }
                  }),
                ),
              const SizedBox(height: 8),
              Row(
                children: <Widget>[
                  Expanded(
                    child: PrimaryButton(
                      label: '全选（不含高权限）',
                      compact: true,
                      expanded: true,
                      variant: PrimaryButtonVariant.secondary,
                      onPressed: () => setState(() {
                        _tools = <String>{
                          for (final name in ToolNames.all)
                            if (!ToolNames.isHighPrivilege(name)) name,
                        };
                      }),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: PrimaryButton(
                      label: '全不选',
                      compact: true,
                      expanded: true,
                      variant: PrimaryButtonVariant.secondary,
                      onPressed: () => setState(() {
                        // 急停由 copyWith 兜底补回，这里不用特判。
                        _tools = <String>{};
                      }),
                    ),
                  ),
                ],
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '强度策略与模型',
            children: <Widget>[
              _LabeledDropdown<AiStrengthPolicy>(
                label: '强度策略',
                value: _policy,
                items: <(AiStrengthPolicy, String)>[
                  for (final policy in AiStrengthPolicy.values)
                    (policy, _policyLabel(policy, globalPolicy)),
                ],
                onChanged: (value) => setState(() => _policy = value),
                helper: '「继承全局」表示跟随设置页里的 AI 策略；'
                    '其余选项会覆盖它。上限**不受策略影响** —— '
                    '无论选哪个，强度都会被夹到用户配置的天花板之下。',
              ),
              const SizedBox(height: 14),
              _ModelDropdown(
                value: _modelId,
                onChanged: (value) => setState(() => _modelId = value),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '安全规则（不可覆盖）',
            tone: SectionTone.danger,
            dense: true,
            subtitle: '下面这段由应用拼在角色人设之后，任何角色都改不掉它。'
                '它保证「用户说不适时立刻急停」这类底线不依赖于模型是否听话。',
            children: <Widget>[
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: AppColors.neutralFill,
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Text(
                  BuiltinRoles.safetyRule,
                  style: TextStyle(
                    fontSize: 11,
                    height: 1.6,
                    fontFamily: AppColors.mono,
                    color: AppColors.textPrimary,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          PrimaryButton(
            label: '保存',
            icon: Icons.save_outlined,
            expanded: true,
            loading: _busy,
            onPressed: () => _save(role),
          ),
          const SizedBox(height: 10),
          PrimaryButton(
            label: '复制为我的角色',
            icon: Icons.copy_all_outlined,
            compact: true,
            expanded: true,
            variant: PrimaryButtonVariant.secondary,
            onPressed: _busy ? null : () => _duplicate(role),
          ),
          const SizedBox(height: 8),
          if (role.isBuiltin)
            const Padding(
              padding: EdgeInsets.symmetric(horizontal: 2),
              child: Text(
                '内置角色不可删除 —— 需要一份可改的版本请用上面的「复制为我的角色」。',
                style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
              ),
            )
          else
            PrimaryButton(
              label: '删除这个角色',
              icon: Icons.delete_outline,
              compact: true,
              expanded: true,
              variant: PrimaryButtonVariant.danger,
              onPressed: _busy ? null : () => _remove(role),
            ),
        ],
      ),
    );
  }

  static String _policyLabel(AiStrengthPolicy policy, AiStrengthPolicy global) {
    if (policy != AiStrengthPolicy.inherit) return policy.label;
    return '继承全局设置（当前：${global.label}）';
  }
}

/// 单个工具的开关。
///
/// `locked` 为 true 时禁用并说明原因 —— 比直接不显示更好：
/// 用户看不到它就会去提示词里手写「要急停」，而模型可能压根没有那个工具。
class _ToolSwitch extends StatelessWidget {
  const _ToolSwitch({
    required this.name,
    required this.enabled,
    required this.locked,
    required this.onChanged,
  });

  final String name;
  final bool enabled;
  final bool locked;
  final ValueChanged<bool> onChanged;

  @override
  Widget build(BuildContext context) {
    final high = ToolNames.isHighPrivilege(name);

    return SwitchListTile(
      dense: true,
      contentPadding: EdgeInsets.zero,
      value: locked ? true : enabled,
      onChanged: locked ? null : onChanged,
      title: Row(
        children: <Widget>[
          Flexible(
            child: Text(
              ToolNames.labels[name] ?? name,
              style: const TextStyle(fontSize: 13),
            ),
          ),
          if (high) ...<Widget>[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.dangerFill,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Text('高权限', style: TextStyle(fontSize: 10, color: AppColors.danger)),
            ),
          ],
          if (locked) ...<Widget>[
            const SizedBox(width: 6),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
              decoration: BoxDecoration(
                color: AppColors.infoFill,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const Text('不可关闭', style: TextStyle(fontSize: 10, color: AppColors.info)),
            ),
          ],
        ],
      ),
      subtitle: Text(
        '${ToolNames.descriptions[name] ?? ''}\n· 模型侧名字：$name',
        style: const TextStyle(fontSize: 11, height: 1.5),
      ),
    );
  }
}

/// 带标签的下拉选择行。
///
/// 用 `DropdownButton` 而不是 `DropdownButtonFormField`：后者的 `value`
/// 参数在较新的 Flutter 上已改名，而这里本来也不需要 `Form` 的校验能力
/// （校验都在保存时集中做，见 `_save`）。
class _LabeledDropdown<T> extends StatelessWidget {
  const _LabeledDropdown({
    required this.label,
    required this.value,
    required this.items,
    required this.onChanged,
    this.helper,
  });

  final String label;
  final T value;
  final List<(T, String)> items;
  final ValueChanged<T> onChanged;
  final String? helper;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(
          label,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500, color: AppColors.textPrimary),
        ),
        const SizedBox(height: 6),
        Container(
          padding: const EdgeInsets.symmetric(horizontal: 10),
          decoration: BoxDecoration(
            border: Border.all(color: AppColors.border),
            borderRadius: BorderRadius.circular(8),
          ),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<T>(
              value: value,
              isExpanded: true,
              style: const TextStyle(fontSize: 13, color: AppColors.textPrimary),
              items: <DropdownMenuItem<T>>[
                for (final (item, text) in items)
                  DropdownMenuItem<T>(value: item, child: Text(text, style: const TextStyle(fontSize: 13))),
              ],
              onChanged: (next) {
                if (next != null) onChanged(next);
              },
            ),
          ),
        ),
        if (helper != null)
          Padding(
            padding: const EdgeInsets.only(top: 5),
            child: Text(
              helper!,
              style: const TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
            ),
          ),
      ],
    );
  }
}

/// 绑定模型下拉。第一项是「跟随默认模型」。
class _ModelDropdown extends ConsumerWidget {
  const _ModelDropdown({required this.value, required this.onChanged});

  final String? value;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final models = ref.watch(llmModelsProvider).value ?? const <LlmModel>[];
    final providers = ref.watch(llmProvidersProvider).value ?? const [];
    final active = ref.watch(activeModelProvider);

    final names = <String, String>{
      for (final provider in providers) provider.id: provider.name,
    };
    // 绑定的模型可能已经被删了 —— 加一个占位项，否则 `DropdownButton`
    // 会因为 value 不在 items 里直接抛断言（真机上就是白屏）。
    final missing = value != null && !models.any((model) => model.id == value);

    return _LabeledDropdown<String?>(
      label: '绑定模型',
      value: value,
      items: <(String?, String)>[
        (
          null,
          active == null ? '跟随默认（当前没有可用模型）' : '跟随默认（当前：${active.label}）',
        ),
        for (final model in models)
          (model.id, '${model.label} @ ${names[model.providerId] ?? model.providerId}'),
        if (missing) (value, '⚠️ 已失效的模型（${value!}）'),
      ],
      onChanged: onChanged,
      helper: '绑定后该角色固定用这个模型；不绑就跟随设置页里的「当前模型」。'
          '绑定项被删除时会自动解绑并回落到默认。',
    );
  }
}