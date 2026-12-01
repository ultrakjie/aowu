import 'package:meta/meta.dart';

/// 日志级别。
///
/// 只有四级，且刻意不含 `trace`：本项目的日志有两个消费场景 ——
/// 设备页的 BLE 帧面板、以及安全事件回溯。两者都不需要比 `debug` 更细的粒度，
/// 多一级只会让「该用哪个级别」变成一个没人能答对的问题。
enum LogLevel {
  debug(0, 'D', '调试'),
  info(1, 'I', '信息'),
  warn(2, 'W', '警告'),
  error(3, 'E', '错误');

  const LogLevel(this.severity, this.tag, this.label);

  /// 数值越大越严重，便于比较与阈值过滤。
  final int severity;

  /// 单字母缩写，用于紧凑的日志行。
  final String tag;

  /// 中文说明，用于筛选器的下拉项。
  final String label;

  bool isAtLeast(LogLevel other) => severity >= other.severity;

  /// 从持久化字符串还原。未知值返回 `null`（会回落到默认级别）。
  static LogLevel? fromName(String? name) {
    if (name == null) return null;
    for (final level in values) {
      if (level.name == name) return level;
    }
    return null;
  }
}

/// 日志标签常量。
///
/// `LogEntry.tag` 是 `String`（理由见该类文档），而字符串字面量散落各处
/// 会出现 `'ble'` / `'BLE'` 混用 —— 那会让日志筛选静默失效。
/// 这里给出约定的取值，供筛选器与新增的日志调用点使用。
abstract final class LogTags {
  /// 蓝牙连接、扫描、写入。
  static const String ble = 'BLE';

  /// 安全层：夹紧、急停、会话超时、设备反向截断。
  static const String safety = 'SAFETY';

  /// 协议帧收发（10Hz，默认关闭）。
  static const String protocol = 'PROTOCOL';

  /// 大模型请求。
  static const String llm = 'LLM';

  /// 对话与工具调用。
  static const String chat = 'CHAT';

  /// 100ms 调度与性能。
  static const String perf = 'PERF';

  /// 界面层事件（演示模式切换等）。
  static const String ui = 'UI';

  /// 本地存储。
  static const String storage = 'STORAGE';

  /// 自动输出计划（按时间轴执行的动作编排）。
  ///
  /// 单独成标签而不是并在 [chat] 里：计划是**无人值守**执行的，
  /// 出问题时用户看到的是「设备自己做了一些事」，日志过滤到 PLAN
  /// 才能一眼看清「第几步、做了什么、成功没有」。
  static const String plan = 'PLAN';

  /// 全部约定标签。
  static const List<String> all = <String>[ble, safety, protocol, llm, chat, perf, ui, storage, plan];
}

/// 一条日志。
///
/// 不可变且实现了值相等 —— 它会被丢进 Riverpod 的 state，
/// 而 Riverpod 3.x 起所有 provider 都用 `==` 过滤通知（见 `01-架构规划.md` §2.1）。
@immutable
class LogEntry {
  const LogEntry({
    required this.at,
    required this.level,
    required this.tag,
    required this.message,
    this.detail,
  });

  final DateTime at;
  final LogLevel level;

  /// 来源标签，约定全大写短词：`BLE` / `SAFETY` / `PROTOCOL` / `LLM` / `CHAT`。
  ///
  /// 之所以用 `String` 而不是 `enum`：后续阶段（LLM 工具链路、波形引擎）
  /// 会引入新的标签，而它们分属不同 feature —— 枚举会把 `core/logging`
  /// 变成所有 feature 的公共依赖点，正是要避免的耦合。
  final String tag;

  final String message;

  /// 附加信息，通常是帧 HEX、目标值、异常对象等。仅在展开详情时展示。
  final Object? detail;

  /// `HH:mm:ss.SSS`。手写而不用 `intl`：`DateFormatter` 的构造很重，
  /// 而这条路径在 10Hz 的帧日志上会被高频调用。
  String get timeText {
    String two(int v) => v.toString().padLeft(2, '0');
    final h = two(at.hour);
    final m = two(at.minute);
    final s = two(at.second);
    final ms = at.millisecond.toString().padLeft(3, '0');
    return '$h:$m:$s.$ms';
  }

  /// 单行紧凑表示，供日志面板直接渲染。
  String get formatted {
    final head = '$timeText ${level.tag}/$tag';
    final tail = detail == null ? message : '$message | $detail';
    return '$head  $tail';
  }

  LogEntry copyWith({DateTime? at, LogLevel? level, String? tag, String? message, Object? detail}) => LogEntry(
        at: at ?? this.at,
        level: level ?? this.level,
        tag: tag ?? this.tag,
        message: message ?? this.message,
        detail: detail ?? this.detail,
      );

  @override
  bool operator ==(Object other) =>
      other is LogEntry &&
      other.at == at &&
      other.level == level &&
      other.tag == tag &&
      other.message == message &&
      other.detail == detail;

  @override
  int get hashCode => Object.hash(at, level, tag, message, detail);

  @override
  String toString() => 'LogEntry($formatted)';
}
