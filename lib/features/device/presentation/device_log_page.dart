import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/logging/log_entry.dart';
import '../../../core/theme/app_theme.dart';
import '../../../providers/app_providers.dart';
import '../../../shared/widgets/app_scaffold.dart';
import '../../../shared/widgets/log_console.dart';

/// 完整 BLE 日志页。
///
/// ## 筛选条件做在页面而不是面板里
///
/// `LogConsole` 是纯展示组件（它只负责「按给定的过滤条件渲染 + 自动滚动」），
/// 筛选状态由页面持有。这样同一份面板既能嵌入设备页（无筛选、只看尾部），
/// 也能撑满日志页（带筛选），不必给面板加一堆只在某个场景下用到的开关。
class DeviceLogPage extends ConsumerStatefulWidget {
  const DeviceLogPage({super.key});

  @override
  ConsumerState<DeviceLogPage> createState() => _DeviceLogPageState();
}

class _DeviceLogPageState extends ConsumerState<DeviceLogPage> {
  /// 空集合 = 全部标签。
  final Set<String> _tags = <String>{};

  LogLevel? _minLevel;
  bool _autoScroll = true;

  /// 「清空」次数，用作 [LogConsole] 的 key。
  ///
  /// `LogConsole` 内部有一份自己的缓冲（`_all`，它刻意保留未过滤的原始记录），
  /// 只在**来源变化**时重新播种；而清空日志并没有换掉 `logger.entries` 这个
  /// stream 实例，所以仅靠 `setState` 是不够的 —— 界面会继续显示已经被清掉的记录。
  /// 换 key 强制重建面板，等于明确告诉它「历史被外部重置了」。
  int _consoleEpoch = 0;

  @override
  Widget build(BuildContext context) {
    final logger = ref.watch(appLoggerProvider);
    // 用「约定标签」与「缓冲里实际出现过的标签」的并集：
    // 只看前者会漏掉将来新增的标签，只看后者会让未出现过的筛选器突然消失。
    final available = <String>{...LogTags.all, ...logger.tags}.toList();

    return AppScaffold(
      title: 'BLE 日志',
      actions: <Widget>[
        IconButton(
          tooltip: '清空',
          icon: const Icon(Icons.delete_outline, size: 20),
          onPressed: () {
            logger.clear();
            setState(() => _consoleEpoch++);
          },
        ),
      ],
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            padding: const EdgeInsets.fromLTRB(12, 8, 12, 4),
            color: AppColors.surface,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  height: 34,
                  child: ListView(
                    scrollDirection: Axis.horizontal,
                    children: [
                      _FilterChip(
                        label: '全部',
                        selected: _tags.isEmpty,
                        onTap: () => setState(_tags.clear),
                      ),
                      for (final tag in available)
                        _FilterChip(
                          label: tag,
                          selected: _tags.contains(tag),
                          onTap: () => setState(() {
                            if (!_tags.remove(tag)) _tags.add(tag);
                          }),
                        ),
                    ],
                  ),
                ),
                const SizedBox(height: 6),
                Row(
                  children: [
                    const Text('级别 ≥', style: TextStyle(fontSize: 11, color: AppColors.neutral)),
                    const SizedBox(width: 8),
                    DropdownButton<LogLevel?>(
                      value: _minLevel,
                      isDense: true,
                      underline: const SizedBox.shrink(),
                      style: const TextStyle(fontSize: 12),
                      items: <DropdownMenuItem<LogLevel?>>[
                        const DropdownMenuItem<LogLevel?>(value: null, child: Text('全部')),
                        for (final level in LogLevel.values)
                          DropdownMenuItem<LogLevel?>(value: level, child: Text(level.label)),
                      ],
                      onChanged: (value) => setState(() => _minLevel = value),
                    ),
                    const Spacer(),
                    const Text('自动滚动', style: TextStyle(fontSize: 11, color: AppColors.neutral)),
                    Switch(
                      value: _autoScroll,
                      onChanged: (on) => setState(() => _autoScroll = on),
                    ),
                  ],
                ),
                Text(
                  '缓冲 ${logger.length}/${logger.capacity} 条'
                  '${logger.droppedCount > 0 ? '（已丢弃最旧 ${logger.droppedCount} 条）' : ''}',
                  style: const TextStyle(fontSize: 11, color: AppColors.neutral),
                ),
              ],
            ),
          ),
          const Divider(height: 1),
          Expanded(
            child: LogConsole(
              key: ValueKey<int>(_consoleEpoch),
              source: logger.entries,
              initial: logger.recent,
              // `_tags` 是可变字段（点击筛选时原地增删），这里必须传一份快照：
              // `LogConsole` 靠「新旧 tags 不相等」来决定是否重新过滤，
              // 传同一个实例的话它永远认为筛选条件没变。
              tags: Set<String>.unmodifiable(_tags),
              minLevel: _minLevel,
              maxLines: logger.capacity,
              autoScroll: _autoScroll,
              emptyHint: '当前筛选条件下没有日志',
            ),
          ),
        ],
      ),
    );
  }
}

class _FilterChip extends StatelessWidget {
  const _FilterChip({required this.label, required this.selected, required this.onTap});

  final String label;
  final bool selected;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.only(right: 6),
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(14),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? AppColors.infoFill : AppColors.surfaceAlt,
            borderRadius: BorderRadius.circular(14),
            border: Border.all(
              color: selected ? AppColors.info.withValues(alpha: 0.5) : AppColors.border,
            ),
          ),
          child: Text(
            label,
            style: TextStyle(
              fontSize: 11,
              color: selected ? AppColors.info : AppColors.neutral,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w400,
            ),
          ),
        ),
      ),
    );
  }
}
