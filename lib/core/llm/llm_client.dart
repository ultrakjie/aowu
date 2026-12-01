import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

import '../error/app_failure.dart';
import '../error/result.dart';
import '../logging/app_logger.dart';
import '../storage/secure_store.dart';
import '../utils/json_coerce.dart';
import 'chat_completion.dart';
import 'llm_endpoints.dart';
import 'llm_interceptors.dart';
import 'llm_provider.dart';
import 'sse_stream.dart';

/// 大模型 HTTP 客户端。
///
/// ## 职责边界
///
/// 只做「把 [ChatCompletionRequest] 变成 HTTP 请求、把响应变回值对象」。
/// **不含**上下文裁剪、工具循环、重试以外的策略、也不认识任何业务工具 ——
/// 那些在 P5 的 `ChatToolLoop` 里。这样本类才能被设置页（连通性测试、
/// 拉取模型清单）、对话页、以及将来的会话回放三处复用。
///
/// ## 两个入口的取舍
///
/// - [complete]：非流式。工具循环的**后续轮次**用它 —— 后续轮次没有
///   「让用户尽早看到字」的需求，而一次性拿到完整响应能让 JSON 解析、
///   工具调用拼装简单一个量级。
/// - [stream]：SSE。**只用于首轮**，让用户尽早看到模型在说话。
///
/// ## 拦截器顺序（不可随意调整）
///
/// `Auth` → `Log` → `Retry` → `ErrorMap`。理由见各拦截器文档，
/// 最关键的一条是：`ErrorMap` 必须最后，否则 `Retry` 认不出可重试的 429。
class LlmClient {
  /// 传入的 [dio] 会被本客户端**接管**（追加上述 4 个拦截器）。
  /// 因此**不要**把同一个 Dio 实例交给两个 LlmClient，也不要在外部
  /// 单独再添一轮 LLM 拦截器。
  LlmClient({
    required Dio dio,
    required SecureStore secureStore,
    required AppLogger logger,
    LlmRetryPolicy retryPolicy = const LlmRetryPolicy(),
    Future<void> Function(Duration)? sleeper,
  }) : _dio = dio {
    dio.interceptors.addAll(<Interceptor>[
      LlmAuthInterceptor(store: secureStore, logger: logger),
      LlmLogInterceptor(logger: logger),
      LlmRetryInterceptor(dio: dio, logger: logger, policy: retryPolicy, sleeper: sleeper),
      const LlmErrorMapInterceptor(),
    ]);
  }

  /// 错误体最多读这么多字节就够提取说明了。
  ///
  /// 上限存在的意义是**不让一个行为异常的服务商把我们卡死**：
  /// 若它返回一个不结束的流，无上限地读会让「保存设置」按钮永远转圈。
  static const int _kMaxErrorBodyBytes = 4096;

  /// 「服务商其实没走流式」时最多读这么多字节。
  ///
  /// 比错误体宽松得多（完整响应要装得下整段回答），但仍然有上限。
  static const int _kMaxWholeBodyBytes = 256 * 1024;

  final Dio _dio;

  Dio get dio => _dio;

  /// 非流式补全。
  Future<Result<ChatCompletionResponse>> complete(
    ChatCompletionRequest request, {
    required LlmProvider provider,
    CancelToken? cancelToken,
  }) async {
    final url = LlmEndpoints.chatCompletions(provider.baseUrl);
    if (url.isEmpty) {
      return const Result.err(
        LlmFailure('该服务商尚未填写接口地址', kind: LlmFailureKind.badRequest),
      );
    }

    try {
      final response = await _dio.post<dynamic>(
        url,
        data: request.copyWith(stream: false).toJson(),
        options: _optionsFor(provider, request, stream: false),
        cancelToken: cancelToken,
      );
      // 服务商把 JSON 当字符串回、或者 200 里塞错误对象，都由 parse 兜住。
      return ChatCompletionResponse.parse(response.data);
    } on DioException catch (error) {
      return Result.err(await _failureOf(error));
    } catch (error) {
      return Result.err(
        LlmFailure('请求失败：$error', cause: error, kind: LlmFailureKind.unknown),
      );
    }
  }

