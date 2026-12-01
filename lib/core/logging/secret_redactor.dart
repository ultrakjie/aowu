/// 日志脱敏：把**可能已经写进日志字符串**的密钥抹掉。
///
/// ## 为什么不能只靠「调用方自觉」
///
/// 更根本的做法是「永不把密钥传给日志」（本项目的拦截器就是这么写的），
/// 但那只覆盖我们**自己**拼的字符串。真实的泄漏来源是那些「顺手把整个
/// 响应体 / 请求头 / 异常对象丢进日志」的地方 —— 包括第三方库、未来的
/// 新代码、以及调试时临时加的 `logger.debug(..., detail: e)`。
/// 一旦落进环形缓冲，用户随手截图或导出日志就会带出去，且**不可撤回**。
/// 所以这里做一道兜底：所有进 [AppLogger] 的文本都过一遍替换。
///
/// ## 为什么不用「长字符串即密钥」这种通用规则
///
/// 本项目日志里数量最多的恰恰是**长字符串**：BLE 帧的十六进制串
/// （20 字节 = 40 个 hex 字符）、波形数据串。一条「长度 ≥ 32 就抹掉」的
/// 规则会把整个蓝牙调试能力废掉，而收益几乎为零。因此只匹配两类：
/// 1. **已知密钥前缀**（`sk-`、`bce-v3/`）；
/// 2. **带标签的值**（`api_key=`、`Authorization: Bearer ...`），
///    标签本身保留，只抹值 —— 这样日志仍然能看出「这里有把密钥」。
abstract final class SecretRedactor {
  /// 掩码字面量。刻意不用 `****`：星号数量会暗示原长度。
  static const String mask = '<redacted>';

  /// 太短的文本不可能含密钥，先挡掉，省下正则开销。
  ///
  /// 帧日志是 10Hz 级别的高频路径，哪怕每次省几微秒也值得 ——
  /// 而且 `sk-` + 6 字符已经是最短的已知形态。
  static const int _minLength = 6;

  /// 已知供应商密钥前缀。**只列真正带固定前缀的**，
  /// 不带前缀的自定义中转 Key 靠 [_labelled] 那条规则兜。
  static final List<RegExp> _prefixed = <RegExp>[
    // OpenAI / DeepSeek / Moonshot / 智谱 / 硅基流动 / 阶跃 … 全是 sk- 家族
    RegExp(r'sk-[A-Za-z0-9_\-]{6,}'),
    // 百度千帆：bce-v3/ALTAK-xxxxxxxxxxxx/xxxxxxxxxxxxxxxx
    RegExp(r'bce-v3/[A-Za-z0-9_\-]{6,}(?:/[A-Za-z0-9_\-]{6,})?'),
  ];

  /// 「标签 + 值」形态：保留标签与其后的分隔符，只替换值。
  ///
  /// 两组**必须**都是捕获组且顺序一致（group1 = 前缀，group2 = 值）：
  /// [redact] 里只有一个替换回调，组号错位会直接抛
  /// `RangeError: Value not in range`（真实踩过）。所以这里把「标签 + 分隔符」
  /// 整体包成一个组，而不是拆成两个。
  static final List<RegExp> _labelled = <RegExp>[
    // Authorization: Bearer <token>
    RegExp(r'(bearer\s+)([A-Za-z0-9\-._~+/]{8,}=*)', caseSensitive: false),
    // api_key=xxx / "apiKey": "xxx" / token: xxx / password: xxx …
    // 值用 `[A-Za-z0-9\-._~+/]{8,}` 限定，是为了在 JSON / query string /
    // 日志行里都能自然停下，同时**不会**吃掉中文（中文日志不带标签冒号）。
    RegExp(
      r"""((?:api[_-]?key|apikey|access[_-]?token|auth[_-]?token|refresh[_-]?token|token"""
      r"""|secret|password|passwd|authorization)["']?\s*[:=]\s*["']?)"""
      r'([A-Za-z0-9\-._~+/]{8,})',
      caseSensitive: false,
    ),
  ];

  /// 脱敏。幂等：`redact(redact(x)) == redact(x)`（掩码本身不匹配任何规则）。
  static String redact(String? text) {
    if (text == null || text.length < _minLength) return text ?? '';

    var out = text;
    for (final pattern in _prefixed) {
      if (!pattern.hasMatch(out)) continue;
      out = out.replaceAll(pattern, mask);
    }
    for (final pattern in _labelled) {
      if (!pattern.hasMatch(out)) continue;
      out = out.replaceAllMapped(
        pattern,
        (match) => match.groupCount >= 2 ? '${match.group(1)}$mask' : mask,
      );
    }
    return out;
  }

  /// 对日志 `detail` 里的字符串值做同样处理；其它类型原样返回。
  ///
  /// 只处理 `String`：`detail` 常见的是数字、Map、帧对象，
  /// 深度遍历它们既不可控（循环引用）又不是热点来源。
  static Object? redactDetail(Object? detail) =>
      detail is String ? redact(detail) : detail;

  /// 文本是否含有**疑似密钥**（用于测试与自检，不参与日志路径）。
  static bool containsSecret(String? text) {
    if (text == null || text.length < _minLength) return false;
    for (final pattern in _prefixed) {
      if (pattern.hasMatch(text)) return true;
    }
    for (final pattern in _labelled) {
      if (pattern.hasMatch(text)) return true;
    }
    return false;
  }
}
