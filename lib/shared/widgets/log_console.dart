import 'dart:async';

// `setEquals` 只在 foundation 里；`material.dart` 对 foundation 的 re-export
// 是一份显式白名单，不含集合比较函数。
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

import '../../core/logging/log_entry.dart';
import '../../core/theme/app_theme.dart';

/// 分级日志面板。复用点 3 处（BLE 日志、LLM 请求日志、性能面板）。
///
/// ## 为什么要 `initial` + `source` 两个来源
///
/// 只订阅流会丢掉**订阅之前**已经产生的日志 —— 用户往往是「出了问题才切到日志页」，
/// 而那时最有价值的几行（断线、软上限写入失败）早就产生了。因此：
/// - `initial`（通常是 `AppLogger.recent`）补齐历史；
/// - `source` 负责后续实时追加。
///
/// 两个来源都要按同一套过滤规则处理，否则「历史里能看到、实时看不到」。
///
/// ## 为什么内部保留**未过滤**缓冲
///
/// 用户切换筛选条件（例如从「全部」切到「只看 SAFETY」）时，如果内部只留了
/// 过滤后的结果，切换后那段历史就永久丢了 —— 用户会以为「刚才的断线日志没了」。
/// 因此内部留一份有界的原始缓冲，只对**展示**做过滤。
///
/// ## 外部清空日志后要换 key
///
/// 内部缓冲只在 `source` / `tags` / `minLevel` 变化时重新播种。若外部把
/// `AppLogger` 的缓冲清空了（例如日志页的「清空」按钮），`source` 还是同一个
/// stream 实例，本组件**不会**察觉 —— 界面会继续显示已经被清掉的记录。
/// 正确做法是在清空处给本组件换一个 `key`（见 `DeviceLogPage` 的 `_consoleEpoch`），
/// 强制重建并重新播种。
class LogConsole extends StatefulWidget {
  const LogConsole({
    super.key,
    required this.source,
    this.initial = const <LogEntry>[],
    this.tags = const <String>{},
    this.minLevel,
    this.maxLines = 300,
    this.autoScroll = true,
    this.header,
    this.emptyHint = '暂无日志',
  });

  /// 实时日志流（通常是 `AppLogger.entries`）。
  final Stream<LogEntry> source;

  /// 订阅前已产生的日志，通常传 `AppLogger.recent`。
  final List<LogEntry> initial;

  /// 只显示这些标签；空集合表示不限。
  ///
  /// ⚠️ 必须是**不可变快照**。持有同一个 `Set` 原地增删，本组件无法察觉变化
  /// （两边引用相同，语义比较也相等），过滤会静默失效。
  final Set<String> tags;

  /// 只显示不低于该级别的日志；null 表示不限。
  final LogLevel? minLevel;

  /// 最多渲染的行数（滚动窗口），超出丢弃最旧。
  final int maxLines;

  final bool autoScroll;

  /// 顶部固定区域（筛选条、统计、清空按钮）。
  final Widget? header;

  final String emptyHint;

  @override
  State<LogConsole> createState() => _LogConsoleState();
}

class _LogConsoleState extends State<LogConsole> {
  /// 未过滤的原始缓冲（最旧在前），有界。
  final List<LogEntry> _all = <LogEntry>[];

  /// 展示用（最旧在前），已按当前筛选条件过滤。
  final List<LogEntry> _visible = <LogEntry>[];

  final ScrollController _scrollController = ScrollController();
  StreamSubscription<LogEntry>? _subscription;

  @override
  void initState() {
    super.initState();
    _seed();
    _subscription = widget.source.listen(_onEntry);
  }

