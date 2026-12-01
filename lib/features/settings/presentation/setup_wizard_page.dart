import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../../core/llm/provider_presets.dart';
import '../../../core/theme/app_motion.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/llm_providers.dart';
import '../../../routes/route_paths.dart';
import '../../../shared/widgets/app_feedback.dart';
import '../../../shared/widgets/labeled_text_field.dart';
import '../../../shared/widgets/primary_button.dart';
import '../../../shared/widgets/reveal_on_mount.dart';

/// 新手配置向导：三步配好大模型。
///
/// ## 为什么另开一条流程，而不是改「设置 → 服务商 → 编辑 → 模型」
///
/// 老流程要求用户自己理解四件事：什么是 OpenAI 兼容地址、去哪申请 Key、
/// 拉模型清单和种子模型的区别、以及「设为默认」和「当前选中」的关系。
/// 对第一次用的用户，这四步里任意一步走偏，症状都长得一样 ——
/// 「对话页说没有可用模型」，而他从提示里看不出该回到哪一步。
///
/// 向导把这几步**按固定顺序一次做完**，并把术语翻成人话：
/// 选服务商（给推荐与理由）→ 粘贴 Key（告诉去哪拿）→ 自动拉模型、
/// 挑一个支持工具调用的设为当前 → 完成。所有写操作仍然走
/// `LlmProvidersController` / `LlmModelsController`，不绕过任何既有约束
/// （密钥照样只进 SecureStore、地址照样过 `LlmEndpoints.normalizeBaseUrl`）。
///
/// ## 为什么不做成「注册页」
///
/// 配置随时可以重跑（设置页有入口），且已配置的用户可能只是想换一家。
/// 强制首启拦截会让「先看看应用长什么样」变成不可能。
class SetupWizardPage extends ConsumerStatefulWidget {
  const SetupWizardPage({super.key});

  @override
  ConsumerState<SetupWizardPage> createState() => _SetupWizardPageState();
}

enum _Stage { pick, key, running, done }

enum _TaskState { pending, running, done, failed, skipped }

class _SetupWizardPageState extends ConsumerState<SetupWizardPage> {
  final TextEditingController _key = TextEditingController();
  final TextEditingController _search = TextEditingController();
  final TextEditingController _manualModel = TextEditingController();

  _Stage _stage = _Stage.pick;
  ProviderPreset? _selected;
  bool _showAll = false;
  bool _obscure = true;
  bool _busy = false;
  bool _needManualModel = false;
  String? _error;
  String? _modelLabel;

  static const List<String> _taskLabels = <String>[
    '创建服务商配置',
    '保存 API Key',
    '获取可用模型',
    '设为当前模型',
    '检查连通性',
  ];

  List<_TaskState> _tasks = List<_TaskState>.filled(5, _TaskState.pending);

  @override
  void dispose() {
    _key.dispose();
    _search.dispose();
    _manualModel.dispose();
    super.dispose();
  }

  // ---------------------------------------------------------------- 导航

  void _back() {
    if (_stage == _Stage.pick) {
      context.go(RoutePaths.settings);
    } else if (_stage == _Stage.key) {
      setState(() => _stage = _Stage.pick);
    } else if (_stage == _Stage.running) {
      if (!_busy) setState(() => _stage = _Stage.key);
    } else {
      context.go(RoutePaths.chat);
    }
  }

  // ---------------------------------------------------------------- 配置动作

  void _task(int index, _TaskState state) {
    if (!mounted) return;
    setState(() => _tasks[index] = state);
  }

  void _fail(int index, String message) {
    if (!mounted) return;
    setState(() {
      _tasks[index] = _TaskState.failed;
      _busy = false;
      _error = message;
    });
  }

