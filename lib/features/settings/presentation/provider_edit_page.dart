import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/llm/llm_provider.dart';
import '../../../core/llm/provider_presets.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_feedback.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/confirm_dialog.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/info_row.dart';
import '../../../shared/widgets/labeled_text_field.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';

/// 服务商编辑页：名称 / 地址 / 密钥 / 连通性 / 模型入口。
///
/// ## 为什么只有一个「保存」
///
/// 名称、地址、密钥都是「用户改完才想生效」的字段。若拆成三个按钮，用户改完
/// 地址点错按钮的概率不低，而地址错了的症状是「密钥无效」—— 排查方向直接跑偏。
/// 一个按钮按固定顺序落盘，顺手把「改地址必然作废旧测试结果」这条约束
/// 落在同一次操作里（见 `ProviderRepository.updateBaseUrl`）。
///
/// ## 密钥的显示边界
///
/// 界面**永远不显示密钥明文**，只显示「已配置 / 未配置」。
/// `SecureStore.maskKey` 是唯一允许出现的形态，而这里连掩码都不需要 ——
/// 能读回明文的地方越多，泄漏面越大。
class ProviderEditPage extends ConsumerStatefulWidget {
  const ProviderEditPage({required this.providerId, super.key});

  final String providerId;

  @override
  ConsumerState<ProviderEditPage> createState() => _ProviderEditPageState();
}

class _ProviderEditPageState extends ConsumerState<ProviderEditPage> {
  final TextEditingController _name = TextEditingController();
  final TextEditingController _url = TextEditingController();
  final TextEditingController _key = TextEditingController();

  /// 已把仓储里的现值填进输入框。用一次性的布尔量而不是 `initialValue`：
  /// 每次 `watch` 到列表变化都重置输入框，会把用户正在敲的内容清掉。
  bool _hydrated = false;