  @override
  void didUpdateWidget(covariant LogConsole oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.source != widget.source) {
      _subscription?.cancel();
      _subscription = widget.source.listen(_onEntry);
    }
    // 用 `setEquals` 而不是 `oldWidget.tags != widget.tags`：`Set` 没有覆写 `==`，
    // 那个写法实际是在比**引用**。真正会踩的坑是调用方持有同一个 `Set` 并原地
    // `add`/`remove` —— 两边引用相同，比较结果永远是「没变」，过滤就再也不生效了
    // （表现是「点了标签筛选，列表没反应」）。
    // 语义比较 + 调用方传快照（见 `DeviceLogPage` 传 `Set.unmodifiable`）两头都要做。
    if (!setEquals(oldWidget.tags, widget.tags) || oldWidget.minLevel != widget.minLevel) {
      _recomputeVisible();
    }
  }

  @override
  void dispose() {
    _subscription?.cancel();
    _scrollController.dispose();
    super.dispose();
  }

  void _seed() {
    _all.clear();
    // `recent` 是最新在前；内部统一转成最旧在前，便于按到达顺序渲染。
    for (final entry in widget.initial.reversed) {
      _all.add(entry);
    }
    _trim();
    _recomputeVisible();
  }

  void _onEntry(LogEntry entry) {
    _all.add(entry);
    _trim();
    if (!_matches(entry)) return;
    _visible.add(entry);
    if (_visible.length > widget.maxLines) {
      _visible.removeRange(0, _visible.length - widget.maxLines);
    }
    if (!mounted) return;
    setState(() {});
    _scheduleAutoScroll();
  }

  void _trim() {
    // 未过滤缓冲留 2 倍余量：切换筛选时还能捞出刚被挤掉的那一段。
    final limit = widget.maxLines * 2;
    if (_all.length > limit) {
      _all.removeRange(0, _all.length - limit);
    }
  }

  void _recomputeVisible() {
    _visible
      ..clear()
      ..addAll(_all.where(_matches));
    if (_visible.length > widget.maxLines) {
      _visible.removeRange(0, _visible.length - widget.maxLines);
    }
    if (mounted) setState(() {});
    _scheduleAutoScroll();
  }

  bool _matches(LogEntry entry) {
    if (widget.tags.isNotEmpty && !widget.tags.contains(entry.tag)) return false;
    final min = widget.minLevel;
    if (min != null && !entry.level.isAtLeast(min)) return false;
    return true;
  }

  void _scheduleAutoScroll() {
    if (!widget.autoScroll) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollController.hasClients) return;
      _scrollController.jumpTo(_scrollController.position.maxScrollExtent);
    });
  }

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        ?widget.header,
        Expanded(
          child: _visible.isEmpty
              ? Center(
                  child: Text(
                    widget.emptyHint,
                    style: const TextStyle(fontSize: 12, color: AppColors.neutral),
                  ),
                )
              : Scrollbar(
                  controller: _scrollController,
                  child: ListView.builder(
                    controller: _scrollController,
                    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
                    itemCount: _visible.length,
                    itemBuilder: (context, index) => _LogLine(entry: _visible[index]),
                  ),
                ),
        ),
      ],
    );
  }
}

class _LogLine extends StatelessWidget {
  const _LogLine({required this.entry});

  final LogEntry entry;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 2),
      // 用 `Text.rich` 而不是裸 `RichText`：
      // 1. `RichText` 是 layout 层原语，不参与 `DefaultTextStyle` 继承，也没有语义；
      // 2. 裸 `RichText` 在 widget 测试里默认**不被** `find.text*` 匹配
      //    （finder 只看 `Text`/`EditableText`，而 `Text.rich` 生成的正是 `Text`），
      //    日志内容会变成「测不到的东西」。
      child: Text.rich(
        TextSpan(
          style: const TextStyle(fontSize: 11, height: 1.5, fontFamily: AppColors.mono, color: AppColors.textPrimary),
          children: [
            TextSpan(text: '${entry.timeText} ', style: const TextStyle(color: AppColors.textMuted)),
            TextSpan(
              text: '${entry.level.tag} ',
              style: TextStyle(color: _levelColor(entry.level), fontWeight: FontWeight.w700),
            ),
            TextSpan(text: '${entry.tag.padRight(8)} ', style: const TextStyle(color: AppColors.freq)),
            TextSpan(text: entry.message),
            if (entry.detail != null)
              TextSpan(text: '  ${entry.detail}', style: const TextStyle(color: AppColors.textMuted)),
          ],
        ),
      ),
    );
  }

  Color _levelColor(LogLevel level) => switch (level) {
        LogLevel.debug => AppColors.textMuted,
        LogLevel.info => AppColors.info,
        LogLevel.warn => AppColors.warn,
        LogLevel.error => AppColors.danger,
      };
}
