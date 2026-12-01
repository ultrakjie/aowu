import 'dart:async';

import 'package:dio/dio.dart';
import 'package:meta/meta.dart';

import '../error/app_failure.dart';
import '../logging/app_logger.dart';
import '../storage/secure_store.dart';
import '../utils/json_coerce.dart';
import 'chat_completion.dart';

/// 请求级 `extra` 键名。
///
/// 用 `extra` 而不是自定义 Header 传这些元信息：Header 会**真的发到服务商**，
/// 多数服务商对未知头直接 400；而 `extra` 只在客户端拦截器之间流转。
///
/// `AuthInterceptor` 只认 providerId —— 密钥本身、密钥键名都不进 `extra`，
/// 这样即使有人把 `RequestOptions` 整个打进日志也不会泄漏。
const String kLlmProviderIdKey = 'llm_provider_id';

/// 该服务商是否需要密钥。本地推理（Ollama / LM Studio）为 `false`。
const String kLlmRequiresApiKeyKey = 'llm_requires_api_key';

/// 请求使用的模型名，仅供日志展示。
const String kLlmModelKey = 'llm_model';

/// 本次请求是否为 SSE 流式。日志据此标注。
const String kLlmStreamKey = 'llm_stream';

/// Dio 异常 → [LlmFailure] 的**唯一**映射点。
///
/// 之所以强调「唯一」：映射规则一旦出现第二份实现，两边迟早会分叉，
/// 而症状是「同样是 401，有的地方提示密钥无效、有的地方提示未知错误」。
///
/// [bodyText] 用于流式请求：此时 `response.data` 是尚未消费的
/// `ResponseBody`，同步拿不到文本，必须由调用方先读出来再传进来。
abstract final class LlmFailures {
  static LlmFailure fromDio(DioException error, {String? bodyText}) {
    final status = error.response?.statusCode;
    final message = _messageFromData(error.response?.data, bodyText: bodyText);

    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
        return LlmFailure(
          message ?? '请求超时，请检查网络或服务商状态',
          cause: error,
          kind: LlmFailureKind.timeout,
          statusCode: status,
        );
      case DioExceptionType.cancel:
        return LlmFailure('请求已取消', cause: error, kind: LlmFailureKind.cancelled);
      case DioExceptionType.badCertificate:
        return LlmFailure(
          message ?? '服务端证书校验失败',
          cause: error,
          kind: LlmFailureKind.unknown,
          statusCode: status,
        );
      case DioExceptionType.badResponse:
        return _fromStatus(status, message, error);
      case DioExceptionType.connectionError:
        return LlmFailure(
          message ?? '无法连接到服务商，请检查网络与接口地址',
          cause: error,
          kind: LlmFailureKind.unknown,
          statusCode: status,
        );
      case DioExceptionType.unknown:
        return LlmFailure(
          message ?? '请求失败：${error.message ?? error.error ?? '未知错误'}',
          cause: error,
          kind: LlmFailureKind.unknown,
          statusCode: status,
        );
    }
  }

  static LlmFailure _fromStatus(int? status, String? message, DioException error) {
    final LlmFailureKind kind;
    final String fallback;
    switch (status) {
      case 401 || 403:
        kind = LlmFailureKind.unauthorized;
        fallback = '密钥无效或权限不足（HTTP $status）';
      case 404:
        kind = LlmFailureKind.badRequest;
        fallback = '接口地址不存在（HTTP 404），请检查服务商地址是否少了 /v1 之类的前缀';
      case 408:
        kind = LlmFailureKind.timeout;
        fallback = '服务商响应超时（HTTP 408）';
      case 429:
        kind = LlmFailureKind.rateLimited;
        fallback = '触发服务商限流（HTTP 429），请稍后再试';
      case 400 || 422:
        kind = LlmFailureKind.badRequest;
        fallback = '请求被服务商拒绝（HTTP $status）';
      default:
        if (status != null && status >= 500) {
          kind = LlmFailureKind.serverError;
          fallback = '服务商内部错误（HTTP $status）';
        } else {
          kind = LlmFailureKind.unknown;
          fallback = '请求失败（HTTP ${status ?? '?'}）';
        }
    }
    final text = message ?? fallback;
    return LlmFailure(
      text,
      cause: error,
      kind: _refineToolsUnsupported(kind, text),
      statusCode: status,
    );
  }

  /// 「模型不支持工具调用」是个**高频且只能靠猜**的失败：各家都回 400、
  /// 报错文案各不相同，而用户看到「请求被拒绝（HTTP 400）」完全无从下手。
  /// 这里做一次保守的文案识别，把它翻译成可执行的提示。
  /// 猜错也无害：只是提示更具体，`kind` 仍在 badRequest 家族内。
  static LlmFailureKind _refineToolsUnsupported(LlmFailureKind kind, String text) {
    if (kind != LlmFailureKind.badRequest) return kind;
    final lower = text.toLowerCase();
    final mentionsTool = lower.contains('tool') || lower.contains('function');
    if (!mentionsTool) return kind;
    for (final marker in const ['not support', 'unsupport', 'does not support', '不支持']) {
      if (lower.contains(marker)) return LlmFailureKind.toolsUnsupported;
    }
    return kind;
  }

  /// 从错误响应里提取一句**能给人看**的说明。
  ///
  /// 服务商的错误体至少见过这几种形态：`{"error":{"message":"..."}}`、
  /// `{"error":"..."}`、`{"message":"..."}`、裸字符串字符串、以及 HTML 错误页
  /// （nginx 502）。最后一种**必须**丢弃 —— 把一段 HTML 塞进对话框，
  /// 会让用户以为应用坏了。
  static String? _messageFromData(Object? data, {String? bodyText}) {
    if (bodyText != null) {
      final fromBody = serverMessage(bodyText);
      if (fromBody != null) return fromBody;
    }
    final map = JsonCoerce.asMap(data);
    if (map != null) return _messageFromMap(map);
    if (data is String) return serverMessage(data);
    return null;
  }

  static String? _messageFromMap(Map<String, dynamic> map) {
    final error = map['error'];
    if (error is String && error.trim().isNotEmpty) return error.trim();
    final errorMap = JsonCoerce.asMap(error);
    if (errorMap != null) {
      final nested = _firstNonEmpty(errorMap, const ['message', 'msg', 'detail']);
      if (nested != null) return nested;
    }
    return _firstNonEmpty(
      map,
      const ['message', 'msg', 'detail', 'error_msg', 'error_description'],
    );
  }

  static String? _firstNonEmpty(Map<String, dynamic> map, List<String> keys) {
    for (final key in keys) {
      final value = map[key];
      if (value is String && value.trim().isNotEmpty) return value.trim();
    }
    return null;
  }

  /// 从一段原始文本里提取错误说明（服务商可能把它再套一层 JSON 字符串）。
  static String? serverMessage(String? body) {
    if (body == null) return null;
    final text = body.trim();
    if (text.isEmpty) return null;

    final decoded = JsonCoerce.decode(text);
    if (decoded is Map) {
      final map = JsonCoerce.asMap(decoded);
      final message = map == null ? null : _messageFromMap(map);
      if (message != null) return message;
    } else if (decoded is String) {
      final inner = decoded.trim();
      if (inner.isNotEmpty && inner.length <= 300) return inner;
    }

    // 非 JSON：允许短纯文本，**绝不放行 HTML**。
    if (text.startsWith('<')) return null;
    return text.length <= 300 ? text : null;
  }
}