  bool _obscureKey = true;
  bool _busy = false;

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    _key.dispose();
    super.dispose();
  }

  void _hydrate(LlmProvider provider) {
    if (_hydrated) return;
    _hydrated = true;
    _name.text = provider.name;
    _url.text = provider.baseUrl;
  }

  Future<void> _save(LlmProvider provider) async {
    setState(() => _busy = true);
    final controller = ref.read(llmProvidersProvider.notifier);

    final name = _name.text.trim();
    final url = _url.text.trim();
    final key = _key.text.trim();

    // 顺序是有讲究的：先地址（它会作废旧测试结果），再密钥（会写入加密存储），
    // 最后名字（纯展示，失败也无所谓）。
    if (url != provider.baseUrl) {
      final result = await controller.updateBaseUrl(provider.id, url);
      if (result.isErr) {
        if (mounted) {
          setState(() => _busy = false);
          AppFeedback.reportResult(context, result);
        }
        return;
      }
    }
    if (key.isNotEmpty) {
      final result = await controller.saveApiKey(provider.id, key);
      if (result.isErr) {
        if (mounted) {
          setState(() => _busy = false);
          AppFeedback.reportResult(context, result);
        }
        return;
      }
      _key.clear();
    }
    if (name.isNotEmpty && name != provider.name) {
      await controller.rename(provider.id, name);
    }

    if (!mounted) return;
    setState(() => _busy = false);
    AppFeedback.show(context, '已保存', tone: FeedbackTone.success);
  }

  Future<void> _clearKey(LlmProvider provider) async {
    final confirmed = await ConfirmDialog.show(
      context,
      title: '清除 API Key',
      message: '将删除本机保存的「${provider.name}」密钥，并把它标记为未配置。',
      confirmLabel: '清除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    final result = await ref.read(llmProvidersProvider.notifier).clearApiKey(provider.id);
    if (!mounted) return;
    setState(() => _busy = false);
    AppFeedback.reportResult(context, result, successMessage: '密钥已清除');
  }

  Future<void> _test(LlmProvider provider) async {
    setState(() => _busy = true);
    final result = await ref.read(llmProvidersProvider.notifier).testConnectivity(provider.id);
    if (!mounted) return;
    setState(() => _busy = false);
    AppFeedback.reportResult(context, result, successMessage: '连通正常：地址与密钥都对得上');
  }

  Future<void> _fetchModels(LlmProvider provider) async {
    setState(() => _busy = true);
    final result = await ref.read(llmProvidersProvider.notifier).fetchModels(provider.id);
    if (!mounted) return;
    setState(() => _busy = false);
    final added = result.valueOrNull;
    AppFeedback.reportResult(
      context,
      result,
      successMessage: added == 0 ? '清单已是最新（没有新增）' : '新增 $added 个模型',
    );
  }

  Future<void> _remove(LlmProvider provider) async {
    final confirmed = await ConfirmDialog.show(
      context,
      title: '删除服务商',
      message: '「${provider.name}」及其模型、密钥绑定都会被删除。',
      confirmLabel: '删除',
      destructive: true,
    );
    if (!confirmed || !mounted) return;

    setState(() => _busy = true);
    final result = await ref.read(llmProvidersProvider.notifier).remove(provider.id);
    if (!mounted) return;
    setState(() => _busy = false);
    if (result.isErr) {
      AppFeedback.reportResult(context, result);
      return;
    }
    AppFeedback.show(context, '已删除', tone: FeedbackTone.success);
    context.go(RoutePaths.providerList);
  }

  @override
  Widget build(BuildContext context) {
    final provider = _find();

    if (provider == null) {
      return AppScaffold(
        title: '服务商',
        body: EmptyState(
          icon: Icons.search_off,
          title: '这个服务商不存在',
          description: '它可能已经在别处被删除了。',
          actionLabel: '回到列表',
          onAction: () => context.go(RoutePaths.providerList),
        ),
      );
    }
    _hydrate(provider);

    final preset = provider.presetId == null ? null : ProviderPresets.byId(provider.presetId!);
    final models = ref.watch(modelsOfProviderProvider(provider.id));

    return AppScaffold(
      title: provider.name,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: <Widget>[
          SectionCard(
            title: '基本信息',
            subtitle: '地址要填到版本段为止。改名只影响本地展示，不影响请求',
            children: <Widget>[
              LabeledTextField(
                label: '名称',
                controller: _name,
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              LabeledTextField(
                label: '接口地址（OpenAI 兼容入口）',
                controller: _url,
                monospace: true,
                helper: '例：https://api.deepseek.com/v1 ｜ 智谱是 /api/paas/v4、'
                    '火山方舟是 /api/v3、通义必须带 /compatible-mode。'
                    '尾斜杠会被自动去掉，误粘的 /chat/completions 也会被剥掉。',
                onChanged: (_) => setState(() {}),
              ),
              if (preset != null && preset.docsUrl != null) ...<Widget>[
                const SizedBox(height: 10),
                InfoRow(label: '文档', value: preset.docsUrl!, monospace: true),
              ],
              if (preset != null && preset.consoleUrl != null)
                InfoRow(label: '申请 Key', value: preset.consoleUrl!, monospace: true),
              if (provider.usesInsecureTransport)
                const Padding(
                  padding: EdgeInsets.only(top: 8),
                  child: Text(
                    '⚠️ 明文 HTTP 发往远程地址：API Key 与对话内容在网络上可见。',
                    style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.danger),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 12),
          if (provider.requiresApiKey)
            SectionCard(
              title: 'API Key',
              tone: provider.hasApiKey ? SectionTone.success : SectionTone.warn,
              subtitle: provider.hasApiKey
                  ? '已配置（密钥保存在本机加密存储中，界面上永不显示明文）'
                  : '未配置 —— 对话与连通性测试都会被挡下',
              children: <Widget>[
                LabeledTextField(
                  label: '粘贴新的 Key',
                  controller: _key,
                  obscure: _obscureKey,
                  hint: preset?.apiKeyPrefix == null ? 'sk-…' : '${preset!.apiKeyPrefix}…',
                  autofocus: !provider.hasApiKey,
                  helper: '留空表示不改动。前后空白会被自动去掉（粘贴最常见的手误）。',
                  suffix: IconButton(
                    icon: Icon(_obscureKey ? Icons.visibility_off : Icons.visibility, size: 18),
                    onPressed: () => setState(() => _obscureKey = !_obscureKey),
                  ),
                  onChanged: (_) => setState(() {}),
                ),
                if (provider.hasApiKey) ...<Widget>[
                  const SizedBox(height: 10),
                  PrimaryButton(
                    label: '清除密钥',
                    icon: Icons.key_off_outlined,
                    compact: true,
                    variant: PrimaryButtonVariant.danger,
                    onPressed: _busy ? null : () => _clearKey(provider),
                  ),
                ],
              ],
            )
          else
            const SectionCard(
              title: 'API Key',
              subtitle: '该服务商标记为本地推理，请求不带 Authorization 头，无需密钥。',
              children: <Widget>[],
            ),
          const SizedBox(height: 12),
          SectionCard(
            title: '连通性',
            subtitle: '用 GET /models 做探针：不消耗 token，且服务商会校验 Authorization。'
                '它证明不了「某个模型名可调用」—— 那只能靠发一条真实对话。',
            trailing: ProviderStatusChip(provider: provider),
            children: <Widget>[
              Row(
                children: <Widget>[
                  Expanded(
                    child: PrimaryButton(
                      label: '测试连通性',
                      icon: Icons.network_check,
                      compact: true,
                      expanded: true,
                      variant: PrimaryButtonVariant.secondary,
                      onPressed: _busy ? null : () => _test(provider),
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
                      onPressed: _busy ? null : () => _fetchModels(provider),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 8),
              PrimaryButton(
                label: '管理模型（${models.length}）',
                icon: Icons.tune,
                compact: true,
                expanded: true,
                variant: PrimaryButtonVariant.secondary,
                onPressed: _busy
                    ? null
                    : () => context.go('${RoutePaths.modelList}?providerId=${provider.id}'),
              ),
            ],
          ),
          if (preset?.note != null) ...<Widget>[
            const SizedBox(height: 12),
            SectionCard(
              title: '预置备注',
              subtitle: preset!.note,
              children: const <Widget>[],
            ),
          ],
          const SizedBox(height: 12),
          SectionCard(
            title: '保存',
            tone: SectionTone.info,
            subtitle: '名称、地址、密钥一次写入。改地址会作废已记录的连通性结果',
            children: <Widget>[
              PrimaryButton(
                label: '保存',
                icon: Icons.save_outlined,
                expanded: true,
                loading: _busy,
                onPressed: () => _save(provider),
              ),
              const SizedBox(height: 10),
              PrimaryButton(
                label: '删除该服务商',
                icon: Icons.delete_outline,
                compact: true,
                expanded: true,
                variant: PrimaryButtonVariant.danger,
                onPressed: _busy ? null : () => _remove(provider),
              ),
            ],
          ),
        ],
      ),
    );
  }

  LlmProvider? _find() {
    for (final provider in ref.watch(llmProvidersProvider).value ?? const <LlmProvider>[]) {
      if (provider.id == widget.providerId) return provider;
    }
    return null;
  }
}

/// 连通性结果小徽标（列表页与编辑页共用同一种颜色语义）。
class ProviderStatusChip extends StatelessWidget {
  const ProviderStatusChip({required this.provider, super.key});

  final LlmProvider provider;

  @override
  Widget build(BuildContext context) {
    final status = provider.lastTestStatus;
    final (color, text) = switch (status) {
      null => (AppColors.neutral, '未测试'),
      TestStatus.ok => (AppColors.success, '连通正常'),
      _ => (AppColors.danger, status.label),
    };

    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.10),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.45)),
      ),
      child: Text(text, style: TextStyle(fontSize: 11, color: color)),
    );
  }
}
