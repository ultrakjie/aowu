import 'package:meta/meta.dart';

import 'llm_endpoints.dart';
import 'llm_model.dart';
import 'llm_provider.dart';

/// 预置服务商的分组，仅用于设置页分区展示与排序。
enum ProviderPresetGroup {
  cn('国内主流'),
  global('国际主流'),
  local('本地 / 自建');

  const ProviderPresetGroup(this.label);

  final String label;
}

/// 预置的**种子模型**。
///
/// 只放「模型标识 + 少量元信息」，不放温度 / maxTokens 等可调参数 ——
/// 那些应当由用户在模型详情页按自己的用法决定，预置不该替用户做这个决定。
@immutable
class PresetModel {
  const PresetModel(
    this.modelName, {
    this.displayName,
    this.contextWindow = 0,
    this.supportsTools = true,
  });

  /// 传给 API 的 `model` 字段，必须与服务商文档一致。
  final String modelName;

  /// 中文展示名，例如「MiMo V2.6 Pro（旗舰·全模态）」。
  final String? displayName;

  /// 0 = 未知。
  final int contextWindow;

  final bool supportsTools;
}

/// 一个服务商预置条目。
///
/// **预置不是配置，是模板。** 用户「添加」某个预置后得到的是一个独立的
/// [LlmProvider] 实例，之后改 `baseUrl` / 改名都不影响本预置。
///
/// ## 为什么预置的主体是「服务商」而不是「模型」
///
/// 服务商的 `baseUrl`、控制台地址、Key 前缀都很**稳定**（多年不变），
/// 而模型名**必然过期** —— 最直接的证据就是小米 MiMo：V2.5 系列
/// 2026-10-21 就要下线，V2.6 系列 2026-09-22 才发布。
/// 如果把模型名当成预置的核心，这个列表几个月后就会变成一堆 404。
///
/// 因此本目录的策略是：
/// 1. 服务商信息尽量准；模型名只作**种子**（见 [seedModels]），可一键拉取刷新；
/// 2. 对模型迭代极快或模型名带随机接入点 ID 的服务商（OpenAI、Gemini、
///    硅基流动、火山方舟等），**宁可留空**也不写一个很可能已经失效的名字。
@immutable
class ProviderPreset {
  const ProviderPreset({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.group,
    this.consoleUrl,
    this.docsUrl,
    this.apiKeyPrefix,
    this.requiresApiKey = true,
    this.supportsModelListing = true,
    this.openAiCompatible = true,
    this.recommended = false,
    this.seedModels = const <PresetModel>[],
    this.note,
  });

  /// 稳定标识，用于去重与「是否已添加过」判断。永不复用。
  final String id;

  final String name;

  /// 接口根地址。注意**不保证**以 `/v1` 结尾（智谱是 `/api/paas/v4`，
  /// 火山方舟是 `/api/v3`，Gemini 是 `/v1beta/openai`）。
  final String baseUrl;

  final ProviderPresetGroup group;

  /// 「去申请 API Key」的跳转地址。
  final String? consoleUrl;

  final String? docsUrl;

  /// Key 的前缀，用于输入时的即时提示（不阻断保存）。
  final String? apiKeyPrefix;

  final bool requiresApiKey;

  /// 是否实现了 `GET {baseUrl}/models`。绝大多数 OpenAI 兼容服务商都实现了。
  final bool supportsModelListing;

  final bool openAiCompatible;

  /// 是否在设置页首屏作为推荐项直接露出。
  final bool recommended;

  /// 种子模型。可能为空 —— 见类文档的说明。
  final List<PresetModel> seedModels;

  /// 面向用户的注意事项，会原样显示在设置页。
  final String? note;

  bool get hasSeedModels => seedModels.isNotEmpty;

  /// 生成一个可持久化的服务商配置。
  ///
  /// [id] 由调用方生成（uuid），因为预置是共享常量，不能携带实例 id。
  LlmProvider toProvider({
    required String id,
    String apiKeyRef = '',
    String? name,
    String? baseUrl,
  }) {
    return LlmProvider(
      id: id,
      name: name ?? this.name,
      // 预置里的 baseUrl 本身已是规范形态，但 [baseUrl] 是用户可覆盖的口子，
      // 所以这里统一再过一次（`LlmProvider` 是 const 构造函数，内部不能调函数）。
      baseUrl: LlmEndpoints.normalizeBaseUrl(baseUrl ?? this.baseUrl),
      apiKeyRef: apiKeyRef,
      requiresApiKey: requiresApiKey,
      openAiCompatible: openAiCompatible,
      presetId: this.id,
    );
  }

