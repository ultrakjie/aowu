import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/llm/provider_presets.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_feedback.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/labeled_text_field.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';
import '../../../shared/widgets/settings_tile.dart';

/// 添加服务商：预置目录 + 手动填写。
///
/// ## 为什么先落盘、再跳去编辑页
///
/// 两种添加方式（选预置 / 手动填）都是**立刻写入仓储**，然后跳到编辑页让用户
/// 继续填密钥。这样做的好处是：用户在编辑页填到一半退出去，那条配置仍然在列表里
/// （只是密钥缺失，卡片上会明确标「未配置」）—— 而不是连同他填的地址一起消失。
///
/// 「预置导入是幂等的」这条由 `ProviderRepository.importPreset` 保证：
/// 连点两次「添加」只会打开同一份配置，不会得到两条。
class PresetPickerPage extends ConsumerStatefulWidget {
  const PresetPickerPage({super.key});

  @override
  ConsumerState<PresetPickerPage> createState() => _PresetPickerPageState();
}

class _PresetPickerPageState extends ConsumerState<PresetPickerPage> {
  /// ⚠️ 控制器必须由 State 持有，不能在 `build` 里 `TextEditingController(...)`：
  /// 那样每次重建都会换一个新控制器，光标位置与输入法状态每帧被重置
  /// （中文输入的候选词会直接消失），而且旧的从未 dispose。
  final TextEditingController _searchController = TextEditingController();

  String _query = '';
  bool _busy = false;

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _addPreset(ProviderPreset preset) async {
    setState(() => _busy = true);
    final result = await ref.read(llmProvidersProvider.notifier).importPreset(preset);
    if (!mounted) return;
    setState(() => _busy = false);

    final provider = result.valueOrNull;
    if (provider == null) {
      AppFeedback.reportResult(context, result);
      return;
    }
    // 用 replace 而不是 push：用户从编辑页返回时应当回到列表，
    // 而不是回到这个「刚添加过」的选择页。
    context.go('${RoutePaths.providerEdit}?id=${provider.id}');
  }

  Future<void> _addManual() async {
    final input = await showDialog<_ManualInput>(
      context: context,
      builder: (_) => const _ManualAddDialog(),
    );
    if (input == null || !mounted) return;

    setState(() => _busy = true);
    final result = await ref.read(llmProvidersProvider.notifier).addCustom(
          name: input.name,
          baseUrl: input.baseUrl,
        );
    if (!mounted) return;
    setState(() => _busy = false);

    final provider = result.valueOrNull;
    if (provider == null) {
      AppFeedback.reportResult(context, result);
      return;
    }
    context.go('${RoutePaths.providerEdit}?id=${provider.id}');
  }

  @override
  Widget build(BuildContext context) {
    final existing = ref.watch(llmProvidersProvider).value ?? const [];
    final query = _query.trim().toLowerCase();
    final matches = <ProviderPreset>[
      for (final preset in ProviderPresets.all)
        if (query.isEmpty ||
            preset.name.toLowerCase().contains(query) ||
            preset.baseUrl.toLowerCase().contains(query) ||
            preset.id.toLowerCase().contains(query))
          preset,
    ];

    return AppScaffold(
      title: '添加服务商',
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: <Widget>[
          LabeledTextField(
            label: '搜索',
            hint: '输入名称或域名，例如「小米」「deepseek」',
            controller: _searchController,
            onChanged: (value) => setState(() => _query = value),
          ),
          const SizedBox(height: 8),
          Text(
            '预置目录核对日期：${ProviderPresets.verifiedAt}。'
            '只是模板 —— 添加后得到的是一份独立配置，改它不会影响预置。',
            style: const TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '手动添加',
            subtitle: '自建推理服务、公司内网网关、或预置目录里没有的服务商',
            children: <Widget>[
              SettingsTile(
                icon: Icons.edit_note,
                title: '填写地址与名称',
                subtitle: '地址要填 **OpenAI 兼容入口**，不是原生协议入口',
                onTap: _busy ? null : _addManual,
              ),
            ],
          ),
          const SizedBox(height: 12),
          if (matches.isEmpty)
            const EmptyState(
              icon: Icons.search_off,
              title: '没有匹配的服务商',
              description: '换个关键词，或用上面的「手动添加」。',
            )
          else
            for (final group in ProviderPresetGroup.values)
              if (matches.any((preset) => preset.group == group)) ...<Widget>[
                SectionCard(
                  title: group.label,
                  subtitle: _groupHint(group),
                  children: <Widget>[
                    for (final preset in matches)
                      if (preset.group == group)
                        _PresetTile(
                          preset: preset,
                          alreadyAdded: ProviderPresets.isAlreadyAdded(preset.id, existing),
                          onTap: _busy ? null : () => _addPreset(preset),
                        ),
                  ],
                ),
                const SizedBox(height: 12),
              ],
        ],
      ),
    );
  }

  static String _groupHint(ProviderPresetGroup group) => switch (group) {
        ProviderPresetGroup.cn => '国内直连，中文场景与访问稳定性最好',
        ProviderPresetGroup.global => '国际服务商，国内访问通常需要自行解决网络',
        ProviderPresetGroup.local => '本地 / 局域网推理，不需要 API Key',
      };
}