  Future<void> _run() async {
    final preset = _selected;
    if (preset == null || _busy) return;

    setState(() {
      _stage = _Stage.running;
      _busy = true;
      _error = null;
      _needManualModel = false;
      _tasks = List<_TaskState>.filled(5, _TaskState.pending);
    });

    final providers = ref.read(llmProvidersProvider.notifier);
    final models = ref.read(llmModelsProvider.notifier);

    // 1. 导入预置（幂等：重跑向导不会得到两条同样的配置）。
    _task(0, _TaskState.running);
    final imported = await providers.importPreset(preset);
    final provider = imported.valueOrNull;
    if (provider == null) {
      _fail(0, imported.failureOrNull?.message ?? '创建服务商配置失败');
      return;
    }
    _task(0, _TaskState.done);

    // 2. 密钥。本地服务商跳过（requiresApiKey == false）。
    if (preset.requiresApiKey) {
      _task(1, _TaskState.running);
      final saved = await providers.saveApiKey(provider.id, _key.text.trim());
      if (saved.isErr) {
        _fail(1, saved.failureOrNull?.message ?? '密钥保存失败');
        return;
      }
      _task(1, _TaskState.done);
    } else {
      _task(1, _TaskState.skipped);
    }

    // 3. 拿模型名：优先 /models（最新），失败退回预置种子，
    //    再不行用用户手填的名字。三条路缺一不可 —— 有的服务商没有
    //    /models，有的模型名带随机接入点 ID 只能手抄。
    _task(2, _TaskState.running);
    var hasModels = ref.read(modelsOfProviderProvider(provider.id)).isNotEmpty;
    if (!hasModels) {
      final fetched = await providers.fetchModels(provider.id);
      hasModels = ref.read(modelsOfProviderProvider(provider.id)).isNotEmpty;
      if (!hasModels) {
        final seeded = await models.importSeeds(provider.id);
        hasModels = ref.read(modelsOfProviderProvider(provider.id)).isNotEmpty;
        if (!hasModels && _manualModel.text.trim().isNotEmpty) {
          await models.addCustom(
            providerId: provider.id,
            modelName: _manualModel.text.trim(),
          );
          hasModels = ref.read(modelsOfProviderProvider(provider.id)).isNotEmpty;
        }
        if (!hasModels) {
          _fail(
            2,
            '没能自动获取模型清单（${fetched.failureOrNull?.message ?? ''}'
            '${seeded.failureOrNull?.message ?? ''}）。'
            '可以在下面手动填一个模型名再重试，或到「设置 → 服务商」里配置。',
          );
          if (mounted) setState(() => _needManualModel = true);
          return;
        }
      }
    }
    _task(2, _TaskState.done);

    // 4. 选一个**支持工具调用**的模型（波形下发全靠 Function Calling），
    //    设为默认并直接选中 —— 用户不需要知道这两者的区别。
    _task(3, _TaskState.running);
    final available = ref.read(modelsOfProviderProvider(provider.id));
    if (available.isEmpty) {
      _fail(3, '模型清单是空的，请回到上一步重试');
      return;
    }
    final chosen = available.firstWhere(
      (model) => model.supportsTools,
      orElse: () => available.first,
    );
    await models.setDefault(chosen.id);
    ref.read(activeModelIdProvider.notifier).select(chosen.id);
    _modelLabel = '${provider.name} · ${chosen.label}';
    _task(3, _TaskState.done);

    // 5. 探活只作提示：/models 拉通过就已经证明地址与密钥可用，
    //    而个别服务商不实现 /models，探活失败不该把「已配好」改成「失败」。
    _task(4, _TaskState.running);
    final probe = await providers.testConnectivity(provider.id);
    _task(4, probe.isOk ? _TaskState.done : _TaskState.skipped);

    if (!mounted) return;
    setState(() {
      _busy = false;
      _stage = _Stage.done;
    });
  }

  Future<void> _copy(String text) async {
    await Clipboard.setData(ClipboardData(text: text));
    if (!mounted) return;
    AppFeedback.show(context, '已复制，粘贴到浏览器地址栏即可打开', tone: FeedbackTone.success);
  }

