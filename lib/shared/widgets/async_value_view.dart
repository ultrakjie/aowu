import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../core/error/app_failure.dart';
import '../widgets/empty_state.dart';

/// `AsyncValue` 三态渲染。复用点 6 处（模型列表、角色列表、波形库、会话列表、
/// 扫描结果、服务商列表）。
///
/// ## 为什么必须统一
///
/// `AsyncValue` 有三个以上状态（loading / data / error，加上 `isLoading` 与
/// `hasValue` 的组合），各页面手写 `when` 的后果是：有的页面在「刷新中但已有旧数据」
/// 时显示全屏转圈（把已有内容闪掉），有的在「有数据但出错」时什么都不显示。
/// 统一到一处之后，[data] 分支在**已有值**时始终优先于 loading —— 这是刻意的：
/// 列表刷新时保留旧内容是更好的体验，也避免设备页的强度读数在每次 B1 时闪一下。
class AsyncValueView<T> extends StatelessWidget {
  const AsyncValueView({
    super.key,
    required this.value,
    required this.data,
    this.loading,
    this.empty,
    this.isEmpty,
    this.onRetry,
  });

  final AsyncValue<T> value;

  /// 有值时的渲染。**已有值时即使正在刷新也走这里。**
  final Widget Function(T value) data;

  /// 首次加载（无任何值）时的渲染；为 null 时用居中转圈。
  final Widget? loading;

  /// 值为「空」时的渲染。
  final Widget? empty;

  /// 判定为空的谓词。
  final bool Function(T value)? isEmpty;

  final VoidCallback? onRetry;

  @override
  Widget build(BuildContext context) {
    return value.when(
      skipLoadingOnRefresh: true,
      skipLoadingOnReload: true,
      data: (v) {
        final isBlank = isEmpty?.call(v) ?? false;
        if (isBlank && empty != null) return empty!;
        return data(v);
      },
      loading: () => loading ?? const Center(child: Padding(padding: EdgeInsets.all(24), child: CircularProgressIndicator())),
      error: (error, stackTrace) => EmptyState(
        icon: Icons.error_outline,
        title: _messageOf(error),
        description: '请检查配置后重试；持续失败可在日志面板查看详情。',
        actionLabel: onRetry == null ? null : '重试',
        onAction: onRetry,
      ),
    );
  }

  String _messageOf(Object error) {
    // `AppFailure.message` 已经是面向用户的中文描述；其余异常直接 toString，
    // 至少比「发生未知错误」更有助于定位。
    //
    // 刻意**不做** dynamic 取 `.message`：对 `String` / `TypeError` 这类异常，
    // 那条路径会在渲染错误界面时再抛一次 `NoSuchMethodError` ——
    // 于是「显示错误」这件事本身成了新的错误。
    if (error is AppFailure) return error.message;
    return error.toString();
  }
}
