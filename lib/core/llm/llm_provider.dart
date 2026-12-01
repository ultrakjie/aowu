import 'package:meta/meta.dart';

import '../utils/json_coerce.dart';
import 'llm_endpoints.dart';

/// 服务商连通性测试的结果。
enum TestStatus {
  ok('连通正常'),
  unauthorized('密钥无效或权限不足'),
  unreachable('无法连接'),
  modelNotFound('模型不存在');

  const TestStatus(this.label);

  /// 面向用户的中文说明。
  final String label;

  bool get isFailure => this != TestStatus.ok;

  /// 从持久化字符串还原。
  ///
  /// 未知值返回 `null` 而**不是**抛错：旧版本写入的枚举名在升级后可能已不存在，
  /// 那种情况正确的语义是「这个服务商还没测过」，而不是让整份配置加载失败。
  static TestStatus? fromName(String? name) {
    if (name == null) return null;
    for (final status in values) {
      if (status.name == name) return status;
    }
    return null;
  }
}

/// `copyWith` 的哨兵：区分「调用方没传这个参数」与「调用方要显式置为 null」。
///
/// 没有它，`copyWith(note: null)` 无法把 `note` 清空 —— 这是 Dart 手写
/// `copyWith` 最常见的隐性缺陷。
const Object _unset = Object();

/// 一个 LLM 服务商配置。
///
/// **设计要点：本对象不含密钥明文。**
/// [apiKeyRef] 只是 `flutter_secure_storage` 里的**键名**，密钥本体从不出现在
/// 这里，因此本对象可以安全地落 `shared_preferences`、可以被导出成 JSON 贴给别人，
/// 也可以直接出现在日志与调试面板里。
@immutable
class LlmProvider {
  const LlmProvider({
    required this.id,
    required this.name,
    required this.baseUrl,
    this.apiKeyRef = '',
    this.enabled = true,
    this.openAiCompatible = true,
    this.requiresApiKey = true,
    this.presetId,
    this.note,
    this.lastTestedAt,
    this.lastTestStatus,
  });

  /// 本地标识，uuid。
  final String id;

  /// 展示名，例如「小米 MiMo」。
  final String name;

  /// 接口根地址，**已规范化**（见 [LlmEndpoints.normalizeBaseUrl]）。
  ///
  /// 语义是「不含 `/chat/completions` 的前缀」，不是所有服务商都以 `/v1` 结尾。
  ///
  /// ⚠️ 构造函数是 `const`，**里面调不了 `normalizeBaseUrl`**，所以「已规范化」
  /// 这条由创建路径负责：[LlmProvider.fromJson] 与 [copyWith] 已各自处理，
  /// 任何直接 `new` 它的路径（例如从预置条目生成）都必须自己过一遍规范化 ——
  /// 漏掉的症状是拼出 `https://x/v1//chat/completions` 这种双斜杠地址。
  final String baseUrl;

  /// SecureStore 中的键名，例如 `llm_key_<id>`。**不是密钥本身。**
  final String apiKeyRef;

  /// 是否在模型选择列表中参与可选。关闭不等于删除配置。
  final bool enabled;

  /// 是否走 OpenAI 兼容协议。
  ///
  /// 目前应用只实现了这一种协议，故恒为 `true`；保留该字段是为了让
  /// 「不兼容的服务商」在 UI 上能被明确标记出来，而不是让用户配完才发现调不通。
  final bool openAiCompatible;

  /// 是否需要密钥。本地推理服务（Ollama / LM Studio / vLLM）为 `false`，
  /// 让设置页跳过密钥输入步骤。
  final bool requiresApiKey;

  /// 来自哪个预置条目（见 `provider_presets.dart`）。
  ///
  /// 仅用于设置页显示官方图标 / 分组 / 「去申请 Key」入口，
  /// 用户改过 `baseUrl` 后不影响本对象，因为这里存的是**来源**而非绑定关系。
  final String? presetId;

  /// 用户备注。
  final String? note;

  final DateTime? lastTestedAt;

  final TestStatus? lastTestStatus;

  /// 对话补全端点。
  String get chatCompletionsUrl => LlmEndpoints.chatCompletions(baseUrl);

  /// 模型列表端点，用于「拉取模型」。
  String get modelsUrl => LlmEndpoints.models(baseUrl);

  /// 主机名，供设置页副标题与日志使用（不含路径，避免日志里出现完整地址）。
  String? get host => LlmEndpoints.hostOf(baseUrl);

  /// 是否已配置过密钥。注意：这**不代表密钥有效** —— 只有真实调用才能确认。
  bool get hasApiKey => apiKeyRef.isNotEmpty;

  /// 是否已满足「能发起请求」的前置条件。
  bool get isConfigured => !requiresApiKey || hasApiKey;

  /// 是否可以直接用于对话。三个条件缺一不可。
  bool get isUsable => enabled && isConfigured && openAiCompatible;

  /// 是否需要用户去填密钥。
  bool get needsApiKeyInput => requiresApiKey && !hasApiKey;