  /// 生成种子模型列表。
  ///
  /// id 用 [LlmModel.seedId] 而非 uuid，因此**反复调用是幂等的**：
  /// 上游去重后，用户连点两次「导入预置模型」不会得到重复项。
  List<LlmModel> toSeedModels(String providerId) {
    return [
      for (final model in seedModels)
        LlmModel(
          id: LlmModel.seedId(providerId, model.modelName),
          providerId: providerId,
          modelName: model.modelName,
          displayName: model.displayName,
          contextWindow: model.contextWindow,
          supportsTools: model.supportsTools,
        ),
    ];
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) || (other is ProviderPreset && other.id == id);

  @override
  int get hashCode => id.hashCode;

  @override
  String toString() => 'ProviderPreset($id, $name, $baseUrl)';
}

/// 预置服务商目录。
///
/// ## 维护方式
///
/// 这里的每一条都经过官方文档核对，核对日期见 [verifiedAt]。
/// **改动前先查官方文档**，不要凭记忆改 —— 一个错的 `baseUrl` 造成的
/// 现象是 404 或「密钥无效」，用户很难自行定位。
///
/// 新增服务商时的检查清单：
/// 1. `baseUrl` 是否为 OpenAI 兼容入口（不是原生协议入口）？
///    —— 反例：DashScope 必须带 `/compatible-mode`，阿里云另有一个
///    原生入口 `dashscope.aliyuncs.com/api/v1`，两者不通用。
/// 2. 版本段是 `/v1` 吗？—— 智谱是 `/v4`、火山方舟是 `/v3`、百度是 `/v2`。
/// 3. 模型名有斜杠吗？—— 硅基流动 / OpenRouter / Together 有。
/// 4. 是否需要先建「推理接入点」？—— 火山方舟需要，此时 model 是 `ep-xxx`。
/// 5. 是否已验证过 Function Calling 与 OpenAI 行为一致？—— 不确定就写进 note。
abstract final class ProviderPresets {
  /// 种子模型与端点的核对日期。
  ///
  /// 设置页应把这个日期显示出来，让用户知道「预置可能已经过期多久了」——
  /// 这比假装预置永远最新要诚实得多。
  static const String verifiedAt = '2026-09-23';

