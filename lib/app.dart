import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme/app_theme.dart';
import 'providers/output_notification_sync.dart';
import 'routes/app_router.dart';

/// 应用根组件。
///
/// `MaterialApp.router` + GoRouter（路由在 provider 里，便于测试注入）。
/// 本地化（`flutter_localizations` + `intl`）留到 P6：本期内置文案全是中文，
/// 提前接入只会增加 `l10n.yaml` 与代码生成步骤，收益为零。
class DglabApp extends ConsumerWidget {
  const DglabApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // 保活：连接期间把输出状态同步到 Android 常驻通知，并借前台服务
    // 让进程在后台/锁屏时不被回收（否则锁屏几分钟输出就断了）。
    // 放在根组件 watch 一次即可 —— 它没有界面，只依赖状态变化。
    ref.watch(outputNotificationSyncProvider);

    return MaterialApp.router(
      title: 'AOWU',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      routerConfig: ref.watch(goRouterProvider),
    );
  }
}
