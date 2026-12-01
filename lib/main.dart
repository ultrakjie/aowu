import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app.dart';
import 'core/logging/log_entry.dart';
import 'features/chat/providers/chat_providers.dart' show activeSessionIdProvider;
import 'providers/app_providers.dart';
import 'providers/llm_providers.dart';

/// 应用入口。
///
/// ## 为什么是 `ProviderContainer` + `UncontrolledProviderScope`
///
/// 同步派生 provider（`activeModelProvider` / `activeRoleProvider` 等）读
/// 异步上游的 `.value` —— 首帧前不把落盘数据读进内存的话，
/// 「加载中」会被表达成「未配置」，界面先闪一帧错误空态（详见
/// `llmConfigBootstrapProvider` 的文档）。所以启动顺序必须是：
///
/// 1. 建容器；
/// 2. await 各项引导（内置角色导入、安全配置恢复、LLM 配置与选中项读回）；
/// 3. `runApp` 挂上**同一个**容器。
///
/// ## 每一步失败都是「降级」而不是「拦截」
///
/// 引导里任何一个 Future 异常都不该挡住启动 —— 没有角色列表 / 没有历史
/// 会话的应用仍然可用，比白屏强。各 provider 内部已把异常收敛为日志
/// （`retry: (_, _) => null` 关掉自动重试），这里再用 try/catch 兜底一次。
Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  final container = ProviderContainer();
  Future<void> warmup(Future<void> Function() step) async {
    try {
      await step();
    } catch (error) {
      container.read(appLoggerProvider).warn(
            LogTags.ui,
            '启动引导失败（已降级继续）：$error',
          );
    }
  }

  await warmup(() => container.read(appBootstrapProvider.future));
  await warmup(() => container.read(llmConfigBootstrapProvider.future));
  await warmup(
    () => container.read(activeModelIdProvider.notifier).ensureLoaded(),
  );
  await warmup(
    () => container.read(activeRoleIdProvider.notifier).ensureLoaded(),
  );
  await warmup(
    () => container.read(activeSessionIdProvider.notifier).ensureLoaded(),
  );

  runApp(
    UncontrolledProviderScope(
      container: container,
      child: const DglabApp(),
    ),
  );
}