  Future<void> _pasteKey() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      final text = data?.text?.trim();
      if (text == null || text.isEmpty || !mounted) return;
      _key.text = text;
      setState(() {});
    } catch (_) {
      // 某些通道（含 widget 测试）没有剪贴板插件；长按输入框仍可粘贴。
    }
  }

  // ---------------------------------------------------------------- 视图

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: AppColors.background,
      body: SafeArea(
        child: DecoratedBox(
          decoration: const BoxDecoration(
            gradient: RadialGradient(
              center: Alignment(0, -0.9),
              radius: 1.1,
              colors: <Color>[Color(0x1AD4AF37), AppColors.background],
              stops: <double>[0, 0.62],
            ),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: <Widget>[
              _Header(stage: _stage, onBack: _back),
              Expanded(
                child: AnimatedSwitcher(
                  duration: AppMotion.normal,
                  switchInCurve: Curves.easeOutCubic,
                  transitionBuilder: (child, animation) => FadeTransition(
                    opacity: animation,
                    child: SlideTransition(
                      position: Tween<Offset>(
                        begin: const Offset(0.04, 0),
                        end: Offset.zero,
                      ).animate(animation),
                      child: child,
                    ),
                  ),
                  child: KeyedSubtree(
                    key: ValueKey<_Stage>(_stage),
                    child: switch (_stage) {
                      _Stage.pick => _buildPick(),
                      _Stage.key => _buildKey(),
                      _Stage.running => _buildRunning(),
                      _Stage.done => _buildDone(),
                    },
                  ),
                ),
              ),
              _buildFooter(),
            ],
          ),
        ),
      ),
    );
  }

  Widget _buildPick() {
    final query = _search.text.trim().toLowerCase();
    final recommended = <ProviderPreset>[
      for (final preset in ProviderPresets.all)
        if (preset.recommended) preset,
    ]..sort((a, b) => a.group.index.compareTo(b.group.index));

    final pool = query.isNotEmpty || _showAll ? ProviderPresets.all : recommended;
    final matches = <ProviderPreset>[
      for (final preset in pool)
        if (query.isEmpty ||
            preset.name.toLowerCase().contains(query) ||
            preset.id.contains(query) ||
            preset.baseUrl.toLowerCase().contains(query))
          preset,
    ];

    return ListView(
      key: const ValueKey('wizard-pick'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      children: <Widget>[
        const _TitleBlock(
          title: '让 AI 帮你生成波形',
          description: '三步就能开始：选一家服务商 → 粘贴密钥 → 其余的交给应用自动配好。'
              '不需要懂接口地址，也不用自己抄模型名。',
        ),
        const SizedBox(height: 16),
        TextField(
          controller: _search,
          onChanged: (_) => setState(() {}),
          decoration: InputDecoration(
            hintText: '搜索服务商，例如 DeepSeek、Ollama',
            prefixIcon: const Icon(Icons.search, size: 18),
            suffixIcon: _search.text.isEmpty
                ? null
                : IconButton(
                    icon: const Icon(Icons.close, size: 16),
                    onPressed: () {
                      _search.clear();
                      setState(() {});
                    },
                  ),
          ),
        ),
        const SizedBox(height: 14),
        Text(
          query.isEmpty && !_showAll ? '为你推荐' : '全部服务商（${matches.length}）',
          style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.goldBright),
        ),
        const SizedBox(height: 8),
        if (matches.isEmpty)
          const Padding(
            padding: EdgeInsets.all(24),
            child: Text('没有找到这家服务商，可以点下面的「手动填写地址」。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 12, color: AppColors.textSecondary)),
          )
        else
          for (var i = 0; i < matches.length; i++)
            RevealOnMount(
              key: ValueKey<String>('preset-${matches[i].id}'),
              delay: AppMotion.stagger(i),
              offsetY: 0,
              child: _PresetTile(
                preset: matches[i],
                selected: _selected?.id == matches[i].id,
                onTap: () => setState(() => _selected = matches[i]),
              ),
            ),
        const SizedBox(height: 6),
        TextButton.icon(
          onPressed: () => setState(() => _showAll = !_showAll),
          icon: Icon(_showAll ? Icons.expand_less : Icons.expand_more, size: 18),
          label: Text(
            _showAll ? '收起，只看推荐' : '显示全部 ${ProviderPresets.all.length} 家服务商',
            style: const TextStyle(fontSize: 12),
          ),
        ),
        TextButton.icon(
          onPressed: () => context.go(RoutePaths.providerAdd),
          icon: const Icon(Icons.tune, size: 17),
          label: const Text('我是高级用户，手动填写地址', style: TextStyle(fontSize: 12)),
        ),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _buildKey() {
    final preset = _selected!;
    if (!preset.requiresApiKey) return _buildLocal(preset);

    return ListView(
      key: const ValueKey('wizard-key'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      children: <Widget>[
        _TitleBlock(
          title: '把 ${preset.name} 的密钥贴进来',
          description: 'API Key 相当于账号密码，只保存在这台手机上。'
              '应用不会把它发到别处，日志里也永远看不到它。',
        ),
        const SizedBox(height: 18),
        if (preset.consoleUrl != null) ...<Widget>[
          const _StepTitle(number: '1', text: '打开控制台，申请一个 API Key'),
          const SizedBox(height: 8),
          _ConsoleCard(url: preset.consoleUrl!, onCopy: () => _copy(preset.consoleUrl!)),
          const SizedBox(height: 16),
        ],
        const _StepTitle(number: '2', text: '在控制台里点「创建 API Key」，然后复制'),
        const SizedBox(height: 6),
        const Padding(
          padding: EdgeInsets.only(left: 30),
          child: Text('通常以 sk- 开头，一串很长的字符；复制时不要带空格或换行。',
              style: TextStyle(fontSize: 12, height: 1.6, color: AppColors.textSecondary)),
        ),
        const SizedBox(height: 16),
        const _StepTitle(number: '3', text: '粘贴到下面（或点右侧的粘贴按钮）'),
        const SizedBox(height: 10),
        LabeledTextField(
          label: 'API Key',
          controller: _key,
          obscure: _obscure,
          hint: preset.apiKeyPrefix == null ? 'sk-…' : '${preset.apiKeyPrefix}…',
          onChanged: (_) => setState(() {}),
          suffix: Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              IconButton(
                icon: const Icon(Icons.content_paste_go_outlined, size: 18),
                tooltip: '从剪贴板粘贴',
                onPressed: _pasteKey,
              ),
              IconButton(
                icon: Icon(_obscure ? Icons.visibility_off_outlined : Icons.visibility_outlined,
                    size: 18),
                tooltip: _obscure ? '显示' : '隐藏',
                onPressed: () => setState(() => _obscure = !_obscure),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        const _PrivacyNote(),
        const SizedBox(height: 12),
      ],
    );
  }

  Widget _buildLocal(ProviderPreset preset) {
    return ListView(
      key: const ValueKey('wizard-local'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      children: <Widget>[
        _TitleBlock(
          title: '${preset.name} 不需要密钥',
          description: '这类服务跑在你自己的电脑上，应用通过局域网或本机地址连过去，不产生费用。',
        ),
        const SizedBox(height: 18),
        const _StepTitle(number: '1', text: '在电脑上安装并启动服务，确认模型已下载'),
        const SizedBox(height: 8),
        _ConsoleCard(
          url: preset.consoleUrl ?? preset.baseUrl,
          label: '官网 / 服务地址',
          onCopy: () => _copy(preset.consoleUrl ?? preset.baseUrl),
        ),
        const SizedBox(height: 16),
        const _StepTitle(number: '2', text: '手机与电脑连到同一个 Wi-Fi'),
        const SizedBox(height: 16),
        const _StepTitle(number: '3', text: '点下面的按钮，应用会自动连上并选好模型'),
        const SizedBox(height: 14),
        const _PrivacyNote(),
      ],
    );
  }

  Widget _buildRunning() {
    final labels = List<String>.from(_taskLabels);
    if (_selected?.requiresApiKey == false) labels[1] = '本地服务 · 无需密钥';

    return ListView(
      key: const ValueKey('wizard-running'),
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
      children: <Widget>[
        const _TitleBlock(
          title: '正在为你配好',
          description: '保存配置、获取模型清单、挑一个支持工具调用的模型 —— 通常几秒钟。',
        ),
        const SizedBox(height: 20),
        for (var i = 0; i < labels.length; i++)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 7),
            child: Row(
              children: <Widget>[
                _TaskIcon(state: _tasks[i]),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    labels[i],
                    style: TextStyle(
                      fontSize: 13,
                      color: _tasks[i] == _TaskState.pending
                          ? AppColors.textMuted
                          : AppColors.textPrimary,
                    ),
                  ),
                ),
              ],
            ),
          ),
        if (_error != null) ...<Widget>[
          const SizedBox(height: 18),
          Container(
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: AppColors.dangerFill,
              borderRadius: BorderRadius.circular(10),
              border: Border.all(color: AppColors.danger.withValues(alpha: 0.5)),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                const Row(
                  children: <Widget>[
                    Icon(Icons.error_outline, size: 16, color: AppColors.danger),
                    SizedBox(width: 8),
                    Text('这一步没成功',
                        style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.danger)),
                  ],
                ),
                const SizedBox(height: 8),
                Text(_error!,
                    style: const TextStyle(fontSize: 12, height: 1.6, color: AppColors.textPrimary)),
                const SizedBox(height: 6),
                const Text('常见原因：密钥没复制完整、网络连不上、或该服务商地址有变化。',
                    style: TextStyle(fontSize: 11, height: 1.6, color: AppColors.textSecondary)),
              ],
            ),
          ),
          if (_needManualModel) ...<Widget>[
            const SizedBox(height: 14),
            LabeledTextField(
              label: '模型名（可选）',
              controller: _manualModel,
              hint: '例如 deepseek-chat',
              helper: '如果自动拉取失败，可以照服务商文档填一个准确的模型名再重试。',
              onChanged: (_) => setState(() {}),
            ),
          ],
        ],
      ],
    );
  }

  Widget _buildDone() {
    return Center(
      key: const ValueKey('wizard-done'),
      child: Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            TweenAnimationBuilder<double>(
              tween: Tween<double>(begin: 0.7, end: 1),
              duration: AppMotion.slow,
              curve: Curves.easeOutBack,
              builder: (context, scale, child) => Transform.scale(scale: scale, child: child),
              child: Container(
                width: 82,
                height: 82,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: AppColors.gold.withValues(alpha: 0.12),
                  border: Border.all(color: AppColors.gold, width: 1.5),
                ),
                child: const Icon(Icons.check_rounded, size: 44, color: AppColors.goldBright),
              ),
            ),
            const SizedBox(height: 22),
            const Text('配置完成',
                style: TextStyle(fontSize: 22, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
            const SizedBox(height: 10),
            const Text('现在可以在对话里让 AI 生成波形了。\n没连设备也能先预览、保存。',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 13, height: 1.7, color: AppColors.textSecondary)),
            if (_modelLabel != null) ...<Widget>[
              const SizedBox(height: 18),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
                decoration: BoxDecoration(
                  color: AppColors.surface,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(color: AppColors.border),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    const Icon(Icons.memory_outlined, size: 15, color: AppColors.gold),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text('当前模型：$_modelLabel',
                          style: const TextStyle(fontSize: 12, color: AppColors.textPrimary)),
                    ),
                  ],
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildFooter() {
    final preset = _selected;
    final canProceed = switch (_stage) {
      _Stage.pick => preset != null,
      _Stage.key => preset != null &&
          (!preset.requiresApiKey || _key.text.trim().isNotEmpty),
      _Stage.running => false,
      _Stage.done => true,
    };

    return Container(
      padding: const EdgeInsets.fromLTRB(20, 12, 20, 16),
      decoration: const BoxDecoration(
        border: Border(top: BorderSide(color: AppColors.border)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          if (_stage == _Stage.running && _error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: PrimaryButton(
                label: '重试',
                icon: Icons.refresh,
                expanded: true,
                onPressed: _run,
              ),
            )
          else
            PrimaryButton(
              label: switch (_stage) {
                _Stage.pick => '下一步',
                _Stage.key => '自动完成配置',
                _Stage.running => '正在配置…',
                _Stage.done => '开始对话',
              },
              icon: _stage == _Stage.done ? Icons.forum_outlined : Icons.arrow_forward_rounded,
              expanded: true,
              loading: _stage == _Stage.running && _error == null,
              onPressed: !canProceed
                  ? null
                  : () {
                      if (_stage == _Stage.pick) {
                        setState(() => _stage = _Stage.key);
                      } else if (_stage == _Stage.key) {
                        _run();
                      } else if (_stage == _Stage.done) {
                        context.go(RoutePaths.chat);
                      }
                    },
            ),
          if (_stage == _Stage.running && _error != null)
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: TextButton(
                onPressed: () => setState(() => _stage = _Stage.key),
                child: const Text('返回上一步', style: TextStyle(fontSize: 12)),
              ),
            ),
          if (_stage == _Stage.pick)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                preset == null ? '先选一家服务商' : '已选择：${preset.name}',
                textAlign: TextAlign.center,
                style: const TextStyle(fontSize: 11, color: AppColors.textMuted),
              ),
            ),
        ],
      ),
    );
  }
}

