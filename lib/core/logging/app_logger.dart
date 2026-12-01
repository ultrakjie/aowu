import 'dart:async';

import 'log_entry.dart';
import 'secret_redactor.dart';

/// 全局分级日志，带**环形缓冲**。
///
/// ## 为什么需要缓冲，而不只是 `print`
///
/// BLE 调试的典型场景是「刚才那三秒到底发了什么」。等用户切到日志面板时，
/// 那几帧早已过去 —— 所以必须**先留住**，再让 UI 事后读取。
/// 直接用 `Stream` 也不行：订阅是后挂的，早于订阅产生的日志会丢。
///
/// ## 容量是安全阀，不是节俭
///
/// 帧日志按 10Hz 产生，[capacity] 必须兜住「一轮完整复现」所需的窗口
/// （500 条 ≈ 50 秒的纯帧流）。超出后丢弃**最旧**的，保留最近的现场。
///
/// ## 与 `FlutterError.onError` 的关系
///
/// 本类**不**接管 `FlutterError.onError`：框架错误应交给 `ErrorWidget` 与崩溃上报，
/// 混进业务日志只会让「安全事件回溯」变得不可读。
///
/// ## 脱敏是**兜底**，不是主防线
///
/// [redactSecrets] 默认开启，所有进缓冲的文本都会过一遍 [SecretRedactor]。
/// 但正确做法始终是「不把密钥传进来」（`AuthInterceptor` 就是这么写的）——
/// 这道兜底是给第三方库、异常 `toString()`、以及调试期临时加的日志用的。
/// 关掉它只在一种情况下合理：排查脱敏规则本身误伤日志内容。
class AppLogger {
  AppLogger({
    this.capacity = 500,
    this.minLevel = LogLevel.debug,
    this.redactSecrets = true,
    DateTime Function()? clock,
  })  : _clock = clock ?? DateTime.now,
        assert(capacity > 0, '环形缓冲容量必须为正');


  /// 环形缓冲容量（条）。超出丢弃最旧的。
  final int capacity;

  /// 低于此级别的日志**直接丢弃**，不进缓冲、不进流。
  ///
  /// 与「记录后再过滤」的区别很关键：帧日志量级是 10Hz，
  /// 若先入缓冲再过滤，一次调试会话就能把 500 条容量冲干净，
  /// 把真正需要的安全事件挤出去。
  LogLevel minLevel;

  /// 是否对入缓冲的文本做密钥脱敏。见类文档「脱敏是兜底」。
  final bool redactSecrets;

  final DateTime Function() _clock;

  /// 新的在前（`recent.first` 是最新一条），与 UI 列表的展示顺序一致。
  final List<LogEntry> _buffer = <LogEntry>[];

  final StreamController<LogEntry> _controller = StreamController<LogEntry>.broadcast(sync: true);

  int _dropped = 0;
  bool _disposed = false;

  /// 实时日志流。广播流，无订阅者时事件被丢弃（但缓冲仍会记录）。
  ///
  /// `sync: true` 是刻意的：测试与日志面板都期望 `log()` 返回后立即可见，
  /// 而不必等一个微任务。本应用的日志量（峰值 ~20/s）远达不到让同步派发成为瓶颈的规模。
  Stream<LogEntry> get entries => _controller.stream;

  /// 当前缓冲内容，最新在前。
  List<LogEntry> get recent => List<LogEntry>.unmodifiable(_buffer);

  int get length => _buffer.length;

  /// 因超出 [capacity] 而被丢弃的条数。持续增长说明应该提高容量或调高 [minLevel]。
  int get droppedCount => _dropped;

  bool get isDisposed => _disposed;

  void log(LogLevel level, String tag, String message, {Object? detail}) {
    if (_disposed) return;
    if (!level.isAtLeast(minLevel)) return;

    final entry = LogEntry(
      at: _clock(),
      level: level,
      tag: tag,
      message: redactSecrets ? SecretRedactor.redact(message) : message,
      detail: redactSecrets ? SecretRedactor.redactDetail(detail) : detail,
    );
    _buffer.insert(0, entry);
    if (_buffer.length > capacity) {
      _buffer.removeRange(capacity, _buffer.length);
      _dropped += 1;
    }
    _controller.add(entry);
  }

  void debug(String tag, String message, {Object? detail}) => log(LogLevel.debug, tag, message, detail: detail);

  void info(String tag, String message, {Object? detail}) => log(LogLevel.info, tag, message, detail: detail);

  void warn(String tag, String message, {Object? detail}) => log(LogLevel.warn, tag, message, detail: detail);

  void error(String tag, String message, {Object? detail}) => log(LogLevel.error, tag, message, detail: detail);

  /// 按标签筛选，最新在前。
  ///
  /// [limit] 为 0 表示不限制；面板默认取最近的若干条，避免一次渲染上千行。
  List<LogEntry> byTag(String tag, {int limit = 0}) {
    final matched = <LogEntry>[];
    for (final entry in _buffer) {
      if (entry.tag != tag) continue;
      matched.add(entry);
      if (limit > 0 && matched.length >= limit) break;
    }
    return List<LogEntry>.unmodifiable(matched);
  }

  /// 按级别阈值筛选，最新在前。
  List<LogEntry> atLeast(LogLevel level, {int limit = 0}) {
    final matched = <LogEntry>[];
    for (final entry in _buffer) {
      if (!entry.level.isAtLeast(level)) continue;
      matched.add(entry);
      if (limit > 0 && matched.length >= limit) break;
    }
    return List<LogEntry>.unmodifiable(matched);
  }

  /// 当前出现过的所有标签（去重，按首次出现顺序）。
  List<String> get tags {
    final seen = <String>{};
    final out = <String>[];
    for (final entry in _buffer.reversed) {
      if (seen.add(entry.tag)) out.add(entry.tag);
    }
    return List<String>.unmodifiable(out);
  }

  void clear() {
    _buffer.clear();
    _dropped = 0;
  }

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _controller.close();
  }
}
