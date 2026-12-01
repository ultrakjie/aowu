import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';

/// 假的 Dio 适配器：**不联网**地驱动整条拦截器链。
///
/// 之所以在适配器层做假（而不是 mock 掉 `Dio`）：拦截器是链式挂在
/// `Dio` 内部的，mock 掉 Dio 就等于把被测对象一起 mock 了 ——
/// 认证注入、重试退避、错误映射这三件事恰恰只能在真实链路上验证。
///
/// 它同时记录每次请求的 [RequestOptions]，因此可以直接断言
/// 「Authorization 头注入了没有」「一共发了几次」「body 里有没有 stream」。
class FakeHttpAdapter implements HttpClientAdapter {
  FakeHttpAdapter();

  final List<RequestOptions> requests = <RequestOptions>[];

  /// 每次请求的 `options.data` 快照（dio 的变换器不会改写它，所以是原始 Map）。
  final List<Object?> bodies = <Object?>[];

  final List<ResponseBody Function(int index, RequestOptions options)> _responders =
      <ResponseBody Function(int index, RequestOptions options)>[];

  /// 排好队的一次性响应。用完之后重复最后一个 —— 这样「一直返回 500」
  /// 只要 `enqueue(serverError())` 一次。
  void enqueue(ResponseBody Function(int index, RequestOptions options) responder) =>
      _responders.add(responder);

  int get requestCount => requests.length;

  RequestOptions get lastRequest => requests.last;

  Map<String, dynamic> get lastBody => bodies.last! as Map<String, dynamic>;

  /// 「每次都给同一个响应」。
  void always(ResponseBody Function() responder) =>
      enqueue((index, options) => responder());

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final index = requests.length;
    requests.add(options);
    bodies.add(options.data);

    if (_responders.isEmpty) {
      throw StateError('FakeHttpAdapter 没有为第 $index 次请求准备响应');
    }
    final responder = _responders[index < _responders.length ? index : _responders.length - 1];
    return responder(index, options);
  }

  @override
  void close({bool force = false}) {}
}

/// 构造响应的常用形态。
abstract final class FakeResponses {
  static Map<String, List<String>> jsonHeaders = <String, List<String>>{
    Headers.contentTypeHeader: <String>[Headers.jsonContentType],
  };

  static Map<String, List<String>> sseHeaders = <String, List<String>>{
    Headers.contentTypeHeader: <String>['text/event-stream'],
  };

  /// 一份正常的 chat completion 响应。
  static ResponseBody completion({
    String content = '你好',
    List<Map<String, dynamic>> toolCalls = const <Map<String, dynamic>>[],
    String? finishReason = 'stop',
    Map<String, dynamic>? usage,
    int status = 200,
  }) =>
      json(<String, dynamic>{
        'id': 'chatcmpl-1',
        'model': 'test-model',
        'choices': <Map<String, dynamic>>[
          <String, dynamic>{
            'index': 0,
            'message': <String, dynamic>{
              'role': 'assistant',
              if (toolCalls.isEmpty) 'content': content else 'content': null,
              if (toolCalls.isNotEmpty) 'tool_calls': toolCalls,
            },
            'finish_reason': finishReason,
          },
        ],
        'usage': ?usage,
      }, status: status);

  static ResponseBody json(Object? body, {int status = 200}) =>
      ResponseBody.fromString(jsonEncode(body), status, headers: jsonHeaders);

  /// SSE 响应：每个元素是**一个网络分块**（可以只是半行）。
  static ResponseBody sseChunks(List<String> chunks, {int status = 200}) => ResponseBody(
        _byteStream(<Uint8List>[
          for (final chunk in chunks) Uint8List.fromList(utf8.encode(chunk)),
        ]),
        status,
        headers: sseHeaders,
      );

  /// SSE 响应：把整段文本按**固定字节数**切成若干块，用来模拟
  /// 「网络切分与行边界无关」，以及「一个中文字符被劈成两半」。
  static ResponseBody sseSplit(String text, int sliceBytes, {int status = 200}) {
    final bytes = utf8.encode(text);
    final slices = <Uint8List>[];
    for (var start = 0; start < bytes.length; start += sliceBytes) {
      final end = (start + sliceBytes).clamp(0, bytes.length);
      slices.add(Uint8List.fromList(bytes.sublist(start, end)));
    }
    return ResponseBody(_byteStream(slices), status, headers: sseHeaders);
  }

  /// 流到一半抛异常（模拟连接被掐断 / 用户取消）。
  static ResponseBody sseThenThrow(String prefix, Object error, {int status = 200}) => ResponseBody(
        _streamThenThrow(Uint8List.fromList(utf8.encode(prefix)), error),
        status,
        headers: sseHeaders,
      );

  /// 服务商的错误体（此时 dio 会抛 `badResponse`，`response.data` 是未消费的流）。
  static ResponseBody errorBody(Object? body, {required int status}) =>
      json(body, status: status);

  /// 一段 SSE 文本的标准首尾，便于拼装。
  static const String done = 'data: [DONE]\n\n';

  static String dataChunk(Map<String, dynamic> payload) => 'data: ${jsonEncode(payload)}\n\n';

  static Stream<Uint8List> _byteStream(List<Uint8List> slices) async* {
    for (final slice in slices) {
      yield slice;
    }
  }

  static Stream<Uint8List> _streamThenThrow(Uint8List prefix, Object error) async* {
    yield prefix;
    throw error;
  }
}