// ---------------------------------------------------------------- 小部件

class _Header extends StatelessWidget {
  const _Header({required this.stage, required this.onBack});

  final _Stage stage;
  final VoidCallback onBack;

  @override
  Widget build(BuildContext context) {
    final step = switch (stage) {
      _Stage.pick => 1,
      _Stage.key => 2,
      _Stage.running => 3,
      _Stage.done => 3,
    };
    return Padding(
      padding: const EdgeInsets.fromLTRB(8, 8, 20, 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              IconButton(onPressed: onBack, icon: const Icon(Icons.arrow_back_rounded, size: 20)),
              const Icon(Icons.auto_awesome, size: 15, color: AppColors.gold),
              const SizedBox(width: 6),
              const Text('AOWU · 快速配置',
                  style: TextStyle(fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.goldBright)),
              const Spacer(),
              Text('第 $step / 3 步',
                  style: const TextStyle(fontSize: 12, color: AppColors.textSecondary)),
            ],
          ),
          const SizedBox(height: 8),
          TweenAnimationBuilder<double>(
            tween: Tween<double>(begin: 0, end: step / 3),
            duration: AppMotion.normal,
            curve: Curves.easeOutCubic,
            builder: (context, value, _) => ClipRRect(
              borderRadius: BorderRadius.circular(3),
              child: LinearProgressIndicator(
                value: value,
                minHeight: 3,
                backgroundColor: AppColors.surfaceAlt,
                color: AppColors.gold,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _TitleBlock extends StatelessWidget {
  const _TitleBlock({required this.title, required this.description});

  final String title;
  final String description;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Text(title,
            style: const TextStyle(
                fontSize: 21, fontWeight: FontWeight.w600, height: 1.4, color: AppColors.textPrimary)),
        const SizedBox(height: 8),
        Text(description,
            style: const TextStyle(fontSize: 13, height: 1.7, color: AppColors.textSecondary)),
      ],
    );
  }
}

class _StepTitle extends StatelessWidget {
  const _StepTitle({required this.number, required this.text});

  final String number;
  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Container(
          width: 22,
          height: 22,
          decoration: BoxDecoration(
            color: AppColors.gold.withValues(alpha: 0.14),
            shape: BoxShape.circle,
            border: Border.all(color: AppColors.gold.withValues(alpha: 0.6)),
          ),
          child: Center(
            child: Text(number,
                style: const TextStyle(fontSize: 11, fontWeight: FontWeight.w700, color: AppColors.goldBright)),
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(text,
              style: const TextStyle(fontSize: 13, fontWeight: FontWeight.w500, color: AppColors.textPrimary)),
        ),
      ],
    );
  }
}

