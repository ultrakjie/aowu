import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/llm/llm_model.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_feedback.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/empty_state.dart';
import '../../../shared/widgets/info_row.dart';
import '../../../shared/widgets/labeled_text_field.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/section_card.dart';

/// 新建 / 编辑模型。
///
/// ## 为什么编辑态不允许改「模型名」
///
/// 模型 id 由 `服务商 id + 模型名` 推导（`LlmModel.seedId`），而**角色是按 id
/// 绑定模型的**。允许改名就意味着要同步迁移所有引用，否则角色会静默回落到
/// 默认模型 —— 用户不会知道自己的角色什么时候换的脑子。
/// 所以这里直接不给改：要换模型就新增一个（多一条记录不花钱，猜错的代价更大）。
class ModelEditPage extends ConsumerStatefulWidget {
  const ModelEditPage({required this.providerId, this.modelId, super.key});

  final String providerId;

  /// 为 null 表示新建。
  final String? modelId;

  @override
  ConsumerState<ModelEditPage> createState() => _ModelEditPageState();
}

class _ModelEditPageState extends ConsumerState<ModelEditPage> {
  final TextEditingController _modelName = TextEditingController();
  final TextEditingController _displayName = TextEditingController();
  final TextEditingController _maxTokens =
      TextEditingController(text: '${LlmModel.defaultMaxTokens}');
  final TextEditingController _contextWindow = TextEditingController(text: '0');

  double _temperature = LlmModel.defaultTemperature;
  double _topP = LlmModel.defaultTopP;
  bool _supportsTools = true;

  bool _hydrated = false;
  bool _busy = false;

  bool get _isNew => widget.modelId == null;

  @override
  void dispose() {
    _modelName.dispose();
    _displayName.dispose();
    _maxTokens.dispose();
    _contextWindow.dispose();
    super.dispose();
  }

  void _hydrate(LlmModel model) {
    if (_hydrated) return;
    _hydrated = true;
    _modelName.text = model.modelName;
    _displayName.text = model.displayName ?? '';
    _maxTokens.text = '${model.maxTokens}';
    _contextWindow.text = '${model.contextWindow}';
    _temperature = model.temperature;
    _topP = model.topP;
    _supportsTools = model.supportsTools;
  }

  Future<void> _save(LlmModel? existing) async {
    final name = _modelName.text.trim();
    if (name.isEmpty) {
      AppFeedback.show(context, '模型名不能为空：它是发给服务商的 `model` 字段', tone: FeedbackTone.danger);
      return;
    }
    final alias = _displayName.text.trim();
    final maxTokens = int.tryParse(_maxTokens.text.trim()) ?? LlmModel.defaultMaxTokens;
    // ⚠️ 别把局部变量命名为 `context` —— 它会遮蔽 BuildContext，
    // 之后的 `AppFeedback.show(context, ...)` 直接编译不过。
    final contextWindow = int.tryParse(_contextWindow.text.trim()) ?? 0;

    setState(() => _busy = true);

    final model = existing == null
        ? LlmModel(
            // 确定性 id：同一个服务商下同名模型永远得到同一个 id，
            // 因此「手动新增」与「拉取模型」不会各自造出一条重复记录。
            id: LlmModel.seedId(widget.providerId, name),
            providerId: widget.providerId,
            modelName: name,
            displayName: alias.isEmpty ? null : alias,
            temperature: _temperature,
            maxTokens: maxTokens,
            topP: _topP,
            supportsTools: _supportsTools,
            contextWindow: contextWindow,
          ).clamped()
        : existing.copyWith(
            displayName: alias.isEmpty ? null : alias,
            temperature: _temperature,
            maxTokens: maxTokens,
            topP: _topP,
            supportsTools: _supportsTools,
            contextWindow: contextWindow,
          ).clamped();

    final result = await ref.read(llmModelsProvider.notifier).upsert(model);
    if (!mounted) return;
    setState(() => _busy = false);

    AppFeedback.reportResult(context, result, successMessage: '已保存');
    if (result.isOk && _isNew) {
      context.go('${RoutePaths.modelList}?providerId=${widget.providerId}');
    }
  }