  /// 流式补全（SSE）。
  ///
  /// **注意返回类型是 `Stream<StreamEvent>` 而不是 `Stream<Result<...>>`**：
  /// 错误也是流的一部分（[StreamError]），这样「已经收到的文字」不会被异常
  /// 掀掉 —— 断网时用户看到的是「已输出的内容 + 一行错误提示」，而不是空白。
  ///
  /// 取消：传入 [CancelToken] 并调用 `cancel()`。取消时流**静默结束**，
  /// 不会产出 [StreamError] —— 用户自己点的停止不是错误。
  Stream<StreamEvent> stream(
    ChatCompletionRequest request, {
    required LlmProvider provider,
    CancelToken? cancelToken,
  }) async* {
    final url = LlmEndpoints.chatCompletions(provider.baseUrl);
    if (url.isEmpty) {
      yield const StreamError(LlmFailure('该服务商尚未填写接口地址', kind: LlmFailureKind.badRequest));
      return;
    }

    final Response<dynamic> response;
    try {
      response = await _dio.post<dynamic>(
        url,
        data: request.copyWith(stream: true).toJson(),
        options: _optionsFor(provider, request, stream: true),
        cancelToken: cancelToken,
      );
    } on DioException catch (error) {
      if (_isCancellation(error)) return;
      yield StreamError(await _failureOf(error));
      return;
    } catch (error) {
      yield StreamError(LlmFailure('请求失败：$error', cause: error));
      return;
    }

    final body = response.data;
    if (body is! ResponseBody) {
      // `ResponseType.stream` 下 dio 一定给 ResponseBody，这里只是兜底。
      yield* _eventsFromWholeResponse(ChatCompletionResponse.parse(body));
      return;
    }

    // ⚠️ 是否流式**只能看响应头**：`ResponseType.stream` 下无论服务商回的是
    // SSE 还是普通 JSON，dio 都会把它包成 ResponseBody，所以
    // 「`data is! ResponseBody` 就说明没走流式」这个直觉是错的
    // （真机上表现为：服务商支持一次性返回，我们却当成空流报错）。
    final contentType = response.headers.value(Headers.contentTypeHeader)?.toLowerCase() ?? '';
    if (!contentType.contains('event-stream')) {
      // 少数中转/兼容层无视 `stream: true`，直接回一份完整 JSON。
      final text = await _readWholeBody(body);
      final parsed = ChatCompletionResponse.parse(text);
      if (parsed.isOk) {
        yield* _eventsFromWholeResponse(parsed);
        return;
      }
      // 连 JSON 都不是 —— 也可能只是没声明 content-type 的 SSE，按 SSE 再试一次。
      final fallback = ChatSseParser();
      for (final event in fallback.addChunk(text)) {
        yield event;
        if (event is StreamError) return;
      }
      for (final event in fallback.finish()) {
        yield event;
      }
      return;
    }

    final parser = ChatSseParser();
    try {
      // ⚠️ 必须用**流式** UTF-8 解码器（`utf8.decoder.bind`），
      // 不能对每个 chunk 单独 `utf8.decode`：一个中文字符占 3 字节，
      // 网络切分完全可能把它劈成两半，逐块解码会直接抛 FormatException
      // 或吐出半个乱码字。中文回复是主流场景，这条不是理论风险。
      await for (final text in utf8.decoder.bind(body.stream)) {
        for (final event in parser.addChunk(text)) {
          yield event;
          // StreamError 之后 parser 已自锁，继续消费流没有意义。
          if (event is StreamError) return;
        }
        if (parser.isFinished) break;
      }
    } on DioException catch (error) {
      if (_isCancellation(error)) return;
      yield StreamError(await _failureOf(error));
      return;
    } catch (error) {
      yield StreamError(
        LlmFailure(
          '流式响应读取中断：$error',
          cause: error,
          kind: LlmFailureKind.malformedResponse,
        ),
      );
      return;
    }

    // 补上 finish_reason / usage / [DONE] 之前的残留半行。
    for (final event in parser.finish()) {
      yield event;
    }
  }

  /// 拉取服务商提供的模型清单（GET `/models`）。
  ///
  /// 设置页的「拉取模型」与「连通性测试」都走它 —— 这是**不被写死的模型名
  /// 困住**的关键，也是验证「地址 + 密钥」这套组合是否真的可用**唯一**
  /// 可靠的自动化手段。
  Future<Result<List<String>>> listModels({
    required LlmProvider provider,
    CancelToken? cancelToken,
  }) async {
    final url = LlmEndpoints.models(provider.baseUrl);
    if (url.isEmpty) {
      return const Result.err(
        LlmFailure('该服务商尚未填写接口地址', kind: LlmFailureKind.badRequest),
      );
    }

    try {
      final response = await _dio.get<dynamic>(
        url,
        options: Options(
          method: 'GET',
          responseType: ResponseType.json,
          headers: const <String, dynamic>{'Accept': 'application/json'},
          extra: <String, dynamic>{
            kLlmProviderIdKey: provider.id,
            kLlmRequiresApiKeyKey: provider.requiresApiKey,
          },
        ),
        cancelToken: cancelToken,
      );
      return _parseModelList(response.data);
    } on DioException catch (error) {
      return Result.err(await _failureOf(error));
    } catch (error) {
      return Result.err(LlmFailure('拉取模型列表失败：$error', cause: error));
    }
  }