/// 重试策略。抽成值对象，测试才能构造「0 重试 / 不等待」的版本。
@immutable
class LlmRetryPolicy {
  const LlmRetryPolicy({
    this.maxRetries = 3,
    this.baseDelay = const Duration(seconds: 1),
    this.maxDelay = const Duration(seconds: 30),
  });

  /// 首次失败之后**最多再试几次**。总请求次数 = [maxRetries] + 1。
  final int maxRetries;

  /// 第一次重试前的等待时长，之后按 2 倍递增（1s → 2s → 4s）。
  final Duration baseDelay;

  final Duration maxDelay;

  /// 第 [retryNumber] 次重试（从 1 开始）前应等待的时长。
  Duration delayFor(int retryNumber) {
    if (retryNumber <= 0) return Duration.zero;
    var delay = baseDelay * (1 << (retryNumber - 1));
    if (delay > maxDelay) delay = maxDelay;
    return delay;
  }

  /// 只重试**大概率是瞬时**的失败。
  ///
  /// - 超时 / 连接错误 → 重试（网络抖动）
  /// - 429 / 5xx → 重试（限流、服务商重启）
  /// - 其余 4xx → **绝不重试**：请求本身有问题，重试 3 次只是把同一份错误
  ///   多打 3 遍日志、白等 7 秒，还可能把限流升级成封禁。
  /// - 取消 / 证书错误 → 绝不重试。
  bool shouldRetry(DioException error) {
    if (maxRetries <= 0) return false;
    switch (error.type) {
      case DioExceptionType.connectionTimeout:
      case DioExceptionType.sendTimeout:
      case DioExceptionType.receiveTimeout:
      case DioExceptionType.transformTimeout:
      case DioExceptionType.connectionError:
        return true;
      case DioExceptionType.badResponse:
        final status = error.response?.statusCode;
        if (status == null) return false;
        return status == 429 || status >= 500;
      case DioExceptionType.cancel:
      case DioExceptionType.badCertificate:
      case DioExceptionType.unknown:
        return false;
    }
  }
}