  @override
  Widget build(BuildContext context) {
    final models = ref.watch(modelsOfProviderProvider(widget.providerId));
    final existing = widget.modelId == null
        ? null
        : models.where((model) => model.id == widget.modelId).firstOrNull;

    if (!_isNew && existing == null) {
      return AppScaffold(
        title: '模型',
        body: EmptyState(
          icon: Icons.search_off,
          title: '这个模型不存在',
          description: '它可能已经被删除了。',
          actionLabel: '回到模型列表',
          onAction: () => context.go('${RoutePaths.modelList}?providerId=${widget.providerId}'),
        ),
      );
    }
    if (existing != null) _hydrate(existing);

    return AppScaffold(
      title: _isNew ? '新增模型' : existing!.label,
      body: ListView(
        padding: const EdgeInsets.fromLTRB(16, 12, 16, 40),
        children: <Widget>[
          SectionCard(
            title: '标识',
            subtitle: _isNew
                ? '模型名必须与服务商文档完全一致（含大小写与斜杠）。'
                    '火山方舟要填**推理接入点 ID**（ep-…），不是模型英文名。'
                : '模型名是主键的一部分，不支持修改 —— 要换模型请回列表新增一个。',
            children: <Widget>[
              LabeledTextField(
                label: '模型名（发给服务商的 model 字段）',
                controller: _modelName,
                monospace: true,
                enabled: _isNew,
                hint: 'deepseek-chat / qwen3-max / ep-2024xxxx-xxxxx',
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 12),
              LabeledTextField(
                label: '本地别名（可选）',
                controller: _displayName,
                hint: '只影响界面显示，例如「便宜的那个」',
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '采样参数',
            subtitle: '温度越高波形越多样。本应用的核心玩法是让模型自由设计波形，'
                '所以默认 0.8 而不是常见的 0.2。',
            children: <Widget>[
              _SliderRow(
                label: '温度 temperature',
                value: _temperature,
                min: LlmModel.minTemperature,
                max: LlmModel.maxTemperature,
                divisions: 20,
                display: _temperature.toStringAsFixed(1),
                onChanged: (value) => setState(() => _temperature = value),
              ),
              const SizedBox(height: 6),
              _SliderRow(
                label: 'top_p',
                value: _topP,
                min: LlmModel.minTopP,
                max: LlmModel.maxTopP,
                divisions: 20,
                display: _topP == 0 ? '不发送' : _topP.toStringAsFixed(2),
                onChanged: (value) => setState(() => _topP = value),
              ),
              const Padding(
                padding: EdgeInsets.only(top: 4),
                child: Text(
                  'top_p 为 0 表示**不发送该参数**，而不是发送 `top_p: 0`。'
                  '发送 0 会让服务商只返回概率最高的那一个 token，等于把模型变哑。',
                  style: TextStyle(fontSize: 11, height: 1.5, color: AppColors.neutral),
                ),
              ),
              const SizedBox(height: 12),
              LabeledTextField(
                label: 'max_tokens',
                controller: _maxTokens,
                keyboardType: TextInputType.number,
                inputFormatters: digitsOnly,
                helper: '输出上限。服务商侧另有更严的限制，这里只拦明显离谱的输入。',
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '能力',
            tone: _supportsTools ? SectionTone.info : SectionTone.warn,
            subtitle: '这三项会影响上下文裁剪与「模型到底能不能下发波形」',
            children: <Widget>[
              SwitchListTile(
                dense: true,
                contentPadding: EdgeInsets.zero,
                value: _supportsTools,
                title: const Text('支持 Function Calling', style: TextStyle(fontSize: 13)),
                subtitle: const Text(
                  '本应用的波形与强度下发完全依赖工具调用。关掉后只能退化成「JSON 约定」模式。',
                  style: TextStyle(fontSize: 11, height: 1.5),
                ),
                onChanged: (on) => setState(() => _supportsTools = on),
              ),
              const SizedBox(height: 8),
              LabeledTextField(
                label: '上下文窗口（token，0 = 未知）',
                controller: _contextWindow,
                keyboardType: TextInputType.number,
                inputFormatters: digitsOnly,
                helper: '未知时按 maxTokens × 8 粗估，这是**故意保守**的：宁早裁剪，'
                    '也不要让服务商因为超限直接拒掉整轮请求（那会表现为「设备突然停了」）。',
                onChanged: (_) => setState(() {}),
              ),
            ],
          ),
          const SizedBox(height: 12),
          SectionCard(
            title: '实际会发出去的样子',
            tone: SectionTone.info,
            dense: true,
            children: <Widget>[
              InfoRow(
                label: 'model',
                value: _modelName.text.trim().isEmpty ? '（未填）' : _modelName.text.trim(),
                monospace: true,
              ),
              InfoRow(label: 'temperature', value: _temperature.toStringAsFixed(1), monospace: true),
              InfoRow(
                label: 'top_p',
                value: _topP == 0 ? '（不发送）' : _topP.toStringAsFixed(2),
                monospace: true,
              ),
              InfoRow(label: 'max_tokens', value: _maxTokens.text.trim(), monospace: true),
            ],
          ),
          const SizedBox(height: 12),
          PrimaryButton(
            label: _isNew ? '新增并返回列表' : '保存',
            icon: Icons.save_outlined,
            expanded: true,
            loading: _busy,
            onPressed: () => _save(existing),
          ),
        ],
      ),
    );
  }
}

/// 带数值回显与两端刻度的滑条行。
class _SliderRow extends StatelessWidget {
  const _SliderRow({
    required this.label,
    required this.value,
    required this.min,
    required this.max,
    required this.divisions,
    required this.display,
    required this.onChanged,
  });

  final String label;
  final double value;
  final double min;
  final double max;
  final int divisions;
  final String display;
  final ValueChanged<double> onChanged;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Text(
                label,
                style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w500),
              ),
            ),
            Text(
              display,
              style: const TextStyle(fontSize: 12, fontFamily: AppColors.mono, color: AppColors.info),
            ),
          ],
        ),
        Slider(
          value: value.clamp(min, max),
          min: min,
          max: max,
          divisions: divisions,
          label: display,
          onChanged: onChanged,
        ),
      ],
    );
  }
}