  static const List<ProviderPreset> all = <ProviderPreset>[
    // ─────────────────────────── 国内主流 ───────────────────────────

    ProviderPreset(
      id: 'xiaomi-mimo',
      name: '小米 MiMo',
      baseUrl: 'https://api.xiaomimimo.com/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://platform.xiaomimimo.com',
      docsUrl:
          'https://platform.xiaomimimo.com/docs/zh-CN/quick-start/first-api-call',
      apiKeyPrefix: 'sk-',
      recommended: true,
      seedModels: <PresetModel>[
        PresetModel(
          'mimo-v2.6-pro',
          displayName: 'MiMo V2.6 Pro（旗舰 · 全模态）',
          contextWindow: 1048576,
        ),
        PresetModel(
          'mimo-v2.6-flash',
          displayName: 'MiMo V2.6 Flash（高智能 · 低成本）',
          contextWindow: 1048576,
        ),
        PresetModel(
          'mimo-v2.6-pro-ultraspeed',
          displayName: 'MiMo V2.6 Pro UltraSpeed（低延迟）',
          contextWindow: 1048576,
        ),
      ],
      note: '小米自研，全模态（文本 / 图片 / 视频 / 音频输入），1M 上下文。'
          '同时提供 Anthropic 兼容端点（/anthropic），本应用只用其 OpenAI 兼容端点。'
          '⚠️ 旧版 mimo-v2.5 系列（个人版）将于 2026-10-21 下线，请直接用 V2.6。'
          '若走 Token Plan 订阅而非按量付费，baseUrl 要换成 '
          'https://token-plan-cn.xiaomimimo.com/v1，Key 前缀为 tp- 或 ttp-。',
    ),

    ProviderPreset(
      id: 'deepseek',
      name: 'DeepSeek 深度求索',
      baseUrl: 'https://api.deepseek.com/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://platform.deepseek.com',
      docsUrl: 'https://api-docs.deepseek.com',
      apiKeyPrefix: 'sk-',
      recommended: true,
      seedModels: <PresetModel>[
        PresetModel('deepseek-chat', displayName: 'DeepSeek Chat（通用）'),
        PresetModel(
          'deepseek-reasoner',
          displayName: 'DeepSeek Reasoner（推理）',
          supportsTools: false,
        ),
      ],
      note: 'deepseek-chat / deepseek-reasoner 是**指向最新版本的别名**，'
          '不会随版本升级而失效，所以这里刻意用别名而不是写死具体版本号。'
          '注意 reasoner 系列在多数版本下不支持 Function Calling，'
          '而本应用的波形下发依赖工具调用 —— 需要工具调用时请选 chat。',
    ),

    ProviderPreset(
      id: 'dashscope-qwen',
      name: '阿里云百炼 · 通义千问',
      baseUrl: 'https://dashscope.aliyuncs.com/compatible-mode/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://bailian.console.aliyun.com',
      docsUrl: 'https://help.aliyun.com/zh/model-studio',
      apiKeyPrefix: 'sk-',
      recommended: true,
      seedModels: <PresetModel>[
        PresetModel('qwen3-max', displayName: 'Qwen3 Max'),
        PresetModel(
          'qwen3-max-thinking',
          displayName: 'Qwen3 Max Thinking（推理）',
        ),
        PresetModel('qwen3-coder-plus', displayName: 'Qwen3 Coder Plus'),
      ],
      note: 'baseUrl **必须带 /compatible-mode 前缀**。'
          '若写成 https://dashscope.aliyuncs.com/api/v1 则会打到原生协议入口，'
          '请求格式完全不同，报错信息却只是鉴权或参数错误，很难定位。'
          '新用户通常有免费额度。',
    ),

    ProviderPreset(
      id: 'zhipu-glm',
      name: '智谱 GLM',
      baseUrl: 'https://open.bigmodel.cn/api/paas/v4',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://open.bigmodel.cn',
      docsUrl: 'https://docs.bigmodel.cn',
      seedModels: <PresetModel>[
        PresetModel('glm-4-plus', displayName: 'GLM-4 Plus'),
        PresetModel('glm-4-flash', displayName: 'GLM-4 Flash（有免费额度）'),
      ],
      note: 'baseUrl 的版本段是 **v4 而非 v1**，写成 /v1 会直接 404。'
          'glm-4-flash 长期提供免费额度，适合先跑通链路再接付费模型。',
    ),

    ProviderPreset(
      id: 'moonshot-kimi',
      name: '月之暗面 Kimi',
      baseUrl: 'https://api.moonshot.cn/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://platform.moonshot.cn',
      docsUrl: 'https://platform.moonshot.cn/docs',
      apiKeyPrefix: 'sk-',
      seedModels: <PresetModel>[
        PresetModel('kimi-k2.5', displayName: 'Kimi K2.5'),
        PresetModel(
          'kimi-k2.5-thinking',
          displayName: 'Kimi K2.5 Thinking（推理）',
        ),
      ],
      note: '长上下文是其主要特点。注意旧版 moonshot-v1-8k / 128k 系列'
          '已逐步被 kimi-k2 系列取代。',
    ),

    ProviderPreset(
      id: 'minimax',
      name: 'MiniMax',
      baseUrl: 'https://api.minimaxi.com/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://platform.minimaxi.com',
      docsUrl: 'https://platform.minimax.cn/docs/api-reference/text-openai-api',
      seedModels: <PresetModel>[
        PresetModel('MiniMax-M2.7', displayName: 'MiniMax M2.7'),
        PresetModel(
          'MiniMax-M2.7-highspeed',
          displayName: 'MiniMax M2.7 Highspeed（约 100 TPS）',
        ),
        PresetModel('MiniMax-M3', displayName: 'MiniMax M3'),
      ],
      note: '国内站 api.minimaxi.com，国际站 api.minimax.io，'
          '两者账号体系与计费**互不相通**，Key 与 baseUrl 必须配套，混用会直接鉴权失败。'
          '注意 minimaxi 比 minimax **多一个 i**。'
          '多轮 Function Calling 必须把完整的 assistant 消息（含 tool_calls）回传，'
          '否则思维链断裂会报错。',
    ),

    ProviderPreset(
      id: 'volcengine-ark',
      name: '火山方舟 · 豆包',
      baseUrl: 'https://ark.cn-beijing.volces.com/api/v3',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://console.volcengine.com/ark',
      docsUrl: 'https://www.volcengine.com/docs/82379',
      seedModels: <PresetModel>[
        PresetModel('doubao-seed-2.0-pro', displayName: '豆包 Seed 2.0 Pro'),
        PresetModel('doubao-seed-2.0-lite', displayName: '豆包 Seed 2.0 Lite'),
        PresetModel('doubao-seed-2.0-mini', displayName: '豆包 Seed 2.0 Mini'),
      ],
      note: '多数情况下要先在控制台创建「推理接入点」，此时 model 字段应填'
          '**接入点 ID**（形如 ep-2024xxxx-xxxxx）而不是模型英文名。'
          '部分模型也允许直接填模型名，以控制台显示为准。'
          '版本段是 /api/v3。',
    ),

    ProviderPreset(
      id: 'siliconflow',
      name: '硅基流动 SiliconFlow',
      baseUrl: 'https://api.siliconflow.cn/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://cloud.siliconflow.cn',
      docsUrl: 'https://docs.siliconflow.cn',
      apiKeyPrefix: 'sk-',
      seedModels: <PresetModel>[],
      note: '聚合大量开源模型的推理平台，模型名形如 '
          'deepseek-ai/DeepSeek-V3、Qwen/Qwen3-235B-A22B —— **含斜杠**，'
          '复制时不要漏掉。该平台模型上下架频繁，此处刻意不预置模型名，'
          '请点「拉取模型列表」获取当前可用项。',
    ),

    ProviderPreset(
      id: 'stepfun',
      name: '阶跃星辰 StepFun',
      baseUrl: 'https://api.stepfun.com/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://platform.stepfun.com',
      docsUrl: 'https://platform.stepfun.com/docs',
      seedModels: <PresetModel>[
        PresetModel('step-3.5-flash', displayName: 'Step 3.5 Flash（低延迟）'),
      ],
      note: '除文本外还提供实时语音与视觉模型，本应用只用文本对话能力。',
    ),

    ProviderPreset(
      id: 'tencent-hunyuan',
      name: '腾讯混元',
      baseUrl: 'https://api.hunyuan.cloud.tencent.com/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://console.cloud.tencent.com/hunyuan',
      docsUrl: 'https://cloud.tencent.com/document/product/1729',
      seedModels: <PresetModel>[
        PresetModel('hunyuan-turbo-s', displayName: '混元 TurboS'),
      ],
      note: '需先在腾讯云控制台开通混元服务并创建 API Key。'
          '混元的模型名带版本后缀（如 -s / -latest），以控制台为准。',
    ),

    ProviderPreset(
      id: 'baidu-qianfan',
      name: '百度千帆 · 文心',
      baseUrl: 'https://qianfan.baidubce.com/v2',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://console.bce.baidu.com/qianfan',
      docsUrl: 'https://cloud.baidu.com/doc/qianfan-api',
      seedModels: <PresetModel>[
        PresetModel('ernie-4.5-8k', displayName: '文心 ERNIE 4.5 8K'),
        PresetModel('ernie-speed-128k', displayName: '文心 Speed 128K（长文本）'),
      ],
      note: 'OpenAI 兼容层的版本段是 **v2**，鉴权用 Bearer API Key。'
          '注意不要与旧版千帆的 access_token（先换 token 再调用）流程混淆，'
          '两者请求头格式不同。',
    ),

    ProviderPreset(
      id: 'xfyun-spark',
      name: '讯飞星火',
      baseUrl: 'https://spark-api-open.xf-yun.com/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://console.xfyun.cn',
      docsUrl: 'https://www.xfyun.cn/doc/spark/HTTP%E8%B0%83%E7%94%A8%E6%96%87%E6%A1%A3.html',
      seedModels: <PresetModel>[
        PresetModel('spark-v4.0-ultra', displayName: '星火 4.0 Ultra'),
      ],
      note: '注意域名里的 **-open**：这是 OpenAI 兼容入口。'
          '星火另有基于 WebSocket 的旧协议入口，与本应用不兼容。',
    ),

    ProviderPreset(
      id: 'baichuan',
      name: '百川智能',
      baseUrl: 'https://api.baichuan-ai.com/v1',
      group: ProviderPresetGroup.cn,
      consoleUrl: 'https://platform.baichuan-ai.com',
      docsUrl: 'https://platform.baichuan-ai.com/docs/api',
      seedModels: <PresetModel>[
        PresetModel('baichuan4-turbo', displayName: 'Baichuan4 Turbo'),
      ],
    ),

    // ─────────────────────────── 国际主流 ───────────────────────────

    ProviderPreset(
      id: 'openai',
      name: 'OpenAI',
      baseUrl: 'https://api.openai.com/v1',
      group: ProviderPresetGroup.global,
      consoleUrl: 'https://platform.openai.com/api-keys',
      docsUrl: 'https://platform.openai.com/docs/api-reference/chat',
      apiKeyPrefix: 'sk-',
      recommended: true,
      seedModels: <PresetModel>[],
      note: '模型迭代最快的一家，因此刻意不预置模型名 —— '
          '请点「拉取模型列表」，或从官方文档复制当前模型名。'
          '国内网络访问需要自行解决。'
          '该服务商是 OpenAI 协议的定义者，兼容性最好。',
    ),

    ProviderPreset(
      id: 'openrouter',
      name: 'OpenRouter',
      baseUrl: 'https://openrouter.ai/api/v1',
      group: ProviderPresetGroup.global,
      consoleUrl: 'https://openrouter.ai/keys',
      docsUrl: 'https://openrouter.ai/docs',
      apiKeyPrefix: 'sk-or-',
      recommended: true,
      seedModels: <PresetModel>[],
      note: '一个 Key 调用数百个模型，模型名形如 openai/gpt-4o、'
          'anthropic/claude-sonnet-4（**含斜杠，且带厂商前缀**）。'
          '无法直连 OpenAI / Anthropic 官方时，这是最省事的替代入口。'
          '注意中转层的工具调用兼容性可能因上游而异。',
    ),

    ProviderPreset(
      id: 'anthropic',
      name: 'Anthropic Claude',
      baseUrl: 'https://api.anthropic.com/v1',
      group: ProviderPresetGroup.global,
      consoleUrl: 'https://console.anthropic.com',
      docsUrl: 'https://docs.anthropic.com',
      apiKeyPrefix: 'sk-ant-',
      seedModels: <PresetModel>[],
      note: '官方协议是 Messages，其 OpenAI 兼容层**只覆盖基础对话**，'
          'Function Calling 与并行工具调用的行为与 OpenAI 并不完全一致。'
          '本应用的波形下发**完全依赖工具调用**，因此若在 Claude 上出现'
          '「模型不调用工具 / 工具参数格式异常」，属于兼容层限制而非配置错误 —— '
          '这种场景建议改用 DeepSeek / Qwen / MiMo 等原生 OpenAI 协议的服务商。',
    ),

    ProviderPreset(
      id: 'google-gemini',
      name: 'Google Gemini',
      baseUrl: 'https://generativelanguage.googleapis.com/v1beta/openai',
      group: ProviderPresetGroup.global,
      consoleUrl: 'https://aistudio.google.com/apikey',
      docsUrl: 'https://ai.google.dev/gemini-api/docs/openai',
      apiKeyPrefix: 'AIza',
      seedModels: <PresetModel>[],
      note: 'baseUrl 带 /v1beta/openai 兼容层前缀（保存时会自动去掉尾斜杠）。'
          '鉴权用 Authorization: Bearer，与官方文档里 ?key= 的写法不同，'
          '别按官方示例去拼 query 参数。',
    ),

    ProviderPreset(
      id: 'xai-grok',
      name: 'xAI Grok',
      baseUrl: 'https://api.x.ai/v1',
      group: ProviderPresetGroup.global,
      consoleUrl: 'https://console.x.ai',
      docsUrl: 'https://docs.x.ai',
      seedModels: <PresetModel>[
        PresetModel('grok-4.3', displayName: 'Grok 4.3', contextWindow: 1000000),
        PresetModel(
          'grok-4.1-fast',
          displayName: 'Grok 4.1 Fast（低成本 · 2M 上下文）',
          contextWindow: 2000000,
        ),
      ],
      note: '**注意区分 Grok 与 Groq**：Grok 是 xAI 的模型（本条目），'
          'Groq 是做推理硬件的公司（另一个条目）。',
    ),

    ProviderPreset(
      id: 'groq',
      name: 'Groq',
      baseUrl: 'https://api.groq.com/openai/v1',
      group: ProviderPresetGroup.global,
      consoleUrl: 'https://console.groq.com/keys',
      docsUrl: 'https://console.groq.com/docs',
      apiKeyPrefix: 'gsk_',
      seedModels: <PresetModel>[
        PresetModel('llama-3.3-70b-versatile', displayName: 'Llama 3.3 70B'),
        PresetModel('gpt-oss-120b', displayName: 'GPT-OSS 120B'),
      ],
      note: '主打极快推理（自研 LPU 硬件）。'
          '注意 path 里多一段 **/openai**（与其他服务商不同）。'
          '个别 OpenAI 参数（logprobs、logit_bias）不支持。',
    ),

    ProviderPreset(
      id: 'mistral',
      name: 'Mistral AI',
      baseUrl: 'https://api.mistral.ai/v1',
      group: ProviderPresetGroup.global,
      consoleUrl: 'https://console.mistral.ai',
      docsUrl: 'https://docs.mistral.ai',
      seedModels: <PresetModel>[],
      note: '欧洲厂商。其 OpenAI 兼容层标记为「Chat only」，'
          '且在中文人设与中文工具描述下的表现通常弱于国产模型，'
          '本应用的中文场景可能不理想。',
    ),

    ProviderPreset(
      id: 'together',
      name: 'Together AI',
      baseUrl: 'https://api.together.xyz/v1',
      group: ProviderPresetGroup.global,
      consoleUrl: 'https://api.together.ai/settings/api-keys',
      docsUrl: 'https://docs.together.ai',
      seedModels: <PresetModel>[
        PresetModel(
          'meta-llama/Llama-3.3-70B-Instruct-Turbo',
          displayName: 'Llama 3.3 70B Turbo',
          contextWindow: 131072,
        ),
      ],
      note: '模型名形如 vendor/model（**含斜杠**）。',
    ),

    // ─────────────────────────── 本地 / 自建 ───────────────────────────

    ProviderPreset(
      id: 'ollama-local',
      name: 'Ollama（本机）',
      baseUrl: 'http://localhost:11434/v1',
      group: ProviderPresetGroup.local,
      consoleUrl: 'https://ollama.com/download',
      docsUrl: 'https://github.com/ollama/ollama/blob/main/docs/openai.md',
      requiresApiKey: false,
      recommended: true,
      seedModels: <PresetModel>[],
      note: '需先在电脑上运行 ollama serve。'
          '⚠️ **Android 端访问不到电脑的 localhost**：App 跑在 Android 模拟器时'
          '地址要改成 http://10.0.2.2:11434/v1；'
          '真机则需填电脑的局域网 IP，并在电脑上设 OLLAMA_HOST=0.0.0.0 才允许外部访问。'
          '本地小模型通常**不支持可靠的 Function Calling**，'
          '而本应用的波形下发依赖它，请优先选支持工具调用的模型。',
    ),

    ProviderPreset(
      id: 'lmstudio-local',
      name: 'LM Studio（本机）',
      baseUrl: 'http://localhost:1234/v1',
      group: ProviderPresetGroup.local,
      consoleUrl: 'https://lmstudio.ai',
      requiresApiKey: false,
      seedModels: <PresetModel>[],
      note: '在 LM Studio 里开启 Local Server 即可。'
          'Android 模拟器同样要改用 http://10.0.2.2:1234/v1。',
    ),

    ProviderPreset(
      id: 'vllm-self',
      name: 'vLLM / 自建服务',
      baseUrl: 'http://localhost:8000/v1',
      group: ProviderPresetGroup.local,
      docsUrl: 'https://docs.vllm.ai',
      requiresApiKey: false,
      seedModels: <PresetModel>[],
      note: 'vLLM / llama.cpp / TGI 等自建推理服务的默认 OpenAI 兼容入口。'
          '⚠️ 自建服务如果不配置 --api-key，同一局域网内任何人都能调用你的算力，'
          '建议设上之后在 App 里也一并填写。',
    ),
  ];

  /// 首屏推荐的条目（国内优先，因为中文场景 + 访问稳定性）。
  static List<ProviderPreset> get recommended =>
      [for (final preset in all) if (preset.recommended) preset];

  /// 按分组筛选，保持 [all] 中的原始顺序。
  static List<ProviderPreset> byGroup(ProviderPresetGroup group) =>
      [for (final preset in all) if (preset.group == group) preset];

  /// 按 id 查找；未匹配返回 `null`（调用方可能是「预置已被移除」的正常情况）。
  static ProviderPreset? byId(String id) {
    for (final preset in all) {
      if (preset.id == id) return preset;
    }
    return null;
  }

  /// 该服务商是否已在用户配置列表中出现过（用于设置页显示「已添加」）。
  static bool isAlreadyAdded(String presetId, Iterable<LlmProvider> providers) {
    for (final provider in providers) {
      if (provider.presetId == presetId) return true;
    }
    return false;
  }
}
