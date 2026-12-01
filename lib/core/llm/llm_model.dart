import 'package:meta/meta.dart';

import '../utils/json_coerce.dart';

/// `copyWith` 的哨兵：区分「没传该参数」与「显式置 null」。见 [LlmModel.copyWith]。
const Object _unset = Object();

/// 一个具体的模型配置。
///
/// 「服务商 → 模型」是一对多：同一个 DeepSeek 服务商下可以并存
/// `deepseek-chat` 与 `deepseek-reasoner`，两者可以带不同的默认温度。
///
/// 与 `LlmProvider` 一样，本对象**不含任何密钥**，可安全持久化与导出。
@immutable
class LlmModel {
  const LlmModel({
    required this.id,
    required this.providerId,
    required this.modelName,
    this.displayName,
    this.temperature = defaultTemperature,
    this.maxTokens = defaultMaxTokens,
    this.topP = defaultTopP,
    this.supportsTools = true,
    this.contextWindow = 0,
    this.isDefault = false,
  });

  /// 温度默认值。
  ///
  /// 取 0.8（偏发散）而非 0.2：本应用的核心玩法是让大模型**自由生成波形**，
  /// 温度过低会让每次生成的波形趋于雷同，直接削弱产品体验。
  static const double defaultTemperature = 0.8;

  static const int defaultMaxTokens = 2048;

  /// `topP` 的默认值是 0，语义为**不发送该参数**（而不是发送 `top_p: 0`）。
  /// 发送 0 会让服务商只返回概率最高的那一个 token，等于把模型变哑。
  static const double defaultTopP = 0.0;

  static const double minTemperature = 0.0;
  static const double maxTemperature = 2.0;

  static const int minMaxTokens = 1;

  /// 保守上界。真正允许的上限由服务商侧决定，这里只拦明显离谱的输入。
  static const int maxMaxTokens = 200000;

  static const double minTopP = 0.0;
  static const double maxTopP = 1.0;

  /// 种子模型使用的确定性 id 规则。
  ///
  /// 刻意用「服务商 id + 模型名」而不是随机 uuid，好处是：**同一服务商重复导入
  /// 同一个模型永远得到同一个 id**，导入操作天然幂等 —— 用户点两次「导入预置模型」
  /// 不会得到两条一模一样的记录。用户手工新增的模型仍应使用 uuid。
  static String seedId(String providerId, String modelName) =>
      'seed:$providerId:$modelName';

  /// 本地标识，uuid（种子模型为 [seedId] 的确定性结果）。
  final String id;

  /// 所属服务商。
  final String providerId;

  /// 传给 API 的 `model` 字段。
  ///
  /// **必须与服务商文档完全一致，含大小写与斜杠**：
  /// 硅基流动是 `deepseek-ai/DeepSeek-V3`，OpenRouter 是 `openai/gpt-4o`，
  /// 火山方舟可能是 `ep-2024xxxx-xxxxx` 这样的接入点 ID。
  /// 这个字段写错时服务商通常回 404 或 model not found，而不是 400，容易误判成网络问题。
  final String modelName;

  /// 用户起的别名，仅影响 UI 展示。
  final String? displayName;

  final double temperature;

  final int maxTokens;

  /// 0 = 不发送该参数。见 [defaultTopP]。
  final double topP;

  /// 是否支持 Function Calling。
  ///
  /// 本项目**强依赖**它 —— 波形与强度下发全部走工具调用。为 `false` 时
  /// 退化为「JSON 约定」模式（见 `03-大模型接入与工具调用规格.md` §6），
  /// 可靠性下降，但至少不至于完全不可用。
  final bool supportsTools;

  /// 上下文窗口（token）。0 表示未知，此时用 [effectiveContextWindow] 粗估。
  final int contextWindow;

  /// 是否为该服务商下的默认模型。
  final bool isDefault;

  /// UI 展示名，优先用用户起的别名。
  String get label => displayName ?? modelName;

  /// 是否需要在请求体里带上 `top_p`。
  bool get sendsTopP => topP > 0;