/// 链上第 1 环：注入 `Authorization: Bearer <key>`。
///
/// 这是全应用**唯一**把密钥拼进请求的地方，也是唯一读取 [SecureStore] 的地方。
class LlmAuthInterceptor extends Interceptor {
  LlmAuthInterceptor({required this._store, required this._logger});

  final SecureStore _store;
  final AppLogger _logger;

  @override
  Future<void> onRequest(RequestOptions options, RequestInterceptorHandler handler) async {
    final providerId = options.extra[kLlmProviderIdKey];
    // 未标记服务商的请求（探活、测试用裸请求）不注入、也不报错 ——
    // 在这里抛错会让「只想 ping 一下地址」这种操作变成必须先配齐密钥。
    if (providerId is! String || providerId.isEmpty) {
      handler.next(options);
      return;
    }

    if (options.extra[kLlmRequiresApiKeyKey] == false) {
      handler.next(options);
      return;
    }

    final result = await _store.getApiKey(providerId);

    // 「读取失败」与「没配」必须分开：前者要用户重新保存一次密钥，
    // 后者才是去申请。合成一句话会让用户白填一遍密钥之后仍然失败。
    final failure = result.failureOrNull;
    if (failure != null) {
      _logger.warn('LlmAuth', '读取密钥失败，已中止请求', detail: 'provider=$providerId');
      _reject(options, handler, LlmFailure(failure.message, cause: failure));
      return;
    }

    final key = result.valueOrNull;
    if (key == null || key.isEmpty) {
      _reject(
        options,
        handler,
        const LlmFailure('该服务商尚未配置 API Key', kind: LlmFailureKind.missingApiKey),
      );
      return;
    }

    options.headers['Authorization'] = 'Bearer $key';
    // ⚠️ 只记「已注入」，**不记密钥任何片段**。脱敏是兜底，不是许可。
    _logger.debug('LlmAuth', '已注入 Authorization 头', detail: 'provider=$providerId');
    handler.next(options);
  }

  /// `callFollowingErrorInterceptor = false`：重试与错误映射对
  /// 「本机读不到密钥」毫无意义，没必要让它们过一遍。
  void _reject(RequestOptions options, RequestInterceptorHandler handler, LlmFailure failure) {
    handler.reject(
      DioException(requestOptions: options, type: DioExceptionType.unknown, error: failure),
      false,
    );
  }
}

/// 链上第 2 环：请求/响应摘要进 [AppLogger]，供「LLM 日志」面板消费。
///
/// ## 三条不记录原则（比「记得脱敏」更可靠）
///
/// 1. **不记请求体**：里面是完整对话历史，既含用户隐私又非常长。
/// 2. **不记请求头**：唯一含密钥的地方。
/// 3. **不记 query string**：少数服务商把密钥放在 `?key=` 里
///    （Google Gemini 就是），只记 host + path 才能一刀切掉这条路。
class LlmLogInterceptor extends Interceptor {
  LlmLogInterceptor({required this._logger});

  static const String tag = 'LLM';

  final AppLogger _logger;

  @override
  void onRequest(RequestOptions options, RequestInterceptorHandler handler) {
    final model = options.extra[kLlmModelKey];
    final suffix = <String>[
      if (model is String && model.isNotEmpty) model,
      if (options.extra[kLlmStreamKey] == true) '流式',
    ];
    _logger.debug(
      tag,
      '→ ${options.method} ${_endpoint(options)}${suffix.isEmpty ? '' : ' · ${suffix.join(' · ')}'}',
    );
    handler.next(options);
  }

  @override
  void onResponse(Response<dynamic> response, ResponseInterceptorHandler handler) {
    final data = response.data;
    if (data is ResponseBody) {
      _logger.info(tag, '← ${response.statusCode} ${_endpoint(response.requestOptions)} 流式已建立');
      handler.next(response);
      return;
    }
    final usage = data is Map ? TokenUsage.fromJson(data['usage']) : null;
    final usageText = usage == null || usage.totalTokens == 0 ? '' : ' · $usage';
    _logger.info(
      tag,
      '← ${response.statusCode} ${_endpoint(response.requestOptions)}$usageText',
    );
    handler.next(response);
  }

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    final mapped = err.error is AppFailure ? err.error as AppFailure : LlmFailures.fromDio(err);
    _logger.warn(
      tag,
      '✗ ${err.response?.statusCode ?? '-'} ${_endpoint(err.requestOptions)} · ${mapped.message}',
    );
    handler.next(err);
  }

  /// 只到 host + path 为止。见类文档第 3 条。
  static String _endpoint(RequestOptions options) {
    final uri = options.uri;
    if (uri.host.isEmpty) return uri.path;
    return '${uri.host}${uri.path}';
  }
}

