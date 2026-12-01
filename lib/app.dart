import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'core/theme/app_theme.dart';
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
    return MaterialApp.router(
      title: 'AOWU',
      debugShowCheckedModeBanner: false,
      theme: AppTheme.dark,
      routerConfig: ref.watch(goRouterProvider),
    );
  }
}
