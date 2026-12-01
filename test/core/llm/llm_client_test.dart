import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/llm/chat_completion.dart';
import 'package:dglab/core/llm/llm_client.dart';
import 'package:dglab/core/llm/llm_interceptors.dart';
import 'package:dglab/core/llm/llm_provider.dart';
import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/storage/secure_store.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_http_adapter.dart';
import '../../support/fake_secure_key_value_store.dart';

/// 一份「标准」SSE 文本，多处复用。
///
/// 刻意写成**三条独立的 data 行 + [DONE]**：真实服务商就是这样，
/// 而任何「攒到空行才处理」的实现都会在这里卡住。
const String _sseText = 'data: {"id":"c1","choices":[{"index":0,"delta":{"content":"你好"}}]}\n'
    '\n'
    'data: {"choices":[{"index":0,"delta":{"content":"，世界"}}]}\n'
    '\n'
    'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n'
    '\n'
    'data: [DONE]\n'
    '\n';

void main() {
  late FakeHttpAdapter adapter;
  late FakeSecureKeyValueStore backend;
  late AppLogger logger;
  late Dio dio;
  late SecureStore secureStore;
  late LlmClient client;
  late List<Duration> sleeps;

  const provider = LlmProvider(
    id: 'p1',
    name: '测试服务商',
    baseUrl: 'https://api.test.com/v1',
  );

  /// 请求体里的模型名，断言 URL 与 body 时复用。
  ChatCompletionRequest request({bool stream = false}) => ChatCompletionRequest(
        model: 'test-model',
        messages: const <ChatMessage>[ChatMessage.user('你好')],
        stream: stream,
      );

  setUp(() {
    adapter = FakeHttpAdapter();
    backend = FakeSecureKeyValueStore()..values['llm_apikey_p1'] = 'sk-testkey-abcdefghijklmn';
    logger = AppLogger();
    secureStore = SecureStore(backend: backend, logger: logger);
    dio = Dio()..httpClientAdapter = adapter;
    sleeps = <Duration>[];
    client = LlmClient(
      dio: dio,
      secureStore: secureStore,
      logger: logger,
      retryPolicy: const LlmRetryPolicy(maxRetries: 2),
      // 注入 sleeper：断言退避时长，且**真的不等** —— 否则这套用例要跑 7 秒。
      sleeper: (duration) async => sleeps.add(duration),
    );
  });

  String loggedText() =>
      logger.recent.map((entry) => '${entry.message}|${entry.detail}').join('\n');

  Future<List<StreamEvent>> collect(Stream<StreamEvent> source) => source.toList();

  group('LlmRetryPolicy', () {
    test('退避时长按 2 倍递增', () {
      const policy = LlmRetryPolicy(maxRetries: 3);
      expect(policy.delayFor(1), const Duration(seconds: 1));
      expect(policy.delayFor(2), const Duration(seconds: 2));
      expect(policy.delayFor(3), const Duration(seconds: 4));
      expect(policy.delayFor(0), Duration.zero);
    });

    test('退避时长有上限，避免参数写大后失控', () {
      const policy = LlmRetryPolicy(maxRetries: 9, baseDelay: Duration(seconds: 10));
      expect(policy.delayFor(5), const Duration(seconds: 30));
    });

    test('只重试瞬时失败：429/5xx/超时/连接错误', () {
      const policy = LlmRetryPolicy();
      DioException errorOf(DioExceptionType type, {int? status}) => DioException(
            requestOptions: RequestOptions(path: '/x'),
            type: type,
            response: status == null
                ? null
                : Response<dynamic>(requestOptions: RequestOptions(path: '/x'), statusCode: status),
          );

      expect(policy.shouldRetry(errorOf(DioExceptionType.badResponse, status: 429)), isTrue);
      expect(policy.shouldRetry(errorOf(DioExceptionType.badResponse, status: 503)), isTrue);
      expect(policy.shouldRetry(errorOf(DioExceptionType.connectionTimeout)), isTrue);
      expect(policy.shouldRetry(errorOf(DioExceptionType.receiveTimeout)), isTrue);
      expect(policy.shouldRetry(errorOf(DioExceptionType.connectionError)), isTrue);

      // 4xx 绝不重试：请求本身有问题，重试只是把同一份错误多打几遍。
      expect(policy.shouldRetry(errorOf(DioExceptionType.badResponse, status: 400)), isFalse);
      expect(policy.shouldRetry(errorOf(DioExceptionType.badResponse, status: 401)), isFalse);
      expect(policy.shouldRetry(errorOf(DioExceptionType.badResponse, status: 404)), isFalse);
      expect(policy.shouldRetry(errorOf(DioExceptionType.cancel)), isFalse);
      expect(policy.shouldRetry(errorOf(DioExceptionType.badCertificate)), isFalse);
      expect(policy.shouldRetry(errorOf(DioExceptionType.unknown)), isFalse);
    });

    test('maxRetries = 0 时任何错误都不重试', () {
      const policy = LlmRetryPolicy(maxRetries: 0);
      final error = DioException(
        requestOptions: RequestOptions(path: '/x'),
        type: DioExceptionType.badResponse,
        response: Response<dynamic>(requestOptions: RequestOptions(path: '/x'), statusCode: 500),
      );
      expect(policy.shouldRetry(error), isFalse);
    });
  });

  group('LlmFailures 映射', () {
    test('401/403 → unauthorized，404 → badRequest 且提示地址前缀', () {
      DioException error(int status, {Object? body}) => DioException(
            requestOptions: RequestOptions(path: '/x'),
            type: DioExceptionType.badResponse,
            response: Response<dynamic>(
              requestOptions: RequestOptions(path: '/x'),
              statusCode: status,
              data: body,
            ),
          );

      expect(LlmFailures.fromDio(error(401)).kind, LlmFailureKind.unauthorized);
      expect(LlmFailures.fromDio(error(403)).kind, LlmFailureKind.unauthorized);
      expect(LlmFailures.fromDio(error(429)).kind, LlmFailureKind.rateLimited);
      expect(LlmFailures.fromDio(error(500)).kind, LlmFailureKind.serverError);
      expect(LlmFailures.fromDio(error(400)).kind, LlmFailureKind.badRequest);
      expect(LlmFailures.fromDio(error(404)).message, contains('/v1'));
      expect(
        LlmFailures.fromDio(error(500)).statusCode,
        500,
        reason: '状态码要带出来，否则日志里只剩一句「服务商内部错误」',
      );
    });

    test('从各种错误体形态里提取说明', () {
      expect(LlmFailures.serverMessage('{"error":{"message":"额度不足"}}'), '额度不足');
      expect(LlmFailures.serverMessage('{"error":"bad key"}'), 'bad key');
      expect(LlmFailures.serverMessage('{"message":"缺少 model"}'), '缺少 model');
      expect(LlmFailures.serverMessage('  限流了，稍后再试  '), '限流了，稍后再试');
      // 网关错误页必须丢掉：把 HTML 塞进对话框只会让用户以为应用坏了。
      expect(LlmFailures.serverMessage('<html><body>502 Bad Gateway</body></html>'), isNull);
      expect(LlmFailures.serverMessage(''), isNull);
      expect(LlmFailures.serverMessage(null), isNull);
    });

    test('识别「模型不支持工具调用」并给出可执行提示', () {
      final error = DioException(
        requestOptions: RequestOptions(path: '/x'),
        type: DioExceptionType.badResponse,
        response: Response<dynamic>(
          requestOptions: RequestOptions(path: '/x'),
          statusCode: 400,
          data: const <String, dynamic>{'error': 'This model does not support tools'},
        ),
      );
      expect(LlmFailures.fromDio(error).kind, LlmFailureKind.toolsUnsupported);
    });
  });

  group('认证拦截器', () {
    test('注入 Authorization，且 URL / body 均符合预期', () async {
      adapter.always(() => FakeResponses.completion());
      final result = await client.complete(request(), provider: provider);

      expect(result.isOk, isTrue);
      expect(adapter.lastRequest.uri.toString(), 'https://api.test.com/v1/chat/completions');
      expect(adapter.lastRequest.headers['Authorization'], 'Bearer sk-testkey-abcdefghijklmn');
      expect(adapter.lastBody['model'], 'test-model');
      expect(adapter.lastBody.containsKey('stream'), isFalse, reason: '非流式不该发 stream 字段');
      expect(adapter.lastBody['messages'], hasLength(1));
    });

    test('未配置密钥时直接失败，**不发请求**', () async {
      const other = LlmProvider(id: 'nokey', name: '没配密钥', baseUrl: 'https://api.test.com/v1');
      final result = await client.complete(request(), provider: other);

      expect(result.isErr, isTrue);
      expect((result.failureOrNull! as LlmFailure).kind, LlmFailureKind.missingApiKey);
      expect(adapter.requestCount, 0);
    });

    test('本地推理服务（requiresApiKey=false）不注入 Authorization', () async {
      adapter.always(() => FakeResponses.completion());
      const local = LlmProvider(
        id: 'ollama',
        name: 'Ollama',
        baseUrl: 'http://localhost:11434/v1',
        requiresApiKey: false,
      );

      await client.complete(request(), provider: local);

      expect(adapter.lastRequest.headers.containsKey('Authorization'), isFalse);
      expect(adapter.lastRequest.uri.toString(), 'http://localhost:11434/v1/chat/completions');
    });

    test('本机读不到密钥时报「重新保存」而不是「去申请」', () async {
      backend.failure = StateError('keystore 被重置');
      final result = await client.complete(request(), provider: provider);

      expect(result.failureOrNull!.message, contains('重新保存'));
      expect(adapter.requestCount, 0);
    });

    test('未标记服务商的请求不注入、也不报错', () async {
      adapter.always(() => FakeResponses.json(const <String, dynamic>{'data': <dynamic>[]}));
      final response = await client.dio.get<dynamic>('https://metric.test.com/ping');

      expect(response.statusCode, 200);
      expect(adapter.lastRequest.headers.containsKey('Authorization'), isFalse);
    });
  });

  group('complete', () {
    test('解析文本、finish_reason 与 token 用量', () async {
      adapter.always(
        () => FakeResponses.completion(
          content: '好的',
          usage: const <String, dynamic>{
            'prompt_tokens': 11,
            'completion_tokens': 3,
            'total_tokens': 14,
          },
        ),
      );

      final response = (await client.complete(request(), provider: provider)).requireValue;
      expect(response.message.content, '好的');
      expect(response.finishReason, 'stop');
      expect(response.usage, const TokenUsage(promptTokens: 11, completionTokens: 3, totalTokens: 14));
      expect(response.wantsToolCalls, isFalse);
    });

    test('解析工具调用，arguments 保持原始字符串', () async {
      adapter.always(
        () => FakeResponses.completion(
          toolCalls: <Map<String, dynamic>>[
            <String, dynamic>{
              'id': 'call_1',
              'type': 'function',
              'function': <String, dynamic>{
                'name': 'set_strength',
                'arguments': '{"channel":"a","mode":"set","value":12}',
              },
            },
          ],
          finishReason: 'tool_calls',
        ),
      );

      final response = (await client.complete(request(), provider: provider)).requireValue;
      expect(response.wantsToolCalls, isTrue);
      final call = response.message.toolCalls.single;
      expect(call.name, 'set_strength');
      expect(call.decodedArguments, <String, dynamic>{'channel': 'a', 'mode': 'set', 'value': 12});
    });

    test('200 里塞错误对象 → 失败而不是当成正常回复', () async {
      adapter.always(
        () => FakeResponses.json(
          const <String, dynamic>{'error': <String, dynamic>{'message': '内容审核未通过'}},
        ),
      );

      final result = await client.complete(request(), provider: provider);
      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, '内容审核未通过');
    });

    test('baseUrl 为空时立刻失败，不发请求', () async {
      const invalid = LlmProvider(id: 'p1', name: '地址没填', baseUrl: '');
      final result = await client.complete(request(), provider: invalid);

      expect(result.isErr, isTrue);
      expect(adapter.requestCount, 0);
    });

    test('缺 choices → malformedResponse', () async {
      adapter.always(() => FakeResponses.json(const <String, dynamic>{'choices': <dynamic>[]}));

      final result = await client.complete(request(), provider: provider);
      expect(result.isErr, isTrue);
      expect((result.failureOrNull! as LlmFailure).kind, LlmFailureKind.malformedResponse);
    });

    test('响应不是 JSON 时失败，但绝不抛异常上来', () async {
      // 服务商挂了反代、返回 HTML 或纯文本是常见现象，这条路径必须收敛成 Result。
      adapter.always(
        () => ResponseBody.fromString('not json at all', 200, headers: FakeResponses.jsonHeaders),
      );

      final result = await client.complete(request(), provider: provider);
      expect(result.isErr, isTrue);
      expect(result.failureOrNull, isA<AppFailure>());
    });
  });

  group('重试', () {
    test('429 之后成功，只重试一次', () async {
      adapter.enqueue((i, o) => FakeResponses.json(const <String, dynamic>{'error': 'busy'}, status: 429));
      adapter.enqueue((i, o) => FakeResponses.completion(content: '终于成功'));

      final result = await client.complete(request(), provider: provider);

      expect(result.requireValue.message.content, '终于成功');
      expect(adapter.requestCount, 2);
      expect(sleeps, const <Duration>[Duration(seconds: 1)]);
    });

    test('5xx 连续失败到用尽次数，返回**最后一次**的错误', () async {
      adapter.always(() => FakeResponses.json(const <String, dynamic>{'error': 'server down'}, status: 500));

      final result = await client.complete(request(), provider: provider);

      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, 'server down');
      expect((result.failureOrNull! as LlmFailure).kind, LlmFailureKind.serverError);
      expect(adapter.requestCount, 3, reason: 'maxRetries=2 → 首次 + 2 次重试');
      expect(sleeps, const <Duration>[Duration(seconds: 1), Duration(seconds: 2)]);
    });

    test('4xx 不重试', () async {
      adapter.always(() => FakeResponses.json(const <String, dynamic>{'error': 'bad key'}, status: 401));

      final result = await client.complete(request(), provider: provider);

      expect(result.isErr, isTrue);
      expect(adapter.requestCount, 1);
      expect(sleeps, isEmpty);
    });

    test('取消后不再重试', () async {
      final token = CancelToken();
      adapter.enqueue((i, o) {
        // 第一次请求返回时用户点了「停止」。
        o.cancelToken?.cancel();
        return FakeResponses.json(const <String, dynamic>{'error': 'busy'}, status: 429);
      });
      adapter.enqueue((i, o) => FakeResponses.completion());

      final result = await client.complete(request(), provider: provider, cancelToken: token);

      expect(result.isErr, isTrue);
      expect(adapter.requestCount, 1);
      expect(sleeps, isEmpty, reason: '已经取消了就不该再等退避时间');
    });

    test('重试会带着同一份请求头（Authorization 不丢）', () async {
      adapter.enqueue((i, o) => FakeResponses.json(const <String, dynamic>{'error': 'x'}, status: 503));
      adapter.enqueue((i, o) => FakeResponses.completion());

      await client.complete(request(), provider: provider);

      expect(adapter.requests.last.headers['Authorization'], 'Bearer sk-testkey-abcdefghijklmn');
    });
  });

  group('stream', () {
    test('逐条吐出文本增量并以 StreamFinished 收尾', () async {
      adapter.always(() => FakeResponses.sseChunks(const <String>[_sseText]));

      final events = await collect(client.stream(request(stream: true), provider: provider));

      expect(events, <StreamEvent>[
        const TextDelta('你好'),
        const TextDelta('，世界'),
        const StreamFinished(finishReason: 'stop'),
      ]);
      // 请求体里必须带 stream: true，否则服务商不会走 SSE。
      expect(adapter.lastBody['stream'], isTrue);
      expect(adapter.lastRequest.headers['Accept'], 'text/event-stream');
    });

    test('⚠️ 跨 chunk 的半行不会丢 —— 任意切分结果一致', () async {
      // 基准：整段一次给。
      adapter.always(() => FakeResponses.sseChunks(const <String>[_sseText]));
      final whole = await collect(client.stream(request(stream: true), provider: provider));
      expect(whole, hasLength(3));

      // 按 1~17 字节切分，覆盖「切在行中」「切在 data: 之后」「切在 JSON 中间」。
      for (final slice in <int>[1, 3, 7, 8, 13, 17]) {
        final sliceAdapter = FakeHttpAdapter()
          ..enqueue((i, o) => FakeResponses.sseSplit(_sseText, slice));
        final sliceClient = LlmClient(
          dio: Dio()..httpClientAdapter = sliceAdapter,
          secureStore: secureStore,
          logger: logger,
        );

        final events = await collect(sliceClient.stream(request(stream: true), provider: provider));
        expect(events, whole, reason: '按 $slice 字节切分后事件序列应完全一致');
      }
    });

    test('⚠️ 中文字符被网络切分劈开也不乱码', () async {
      // 中文在 UTF-8 里占 3 字节，按 2 字节切必然把一个字劈成两半。
      // 若实现里对每个 chunk 单独 utf8.decode，这里会抛 FormatException。
      final text = 'data: {"choices":[{"index":0,"delta":{"content":"寒蝉凄切对长亭晚"}}]}\n\n'
          'data: [DONE]\n\n';
      adapter.always(() => FakeResponses.sseSplit(text, 2));

      final events = await collect(client.stream(request(stream: true), provider: provider));

      expect(events.first, const TextDelta('寒蝉凄切对长亭晚'));
      expect(events.last, isA<StreamFinished>());
    });

    test('思维链与正文分开成两种事件', () async {
      adapter.always(
        () => FakeResponses.sseChunks(const <String>[
          'data: {"choices":[{"index":0,"delta":{"reasoning_content":"先想想"}}]}\n\n',
          'data: {"choices":[{"index":0,"delta":{"content":"答案是 42"}}]}\n\n',
          'data: {"choices":[{"index":0,"delta":{},"finish_reason":"stop"}]}\n\n',
          'data: [DONE]\n\n',
        ]),
      );

      final events = await collect(client.stream(request(stream: true), provider: provider));

      expect(events, <StreamEvent>[
        const ReasoningDelta('先想想'),
        const TextDelta('答案是 42'),
        const StreamFinished(finishReason: 'stop'),
      ]);
    });

    test('工具调用分片按 index 下发，finish_reason 为 tool_calls', () async {
      adapter.always(
        () => FakeResponses.sseChunks(const <String>[
          'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,"id":"call_1",'
              '"type":"function","function":{"name":"device_get_status","arguments":""}}]}}]}\n\n',
          'data: {"choices":[{"index":0,"delta":{"tool_calls":[{"index":0,'
              '"function":{"arguments":"{\\"channel\\":\\"a\\"}"}}]}}]}\n\n',
          'data: {"choices":[{"index":0,"delta":{},"finish_reason":"tool_calls"}]}\n\n',
          'data: [DONE]\n\n',
        ]),
      );

      final events = await collect(client.stream(request(stream: true), provider: provider));

      expect(events.whereType<ToolCallDelta>().first.id, 'call_1');
      expect(events.whereType<ToolCallDelta>().first.nameDelta, 'device_get_status');
      expect(
        events.whereType<ToolCallDelta>().last.argumentsDelta,
        '{"channel":"a"}',
      );
      expect(events.last, const StreamFinished(finishReason: 'tool_calls'));
    });

    test('服务商无视 stream 参数回完整 JSON 时退化成逐事件吐出', () async {
      adapter.always(() => FakeResponses.completion(content: '我不是流'));

      final events = await collect(client.stream(request(stream: true), provider: provider));

      expect(events, <StreamEvent>[
        const TextDelta('我不是流'),
        const StreamFinished(finishReason: 'stop'),
      ]);
    });

    test('没有 event-stream 头的 SSE 也能解析（有的代理会剥掉响应头）', () async {
      // 走的是「先当完整 JSON 试、失败再当 SSE 试」的兜底分支。
      adapter.always(() => ResponseBody.fromString(_sseText, 200));

      final events = await collect(client.stream(request(stream: true), provider: provider));

      expect(events, <StreamEvent>[
        const TextDelta('你好'),
        const TextDelta('，世界'),
        const StreamFinished(finishReason: 'stop'),
      ]);
    });

    test('空流 → StreamError（而不是静默结束）', () async {
      adapter.always(() => FakeResponses.sseChunks(const <String>[]));

      final events = await collect(client.stream(request(stream: true), provider: provider));

      expect(events, hasLength(1));
      expect(events.single, isA<StreamError>());
      expect(
        (events.single as StreamError).failure.message,
        contains('没有返回任何内容'),
      );
    });

    test('HTTP 401 → StreamError，且带上服务商原文（错误体是未读的流）', () async {
      adapter.always(
        () => FakeResponses.errorBody(
          const <String, dynamic>{'error': <String, dynamic>{'message': 'invalid api key'}},
          status: 401,
        ),
      );

      final events = await collect(client.stream(request(stream: true), provider: provider));

      final error = events.single as StreamError;
      expect(error.failure.message, 'invalid api key');
      expect((error.failure as LlmFailure).kind, LlmFailureKind.unauthorized);
    });

    test('流到一半被用户取消 → 静默结束，不产出错误', () async {
      adapter.enqueue(
        (i, o) => FakeResponses.sseThenThrow(
          'data: {"choices":[{"index":0,"delta":{"content":"前半句"}}]}\n\n',
          DioException(requestOptions: o, type: DioExceptionType.cancel),
        ),
      );

      final events = await collect(client.stream(request(stream: true), provider: provider));

      expect(events, <StreamEvent>[const TextDelta('前半句')]);
    });

    test('流到一半网络断了 → 已收到的文字保留，末尾补一个错误事件', () async {
      adapter.enqueue(
        (i, o) => FakeResponses.sseThenThrow(
          'data: {"choices":[{"index":0,"delta":{"content":"前半句"}}]}\n\n',
          StateError('connection reset'),
        ),
      );

      final events = await collect(client.stream(request(stream: true), provider: provider));

      expect(events.first, const TextDelta('前半句'));
      expect(events.last, isA<StreamError>());
      expect((events.last as StreamError).failure.message, contains('读取中断'));
    });

    test('请求发出前就取消 → 流里什么都没有', () async {
      final token = CancelToken()..cancel();
      adapter.always(() => FakeResponses.sseChunks(const <String>[_sseText]));

      final events = await collect(
        client.stream(request(stream: true), provider: provider, cancelToken: token),
      );

      expect(events, isEmpty);
      expect(adapter.requestCount, 0);
    });

    test('baseUrl 为空 → 一个 StreamError，不发请求', () async {
      const invalid = LlmProvider(id: 'p1', name: '地址没填', baseUrl: '');
      final events = await collect(client.stream(request(stream: true), provider: invalid));

      expect(events, hasLength(1));
      expect(events.single, isA<StreamError>());
      expect(adapter.requestCount, 0);
    });
  });

  group('listModels', () {
    test('解析标准 data 数组并排序、去重', () async {
      adapter.always(
        () => FakeResponses.json(const <String, dynamic>{
          'data': <dynamic>[
            <String, dynamic>{'id': 'mimo-v2.5'},
            <String, dynamic>{'id': 'mimo-v2.5-pro'},
            <String, dynamic>{'id': 'mimo-v2.5'},
          ],
        }),
      );

      final models = (await client.listModels(provider: provider)).requireValue;
      expect(models, <String>['mimo-v2.5', 'mimo-v2.5-pro']);
      expect(adapter.lastRequest.uri.toString(), 'https://api.test.com/v1/models');
    });

    test('容忍裸数组与 name 字段', () async {
      adapter.always(
        () => FakeResponses.json(const <dynamic>[
          <String, dynamic>{'name': 'qwen-max'},
          'glm-4',
        ]),
      );

      expect((await client.listModels(provider: provider)).requireValue, <String>['glm-4', 'qwen-max']);
    });

    test('不是列表 → malformedResponse', () async {
      adapter.always(() => FakeResponses.json(const <String, dynamic>{'ok': true}));

      final result = await client.listModels(provider: provider);
      expect((result.failureOrNull! as LlmFailure).kind, LlmFailureKind.malformedResponse);
    });

    test('401 → unauthorized（设置页据此提示密钥无效）', () async {
      adapter.always(
        () => FakeResponses.json(const <String, dynamic>{'error': 'invalid key'}, status: 401),
      );

      final result = await client.listModels(provider: provider);
      expect((result.failureOrNull! as LlmFailure).kind, LlmFailureKind.unauthorized);
    });
  });

  group('日志', () {
    test('记录 host + path、模型名与 token 用量', () async {
      adapter.always(
        () => FakeResponses.completion(
          usage: const <String, dynamic>{'prompt_tokens': 5, 'completion_tokens': 2, 'total_tokens': 7},
        ),
      );

      await client.complete(request(), provider: provider);

      final text = loggedText();
      expect(text, contains('→ POST api.test.com/v1/chat/completions'));
      expect(text, contains('test-model'));
      expect(text, contains('← 200'));
      expect(text, contains('TokenUsage(in: 5, out: 2, total: 7)'));
    });

    test('流式请求标注「流式」，并记「已建立」而不是把响应体打出来', () async {
      adapter.always(() => FakeResponses.sseChunks(const <String>[_sseText]));

      await collect(client.stream(request(stream: true), provider: provider));

      final text = loggedText();
      expect(text, contains('流式'));
      expect(text, contains('流式已建立'));
    });

    test('⚠️ query string 绝不进日志（有的服务商把密钥放在 ?key= 里）', () async {
      adapter.always(() => FakeResponses.json(const <String, dynamic>{'data': <dynamic>[]}));

      await client.dio.get<dynamic>('https://api.test.com/v1/models?key=TOPSECRET');

      expect(loggedText(), contains('api.test.com/v1/models'));
      expect(loggedText(), isNot(contains('TOPSECRET')));
    });

    test('⚠️ 密钥不落日志 —— 这是**构造上**保证的，不是靠脱敏兜的', () async {
      // 特意把脱敏关掉：若拦截器真把密钥写进日志，这条就会失败。
      // 开着脱敏时两种实现都「通过」，等于没测。
      final rawLogger = AppLogger(redactSecrets: false);
      final rawClient = LlmClient(
        dio: Dio()..httpClientAdapter = adapter,
        secureStore: SecureStore(backend: backend, logger: rawLogger),
        logger: rawLogger,
      );
      adapter.always(() => FakeResponses.completion());
      adapter.enqueue((i, o) => FakeResponses.json(const <String, dynamic>{'error': 'x'}, status: 503));
      adapter.enqueue((i, o) => FakeResponses.completion());

      await rawClient.complete(request(), provider: provider);
      // 顺带覆盖重试路径的日志（重试日志最容易顺手把 err 整个打出来）。
      await rawClient.complete(request(), provider: provider);

      final text = rawLogger.recent
          .map((entry) => '${entry.message}|${entry.detail}')
          .join('\n');
      expect(text, isNot(contains('sk-testkey')));
      expect(text, isNot(contains('Bearer ')));
      expect(SecretRedactorProbe.hasSecret(text), isFalse);
    });

    test('错误也会进日志，且带可读说明', () async {
      adapter.always(() => FakeResponses.json(const <String, dynamic>{'error': '额度不足'}, status: 402));

      await client.complete(request(), provider: provider);

      final text = loggedText();
      expect(text, contains('✗ 402'));
      expect(text, contains('额度不足'));
    });

    test('重试日志不包含原始 DioException 的 toString（会带请求头）', () async {
      adapter.always(() => FakeResponses.json(const <String, dynamic>{'error': 'x'}, status: 500));

      await client.complete(request(), provider: provider);

      final text = loggedText();
      expect(text, contains('第 1/2 次重试'));
      expect(text, contains('type=badResponse status=500'));
      expect(text, isNot(contains('DioException')));
    });
  });
}

/// 断言日志里不含密钥的探针。
///
/// 直接在测试里写正则会和 `SecretRedactor` 的实现耦合，所以这里只做
/// 「像不像密钥」的粗判：`sk-` / `Bearer ` / 24 位以上连续字母数字。
abstract final class SecretRedactorProbe {
  static bool hasSecret(String text) {
    if (text.contains('sk-')) return true;
    if (text.toLowerCase().contains('bearer')) return true;
    return RegExp(r'[A-Za-z0-9_\-]{24,}').hasMatch(text);
  }
}
