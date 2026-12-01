import 'dart:convert';

/// JSON 解码的类型兜底。
///
/// 本项目**不用 codegen**（见 `01-架构规划.md` §2），`fromJson` 全部手写。
/// 手写时的值来源有三类都不可信：
///
/// ① 服务商返回的响应体（字段可能缺失、类型漂移）；
/// ② 用户手工编辑或导入的配置文件；
/// ③ 旧版本 App 写下的历史数据（字段语义可能已变）。
///
/// 三者都可能出现「`int` / `double` / `String` 互串」或「`null` 落在必填位」。
/// 这里把所有转换失败统一收敛成 `null` 或调用方给的默认值，
/// 既省掉散落各处的 `as` 强转，也避免**一个坏字段拖垮整份配置的加载** ——
/// 对「用户存了 20 个服务商、其中 1 个的 note 字段类型不对」这种场景，
/// 正确行为是忽略那个字段，而不是整个列表读不出来。
abstract final class JsonCoerce {
  /// 仅接受**有效** `String`；其余一律视为缺失。
  ///
  /// 纯空白（`''` / `'   '`）也判为缺失 —— 「在输入框里敲了几个空格」
  /// 不应等价于「已填写」。但返回值**刻意不 trim**：调用方若需要规范化
  /// （如 URL），应在自己的领域逻辑里做，这样「原样保留」与「规范化」
  /// 的边界始终是清晰的。
  static String? asString(Object? value) {
    if (value is String && value.trim().isNotEmpty) return value;
    return null;
  }

  /// 同 [asString]，但缺失时返回 [fallback]。
  static String asStringOr(Object? value, String fallback) =>
      asString(value) ?? fallback;

  /// 接受 `int`；`double` 仅在**恰好是整数值**时接受。
  ///
  /// `2.5` 返回 `null` 而不是静默截断成 `2` —— 静默丢精度比报错更难查。
  static int? asInt(Object? value) {
    if (value is int) return value;
    if (value is double) {
      if (!value.isFinite) return null;
      if (value != value.truncateToDouble()) return null;
      return value.toInt();
    }
    if (value is String) return int.tryParse(value.trim());
    return null;
  }

  static int asIntOr(Object? value, int fallback) => asInt(value) ?? fallback;

  /// 接受 `double` / `int` / 可解析的 `String`；`NaN` 与 `Infinity` 视为缺失。
  ///
  /// JSON 里 `1` 与 `1.0` 解析出的 Dart 类型不同（`int` / `double`），
  /// 因此两侧都要接 —— 否则「temperature 写成 1 就丢字段」。
  static double? asDouble(Object? value) {
    if (value is double) return value.isFinite ? value : null;
    if (value is int) return value.toDouble();
    if (value is String) {
      final parsed = double.tryParse(value.trim());
      return (parsed != null && parsed.isFinite) ? parsed : null;
    }
    return null;
  }

  static double asDoubleOr(Object? value, double fallback) =>
      asDouble(value) ?? fallback;

  /// 接受 `bool`，并宽容地识别 `num` 与常见字符串写法（供手工编辑的配置使用）。
  static bool asBoolOr(Object? value, bool fallback) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      switch (value.trim().toLowerCase()) {
        case 'true':
        case '1':
        case 'yes':
        case 'on':
          return true;
        case 'false':
        case '0':
        case 'no':
        case 'off':
          return false;
      }
    }
    return fallback;
  }

  /// 接受 ISO-8601 字符串或「毫秒时间戳」整数。
  ///
  /// 两种形态都要接：[asString] 一侧是因为我们自己的 `toJson` 写的就是
  /// `toIso8601String()`，整数一侧是为了兼容将来可能改用的紧凑存储。
  static DateTime? asDateTime(Object? value) {
    if (value is DateTime) return value;
    if (value is int) {
      // 超出 DateTime 可表示范围时 fromMillisecondsSinceEpoch 会抛，不能省 try。
      try {
        return DateTime.fromMillisecondsSinceEpoch(value);
      } catch (_) {
        return null;
      }
    }
    if (value is String) {
      final text = value.trim();
      if (text.isEmpty) return null;
      return DateTime.tryParse(text);
    }
    return null;
  }

  /// 过滤掉列表里所有非字符串元素（而不是整体放弃）。
  static List<String> asStringList(Object? value) {
    if (value is! List) return const <String>[];
    final out = <String>[];
    for (final element in value) {
      final text = asString(element);
      if (text != null) out.add(text);
    }
    return out;
  }

  /// 把任意 `Map` 转成 `Map<String, dynamic>`，丢弃非字符串键。
  static Map<String, dynamic>? asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) {
      final out = <String, dynamic>{};
      for (final entry in value.entries) {
        final key = entry.key;
        if (key is String) out[key] = entry.value;
      }
      return out;
    }
    return null;
  }

  /// 序列化为 JSON 字符串。
  ///
  /// 只包一层 `jsonEncode` 的意义在于**统一出口**：将来若要换成
  /// 「带 schema 版本的包装」或压缩，改动点只有这里。
  static String encode(Object? value) => jsonEncode(value);

  /// 解析 JSON 字符串；失败、为空、类型不符时一律返回 `null`。
  ///
  /// 捕获 `FormatException` 而不是让异常穿透：本类的调用点全是
  /// 「读一份可能被改坏的本地数据」，而这类场景的正确行为是回落默认值
  /// 继续运行，不是崩在启动路径上。
  static Object? decode(Object? source) {
    if (source is! String || source.trim().isEmpty) return null;
    try {
      return jsonDecode(source);
    } on FormatException {
      return null;
    }
  }
}