class _ConsoleCard extends StatelessWidget {
  const _ConsoleCard({required this.url, required this.onCopy, this.label = '申请地址'});

  final String url;
  final VoidCallback onCopy;
  final String label;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.fromLTRB(12, 10, 8, 10),
      decoration: BoxDecoration(
        color: AppColors.surface,
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.border),
      ),
      child: Row(
        children: <Widget>[
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Text(label, style: const TextStyle(fontSize: 11, color: AppColors.textMuted)),
                const SizedBox(height: 3),
                Text(url,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(fontSize: 12, color: AppColors.goldBright)),
              ],
            ),
          ),
          IconButton(
            onPressed: onCopy,
            icon: const Icon(Icons.copy_all_outlined, size: 18),
            tooltip: '复制地址',
          ),
        ],
      ),
    );
  }
}

class _PrivacyNote extends StatelessWidget {
  const _PrivacyNote();

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: AppColors.gold.withValues(alpha: 0.07),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: AppColors.gold.withValues(alpha: 0.25)),
      ),
      child: const Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Icon(Icons.lock_outline, size: 16, color: AppColors.gold),
          SizedBox(width: 8),
          Expanded(
            child: Text('密钥只保存在本机加密存储中，界面上不会显示明文，也不会写进日志或导出文件。',
                style: TextStyle(fontSize: 11, height: 1.6, color: AppColors.textSecondary)),
          ),
        ],
      ),
    );
  }
}

