/// LLM 接口地址的规范化与拼接。
///
/// 各家「OpenAI 兼容」服务商的 `baseUrl` 形态**并不统一**，因此不能用
/// 「一律补 `/v1`」这种办法处理：
///
/// | 服务商 | baseUrl | 说明 |
/// | --- | --- | --- |
/// | OpenAI / DeepSeek / Kimi / 阶跃 / 小米 MiMo | `https://host/v1` | 标准形态 |
/// | 智谱 GLM | `https://open.bigmodel.cn/api/paas/v4` | 版本号是 **v4**，且带两段路径 |
/// | Google Gemini | `https://generativelanguage.googleapis.com/v1beta/openai/` | **带尾斜杠** |
/// | 火山方舟 | `https://ark.cn-beijing.volces.com/api/v3` | 版本号是 **v3** |
/// | 本地 Ollama / LM Studio / vLLM | `http://localhost:11434/v1` | **明文 HTTP** |
///
/// 所以这里只做两件事，不做「猜」：
/// 1. 去掉尾部斜杠；
/// 2. 如果用户把**完整 endpoint** 粘了进来（很常见），剥掉多出来的那段路径。
///
/// 第 2 点不是洁癖：`baseUrl` 写成 `https://api.openai.com/v1/chat/completions`
/// 会拼出 `.../chat/completions/chat/completions`，而报错信息是 404，
/// 排查成本远高于在这里花两行代码。
abstract final class LlmEndpoints {
  static const String chatCompletionsPath = '/chat/completions';
  static const String modelsPath = '/models';
  static const String messagesPath = '/messages';

  /// 本地推理服务常用的回环 / 模拟器别名主机名。
  ///
  /// `10.0.2.2` 是 Android 模拟器访问**宿主机** 的固定别名，
  /// 与 `127.0.0.1` 等价（在模拟器内部它就是宿主机的回环）。
  static const Set<String> loopbackHosts = {
    'localhost',
    '127.0.0.1',
    '::1',
    '0.0.0.0',
    '10.0.2.2',
  };

  /// 规范化 `baseUrl`：去首尾空白、去尾部斜杠、剥离多余的 endpoint 路径。
  ///
  /// 幂等：`normalize(normalize(x)) == normalize(x)`。
  static String normalizeBaseUrl(String raw) {
    var value = raw.trim();

    // 尾部斜杠可能不止一个（用户手敲），循环剥净。
    value = _stripTrailingSlashes(value);

    // 只剥一次：正常 baseUrl 里不该出现两段 endpoint 路径。
    for (final suffix in const [
      chatCompletionsPath,
      messagesPath,
      modelsPath,
    ]) {
      if (value.toLowerCase().endsWith(suffix)) {
        value = _stripTrailingSlashes(
          value.substring(0, value.length - suffix.length),
        );
        break;
      }
    }

    return value;
  }

  /// 拼接对话补全端点。`baseUrl` 为空时返回空串，由调用方校验。
  static String chatCompletions(String baseUrl) =>
      _join(baseUrl, chatCompletionsPath);

  /// 拼接模型列表端点。
  ///
  /// 绝大多数 OpenAI 兼容服务商都实现了它 —— 这是「不被写死的模型名困住」的关键。
  static String models(String baseUrl) => _join(baseUrl, modelsPath);

  /// 拼接 Anthropic Messages 端点（小米 MiMo / MiniMax / DeepSeek 等同时提供）。
  ///
  /// ⚠️ 本应用当前只实现 OpenAI 协议，此方法仅为将来扩展预留，
  /// 调用前必须先确认该服务商确实提供 `/anthropic` 前缀的兼容层。
  static String anthropicMessages(String baseUrl) =>
      _join(baseUrl, messagesPath);

  static String _join(String baseUrl, String path) {
    final base = normalizeBaseUrl(baseUrl);
    if (base.isEmpty) return '';
    return '$base$path';
  }

  static String _stripTrailingSlashes(String value) {
    var result = value;
    while (result.endsWith('/')) {
      result = result.substring(0, result.length - 1);
    }
    return result;
  }

  /// 取出主机名，用于设置页展示与日志脱敏（不暴露完整路径与查询串）。
  static String? hostOf(String baseUrl) {
    final uri = Uri.tryParse(normalizeBaseUrl(baseUrl));
    if (uri == null || uri.host.isEmpty) return null;
    return uri.host;
  }

  /// 是否是一个**看起来可用**的 baseUrl。
  ///
  /// 这是「保存前」的宽松校验，不追求严格：只要求有 `http` / `https`
  /// scheme 与主机名。真正的可用性只能靠一次真实的连通性测试来确认。
  static bool isPlausibleBaseUrl(String raw) {
    final uri = Uri.tryParse(normalizeBaseUrl(raw));
    if (uri == null) return false;
    if (uri.scheme != 'http' && uri.scheme != 'https') return false;
    return uri.host.isNotEmpty;
  }

  /// 是否为「明文 HTTP 且指向远程主机」—— 这会让 API Key 以可被旁路嗅探的
  /// 方式出网，是需要向用户明确告警的配置。
  ///
  /// 回环地址与 Android 模拟器别名不算：那进的是本机 / 宿主机的推理服务，
  /// 报文不出网卡。
  static bool isInsecureRemote(String raw) {
    final normalized = normalizeBaseUrl(raw);
    final uri = Uri.tryParse(normalized);
    if (uri == null) return false;
    if (uri.scheme != 'http') return false;
    return !loopbackHosts.contains(uri.host.toLowerCase());
  }

  /// 规范化用户输入的 API Key（去首尾空白）。
  ///
  /// 粘贴时带上的换行与空格是最常见的「密钥无效」假象来源 ——
  /// 服务商只会回 401，不会告诉你多了一个 `\n`。
  static String normalizeApiKey(String raw) => raw.trim();

  /// 判断 Key 是否明显不符合该服务商的格式前缀。
  ///
  /// 只用于**提示**，不作为阻断条件：服务商随时可能改前缀，
  /// 且自定义中转服务商的 Key 通常无前缀。
  static bool looksLikeWrongKeyFormat(String raw, String? expectedPrefix) {
    if (expectedPrefix == null) return false;
    final key = normalizeApiKey(raw);
    if (key.isEmpty) return false;
    return !key.startsWith(expectedPrefix);
  }
}