/// 链上第 3 环：对 429 / 5xx / 超时做指数退避重试。
///
/// ## 为什么内部另起一个 `Dio`
///
/// 最直觉的写法是在 `onError` 里 `dio.fetch(requestOptions)` 重放请求 ——
/// 但那会**再次穿过整条拦截器链**，包括本拦截器自己，于是重试次数被
/// 「外层一次 + 内层递归一次」双重计数，退避时长也跟着翻倍，
/// 最终表现为「说好最多 3 次，实际等了半分钟」。
///
/// 所以这里持有一个**不带任何拦截器**的内部 Dio（只共享底层
/// `HttpClientAdapter`，即连接池），显式地用一个 `for` 循环重试。
/// 请求头、超时、`extra` 都已在 `RequestOptions` 里定稿，重放时不会再变。
///
/// ⚠️ **不要 `close()` 这个内部 Dio**：适配器是共享的，关掉它会把
/// 业务 Dio 的连接池一起废掉。
class LlmRetryInterceptor extends Interceptor {
  LlmRetryInterceptor({
    required Dio dio,
    required this._logger,
    this.policy = const LlmRetryPolicy(),
    Future<void> Function(Duration)? sleeper,
  })  : _bare = Dio()..httpClientAdapter = dio.httpClientAdapter,
        _sleeper = sleeper ?? _defaultSleep;

  static Future<void> _defaultSleep(Duration duration) => Future<void>.delayed(duration);

  final Dio _bare;
  final AppLogger _logger;
  final LlmRetryPolicy policy;
  final Future<void> Function(Duration) _sleeper;

  @override
  Future<void> onError(DioException err, ErrorInterceptorHandler handler) async {
    if (!policy.shouldRetry(err)) {
      handler.next(err);
      return;
    }

    var last = err;
    for (var attempt = 1; attempt <= policy.maxRetries; attempt++) {
      if (last.requestOptions.cancelToken?.isCancelled ?? false) {
        // 用户已经点了「停止」，再重试就是把时间一起烧掉。
        handler.next(last);
        return;
      }

      final delay = policy.delayFor(attempt);
      _logger.warn(
        'LlmRetry',
        '第 $attempt/${policy.maxRetries} 次重试（等待 ${delay.inMilliseconds}ms）',
        detail: simpleFailure(last),
      );
      await _sleeper(delay);

      if (last.requestOptions.cancelToken?.isCancelled ?? false) {
        handler.next(last);
        return;
      }

      // 重试前先排空上一次的响应体：错误体通常只有几十字节，
      // 不读走就会一直占着连接，连续重试几次可能耗尽连接池。
      await _drain(last);

      try {
        final response = await _bare.fetch<dynamic>(last.requestOptions);
        _logger.info('LlmRetry', '重试成功（第 $attempt 次）');
        handler.resolve(response);
        return;
      } on DioException catch (error) {
        last = error;
        if (!policy.shouldRetry(error)) break;
      }
    }

    handler.next(last);
  }

  /// 供日志使用的失败摘要。**刻意不返回原始 DioException** ——
  /// 它的 `toString()` 会带上完整请求头（含 Authorization）。
  static String simpleFailure(DioException error) {
    final status = error.response?.statusCode;
    return 'type=${error.type.name}${status == null ? '' : ' status=$status'}';
  }

  static Future<void> _drain(DioException error) async {
    final data = error.response?.data;
    if (data is! ResponseBody) return;
    try {
      await data.stream.drain<void>();
    } catch (_) {
      // 排空失败无关紧要：连接由适配器兜底回收。
    }
  }
}

/// 链上第 4 环：把 Dio 异常替换成 [LlmFailure]，放在**最后**。
///
/// 顺序很关键：必须排在重试之后，否则第一次 429 就被换成业务异常，
/// 重试拦截器再也认不出「这是个可重试的 429」。
class LlmErrorMapInterceptor extends Interceptor {
  const LlmErrorMapInterceptor();

  @override
  void onError(DioException err, ErrorInterceptorHandler handler) {
    // 已是业务异常（例如密钥缺失）就不要再包一层。
    if (err.error is AppFailure) {
      handler.next(err);
      return;
    }
    handler.next(
      DioException(
        requestOptions: err.requestOptions,
        response: err.response,
        type: err.type,
        error: LlmFailures.fromDio(err),
        stackTrace: err.stackTrace,
        message: err.message,
      ),
    );
  }
}