class _PresetTile extends StatelessWidget {
  const _PresetTile({required this.preset, required this.alreadyAdded, this.onTap});

  final ProviderPreset preset;
  final bool alreadyAdded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final badges = <String>[
      if (!preset.requiresApiKey) '本地 · 免密钥',
      if (!preset.supportsModelListing) '无模型列表接口',
      if (preset.hasSeedModels) '${preset.seedModels.length} 个种子模型',
    ];

    return SettingsTile(
      icon: preset.recommended ? Icons.star_outline : Icons.cloud_outlined,
      title: preset.name,
      subtitle: <String>[
        preset.baseUrl,
        if (badges.isNotEmpty) badges.join(' · '),
        if (preset.note != null) preset.note!,
      ].join('\n'),
      trailingText: alreadyAdded ? '已添加' : '添加',
      onTap: onTap,
    );
  }
}

class _ManualInput {
  const _ManualInput({required this.name, required this.baseUrl});

  final String name;
  final String baseUrl;
}

/// 手动填写地址的对话框。
///
/// 只在**明显不像地址**时拦下（`hasValidBaseUrl`），不做格式细化校验 ——
/// 本地服务是 `http://192.168.1.5:1234/v1`，远程是 `https://x/api/v3`，
/// 任何「必须是 /v1 结尾」之类的规则都会把合法地址判死。
class _ManualAddDialog extends StatefulWidget {
  const _ManualAddDialog();

  @override
  State<_ManualAddDialog> createState() => _ManualAddDialogState();
}

class _ManualAddDialogState extends State<_ManualAddDialog> {
  final _name = TextEditingController();
  final _url = TextEditingController();

  @override
  void dispose() {
    _name.dispose();
    _url.dispose();
    super.dispose();
  }

  bool get _valid => _name.text.trim().isNotEmpty && _url.text.trim().isNotEmpty;

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('手动添加服务商', style: TextStyle(fontSize: 16, fontWeight: FontWeight.w600)),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          LabeledTextField(
            label: '名称',
            controller: _name,
            hint: '例如「公司内网网关」',
            autofocus: true,
            onChanged: (_) => setState(() {}),
          ),
          const SizedBox(height: 12),
          LabeledTextField(
            label: '接口地址',
            controller: _url,
            hint: 'https://example.com/v1',
            monospace: true,
            helper: '填到版本段为止（如 https://api.deepseek.com/v1），不要再带 /chat/completions。',
            onChanged: (_) => setState(() {}),
          ),
        ],
      ),
      actions: <Widget>[
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消', style: TextStyle(fontSize: 13)),
        ),
        PrimaryButton(
          label: '添加',
          compact: true,
          onPressed: _valid
              ? () => Navigator.of(context).pop(
                    _ManualInput(name: _name.text.trim(), baseUrl: _url.text.trim()),
                  )
              : null,
        ),
      ],
    );
  }
}