  /// 解析 `/models` 响应。
  ///
  /// 三种形态都见过：`{"data":[{"id":"..."}]}`（标准）、
  /// `{"models":[...]}`（部分中转）、以及**裸数组**（少数自建服务）。
  static Result<List<String>> _parseModelList(Object? data) {
    final root = JsonCoerce.asMap(data);
    final raw = root == null
        ? (data is List ? data : null)
        : (root['data'] ?? root['models'] ?? root['result']);

    if (raw is! List) {
      return const Result.err(
        LlmFailure('服务商没有返回模型列表', kind: LlmFailureKind.malformedResponse),
      );
    }

    final ids = <String>{};
    for (final item in raw) {
      final map = JsonCoerce.asMap(item);
      if (map != null) {
        final id = JsonCoerce.asString(map['id']) ??
            JsonCoerce.asString(map['model']) ??
            JsonCoerce.asString(map['name']);
        if (id != null && id.trim().isNotEmpty) ids.add(id.trim());
        continue;
      }
      if (item is String && item.trim().isNotEmpty) ids.add(item.trim());
    }

    if (ids.isEmpty) {
      return const Result.err(
        LlmFailure('服务商返回的模型列表为空', kind: LlmFailureKind.malformedResponse),
      );
    }
    // 排序后再返回：下拉框的顺序稳定，用户才找得到刚才那一项。
    return Result.ok(ids.toList()..sort());
  }

  Options _optionsFor(LlmProvider provider, ChatCompletionRequest request, {required bool stream}) =>
      Options(
        method: 'POST',
        responseType: stream ? ResponseType.stream : ResponseType.json,
        headers: <String, dynamic>{
          'Accept': stream ? 'text/event-stream' : 'application/json',
        },
        extra: <String, dynamic>{
          kLlmProviderIdKey: provider.id,
          kLlmRequiresApiKeyKey: provider.requiresApiKey,
          kLlmModelKey: request.model,
          kLlmStreamKey: stream,
        },
      );

  /// 把 Dio 异常变成业务失败。
  ///
  /// 之所以可能**再算一次**（错误映射拦截器已经算过一遍）：流式请求的
  /// `response.data` 是尚未消费的 `ResponseBody`，拦截器里同步读不到文本，
  /// 而服务商的说明恰好全在里面（`"invalid api key"` 之类）。
  /// 所以这里读出来、交给**同一个** [LlmFailures.fromDio] 重算，
  /// 而不是另写一套映射规则。
  Future<AppFailure> _failureOf(DioException error) async {
    final bodyText = await _readErrorBody(error);
    if (bodyText == null && error.error is AppFailure) return error.error as AppFailure;
    return LlmFailures.fromDio(error, bodyText: bodyText);
  }

  /// 用户主动取消。**不产出错误事件**：点了「停止」却弹出红字是纯粹的骚扰。
  static bool _isCancellation(DioException error) {
    if (error.type == DioExceptionType.cancel) return true;
    final inner = error.error;
    return inner is LlmFailure && inner.kind == LlmFailureKind.cancelled;
  }

  static Future<String?> _readErrorBody(DioException error) async {
    final data = error.response?.data;
    if (data is! ResponseBody) return null;

    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in data.stream) {
        builder.add(chunk);
        if (builder.length >= _kMaxErrorBodyBytes) break;
      }
    } catch (_) {
      // 读不到就算了，退回按状态码给出的通用文案。
      return null;
    }
    if (builder.isEmpty) return null;
    // 错误体可能是坏编码（尤其是老网关），用 allowMalformed 而不是抛异常。
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  /// 把整个响应体读成文本（有上限）。用于「服务商没走流式」的降级路径。
  static Future<String> _readWholeBody(ResponseBody body) async {
    final builder = BytesBuilder(copy: false);
    try {
      await for (final chunk in body.stream) {
        builder.add(chunk);
        if (builder.length >= _kMaxWholeBodyBytes) break;
      }
    } catch (_) {
      // 读失败就用已读到的部分，后面自然会落到「解析失败」分支。
    }
    return utf8.decode(builder.takeBytes(), allowMalformed: true);
  }

  /// 「服务商无视 stream 参数回了完整 JSON」时的降级路径。
  Stream<StreamEvent> _eventsFromWholeResponse(Result<ChatCompletionResponse> parsed) async* {
    final failure = parsed.failureOrNull;
    if (failure != null) {
      yield StreamError(failure);
      return;
    }
    final value = parsed.requireValue;
    final text = value.message.content;
    if (text != null && text.isNotEmpty) yield TextDelta(text);

    final calls = value.message.toolCalls;
    for (var index = 0; index < calls.length; index++) {
      final call = calls[index];
      yield ToolCallDelta(
        index: index,
        id: call.id,
        nameDelta: call.name,
        argumentsDelta: call.arguments,
      );
    }
    yield StreamFinished(finishReason: value.finishReason, usage: value.usage);
  }
}