class _PresetTile extends StatelessWidget {
  const _PresetTile({required this.preset, required this.selected, required this.onTap});

  final ProviderPreset preset;
  final bool selected;
  final VoidCallback onTap;

  static const Map<String, String> _tips = <String, String>{
    'deepseek': '国内直连 · 便宜稳定 · 新手首选',
    'xiaomi-mimo': '国内直连 · 中文好 · 有免费额度',
    'dashscope-qwen': '国内直连 · 阿里生态 · 工具调用稳',
    'openai': '功能最全 · 需要海外网络与境外支付',
    'openrouter': '一个 Key 用多家模型 · 需要海外网络',
    'ollama-local': '完全本机运行 · 免费 · 不需要 Key',
  };

  @override
  Widget build(BuildContext context) {
    final tip = _tips[preset.id] ?? switch (preset.group) {
          ProviderPresetGroup.cn => '国内直连 · 中文场景稳定',
          ProviderPresetGroup.global => '国际服务商 · 通常需要自行解决网络',
          ProviderPresetGroup.local => '本机 / 局域网推理 · 不产生费用',
        };

    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: GestureDetector(
        onTap: onTap,
        child: AnimatedContainer(
          duration: AppMotion.quick,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
          decoration: BoxDecoration(
            color: selected ? AppColors.gold.withValues(alpha: 0.11) : AppColors.surface,
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? AppColors.gold : AppColors.border,
              width: selected ? 1.4 : 1,
            ),
          ),
          child: Row(
            children: <Widget>[
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: (selected ? AppColors.gold : AppColors.textSecondary).withValues(alpha: 0.12),
                  borderRadius: BorderRadius.circular(9),
                ),
                child: Icon(
                  preset.requiresApiKey ? Icons.cloud_outlined : Icons.computer_outlined,
                  size: 18,
                  color: selected ? AppColors.goldBright : AppColors.textSecondary,
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: <Widget>[
                    Text(preset.name,
                        style: const TextStyle(
                            fontSize: 13, fontWeight: FontWeight.w600, color: AppColors.textPrimary)),
                    const SizedBox(height: 3),
                    Text(tip,
                        style: const TextStyle(fontSize: 11, height: 1.5, color: AppColors.textSecondary)),
                  ],
                ),
              ),
              Icon(
                selected ? Icons.check_circle_rounded : Icons.radio_button_unchecked,
                size: 19,
                color: selected ? AppColors.gold : AppColors.textMuted,
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TaskIcon extends StatelessWidget {
  const _TaskIcon({required this.state});

  final _TaskState state;

  @override
  Widget build(BuildContext context) {
    return AnimatedSwitcher(
      duration: AppMotion.quick,
      child: switch (state) {
        _TaskState.pending => const Icon(Icons.radio_button_unchecked,
            key: ValueKey('pending'), size: 18, color: AppColors.textMuted),
        _TaskState.running => const SizedBox(
            key: ValueKey('running'),
            width: 18,
            height: 18,
            child: CircularProgressIndicator(strokeWidth: 2),
          ),
        _TaskState.done => const Icon(Icons.check_circle_rounded,
            key: ValueKey('done'), size: 18, color: AppColors.gold),
        _TaskState.failed => const Icon(Icons.error_rounded,
            key: ValueKey('failed'), size: 18, color: AppColors.danger),
        _TaskState.skipped => const Icon(Icons.remove_circle_outline,
            key: ValueKey('skipped'), size: 18, color: AppColors.textMuted),
      },
    );
  }
}