  /// 是否为「明文 HTTP 发往远程」的危险配置，设置页据此显示告警。
  bool get usesInsecureTransport => LlmEndpoints.isInsecureRemote(baseUrl);

  /// baseline 校验：`baseUrl` 是否至少长得像可用地址。
  bool get hasValidBaseUrl => LlmEndpoints.isPlausibleBaseUrl(baseUrl);

  LlmProvider copyWith({
    String? id,
    String? name,
    String? baseUrl,
    Object? apiKeyRef = _unset,
    bool? enabled,
    bool? openAiCompatible,
    bool? requiresApiKey,
    Object? presetId = _unset,
    Object? note = _unset,
    Object? lastTestedAt = _unset,
    Object? lastTestStatus = _unset,
  }) {
    return LlmProvider(
      id: id ?? this.id,
      name: name ?? this.name,
      // 入口规范化，保证「任何来源的 baseUrl 进来都是规范形态」。
      baseUrl: baseUrl == null
          ? this.baseUrl
          : LlmEndpoints.normalizeBaseUrl(baseUrl),
      apiKeyRef: identical(apiKeyRef, _unset) ? this.apiKeyRef : apiKeyRef as String,
      enabled: enabled ?? this.enabled,
      openAiCompatible: openAiCompatible ?? this.openAiCompatible,
      requiresApiKey: requiresApiKey ?? this.requiresApiKey,
      presetId: identical(presetId, _unset) ? this.presetId : presetId as String?,
      note: identical(note, _unset) ? this.note : note as String?,
      lastTestedAt: identical(lastTestedAt, _unset)
          ? this.lastTestedAt
          : lastTestedAt as DateTime?,
      lastTestStatus: identical(lastTestStatus, _unset)
          ? this.lastTestStatus
          : lastTestStatus as TestStatus?,
    );
  }

  /// 记录一次测试结果。时间与状态必须成对更新，所以不给分开设的机会。
  LlmProvider withTestResult(TestStatus status, {required DateTime at}) =>
      copyWith(lastTestStatus: status, lastTestedAt: at);

  /// 清空测试结果（例如用户改了 `baseUrl` 或换了密钥后，旧结果已失效）。
  LlmProvider clearedTestResult() =>
      copyWith(lastTestStatus: null, lastTestedAt: null);

  /// 修改密钥引用时**必须**同时作废旧测试结果，否则 UI 会显示一个
  /// 属于上一把密钥的「连通正常」。
  LlmProvider withApiKeyRef(String apiKeyRef) =>
      copyWith(apiKeyRef: apiKeyRef).clearedTestResult();

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'baseUrl': baseUrl,
        'apiKeyRef': apiKeyRef,
        'enabled': enabled,
        'openAiCompatible': openAiCompatible,
        'requiresApiKey': requiresApiKey,
        if (presetId != null) 'presetId': presetId,
        if (note != null) 'note': note,
        if (lastTestedAt != null) 'lastTestedAt': lastTestedAt!.toIso8601String(),
        if (lastTestStatus != null) 'lastTestStatus': lastTestStatus!.name,
      };

  factory LlmProvider.fromJson(Map<String, dynamic> json) {
    return LlmProvider(
      id: JsonCoerce.asStringOr(json['id'], ''),
      name: JsonCoerce.asStringOr(json['name'], ''),
      baseUrl: LlmEndpoints.normalizeBaseUrl(
        JsonCoerce.asStringOr(json['baseUrl'], ''),
      ),
      apiKeyRef: JsonCoerce.asStringOr(json['apiKeyRef'], ''),
      enabled: JsonCoerce.asBoolOr(json['enabled'], true),
      openAiCompatible: JsonCoerce.asBoolOr(json['openAiCompatible'], true),
      requiresApiKey: JsonCoerce.asBoolOr(json['requiresApiKey'], true),
      presetId: JsonCoerce.asString(json['presetId']),
      note: JsonCoerce.asString(json['note']),
      lastTestedAt: JsonCoerce.asDateTime(json['lastTestedAt']),
      lastTestStatus: TestStatus.fromName(
        JsonCoerce.asString(json['lastTestStatus']),
      ),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is LlmProvider &&
        other.id == id &&
        other.name == name &&
        other.baseUrl == baseUrl &&
        other.apiKeyRef == apiKeyRef &&
        other.enabled == enabled &&
        other.openAiCompatible == openAiCompatible &&
        other.requiresApiKey == requiresApiKey &&
        other.presetId == presetId &&
        other.note == note &&
        other.lastTestedAt == lastTestedAt &&
        other.lastTestStatus == lastTestStatus;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        baseUrl,
        apiKeyRef,
        enabled,
        openAiCompatible,
        requiresApiKey,
        presetId,
        note,
        lastTestedAt,
        lastTestStatus,
      );

  /// 刻意不打印 `apiKeyRef` 的具体内容，只报告「有没有」——
  /// 键名本身不敏感，但日志里少一个可被关联的标识总归更好。
  @override
  String toString() => 'LlmProvider($name, baseUrl: $baseUrl, '
      'configured: $isConfigured, useable: $isUsable, '
      'test: ${lastTestStatus?.name ?? 'untested'})';
}