  /// 可供上下文裁剪使用的窗口大小。
  ///
  /// 未知时按 `maxTokens × 8` 粗估 —— 这是**故意保守**的：多数模型的输出上限
  /// 远小于输入上限，按输出反推输入必然低估。宁可早点裁剪历史，
  /// 也不要让服务商因为超限直接拒掉整轮请求（那会变成「设备突然停了」）。
  int get effectiveContextWindow =>
      contextWindow > 0 ? contextWindow : maxTokens * 8;

  /// 把数值参数夹到合法区间。
  ///
  /// 两个调用点都不能省：
  /// ① 从服务商 `/models` 拉取模型后填默认值；
  /// ② 从 JSON 反序列化（用户可能手改过配置文件）。
  /// 越界的温度会让服务商直接 400，而在 100ms 级的 BLE 场景里，
  /// 这种失败往往和「模型这次没调用工具」混在一起，排查成本极高。
  LlmModel clamped() => copyWith(
        temperature:
            temperature.clamp(minTemperature, maxTemperature).toDouble(),
        maxTokens: maxTokens.clamp(minMaxTokens, maxMaxTokens).toInt(),
        topP: topP.clamp(minTopP, maxTopP).toDouble(),
        contextWindow: contextWindow < 0 ? 0 : contextWindow,
      );

  /// 复制并修改。可空字段用哨兵，因此 `copyWith(displayName: null)` 能真正清空别名。
  LlmModel copyWith({
    String? id,
    String? providerId,
    String? modelName,
    Object? displayName = _unset,
    double? temperature,
    int? maxTokens,
    double? topP,
    bool? supportsTools,
    int? contextWindow,
    bool? isDefault,
  }) {
    return LlmModel(
      id: id ?? this.id,
      providerId: providerId ?? this.providerId,
      modelName: modelName ?? this.modelName,
      displayName: identical(displayName, _unset)
          ? this.displayName
          : displayName as String?,
      temperature: temperature ?? this.temperature,
      maxTokens: maxTokens ?? this.maxTokens,
      topP: topP ?? this.topP,
      supportsTools: supportsTools ?? this.supportsTools,
      contextWindow: contextWindow ?? this.contextWindow,
      isDefault: isDefault ?? this.isDefault,
    );
  }

  Map<String, dynamic> toJson() => {
        'id': id,
        'providerId': providerId,
        'modelName': modelName,
        if (displayName != null) 'displayName': displayName,
        'temperature': temperature,
        'maxTokens': maxTokens,
        'topP': topP,
        'supportsTools': supportsTools,
        'contextWindow': contextWindow,
        'isDefault': isDefault,
      };

  factory LlmModel.fromJson(Map<String, dynamic> json) {
    return LlmModel(
      id: JsonCoerce.asStringOr(json['id'], ''),
      providerId: JsonCoerce.asStringOr(json['providerId'], ''),
      modelName: JsonCoerce.asStringOr(json['modelName'], ''),
      displayName: JsonCoerce.asString(json['displayName']),
      temperature:
          JsonCoerce.asDoubleOr(json['temperature'], defaultTemperature),
      maxTokens: JsonCoerce.asIntOr(json['maxTokens'], defaultMaxTokens),
      topP: JsonCoerce.asDoubleOr(json['topP'], defaultTopP),
      supportsTools: JsonCoerce.asBoolOr(json['supportsTools'], true),
      contextWindow: JsonCoerce.asIntOr(json['contextWindow'], 0),
      isDefault: JsonCoerce.asBoolOr(json['isDefault'], false),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LlmModel &&
        other.id == id &&
        other.providerId == providerId &&
        other.modelName == modelName &&
        other.displayName == displayName &&
        other.temperature == temperature &&
        other.maxTokens == maxTokens &&
        other.topP == topP &&
        other.supportsTools == supportsTools &&
        other.contextWindow == contextWindow &&
        other.isDefault == isDefault;
  }

  @override
  int get hashCode => Object.hash(
        id,
        providerId,
        modelName,
        displayName,
        temperature,
        maxTokens,
        topP,
        supportsTools,
        contextWindow,
        isDefault,
      );

  @override
  String toString() => 'LlmModel($label @ $providerId, '
      'temp: $temperature, maxTokens: $maxTokens, tools: $supportsTools)';
}
