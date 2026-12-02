import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../core/protocol/waveform_models.dart';
import '../features/chat/presentation/chat_page.dart';
import '../features/device/presentation/device_log_page.dart';
import '../features/device/presentation/device_page.dart';
import '../features/device/presentation/device_scan_page.dart';
import '../features/settings/presentation/about_page.dart';
import '../features/settings/presentation/model_edit_page.dart';
import '../features/settings/presentation/model_list_page.dart';
import '../features/settings/presentation/preset_picker_page.dart';
import '../features/settings/presentation/provider_edit_page.dart';
import '../features/settings/presentation/provider_list_page.dart';
import '../features/settings/presentation/role_edit_page.dart';
import '../features/settings/presentation/role_list_page.dart';
import '../features/settings/presentation/safety_page.dart';
import '../features/settings/presentation/settings_page.dart';
import '../features/settings/presentation/setup_wizard_page.dart';
import '../features/waveform/presentation/waveform_detail_page.dart';
import '../features/waveform/presentation/waveform_editor_page.dart';
import '../features/waveform/presentation/waveform_library_page.dart';
import '../shared/diagnostics/protocol_self_check_page.dart';
import '../shared/widgets/empty_state.dart';
import 'route_paths.dart';

/// GoRouter 配置。
///
/// ## 底部导航（P4 起）
///
/// 四个 tab（对话 / 设备 / 波形 / 设置）走 `StatefulShellRoute.indexedStack`：
/// 每个 branch 一个独立的 `Navigator`，**切 tab 时各 tab 的导航栈原地保留**
/// （设备页里进过的扫描页，切走再切回来还在）。P2/P3 时代的平铺路由全部
/// 原样搬进对应 branch，路径不变 —— 深链与既有 `context.go` 调用不受影响。
///
/// ## 设置子路由的传参约定
///
/// 列表 → 编辑全部用 `queryParameters` 传 id（`?id=` / `?providerId=`），
/// **不用 `extra`**：设置页不需要传整对象（仓储随查随取），而 `extra`
/// 会在「深链 / 应用被杀后恢复」时丢失。
///
/// ## 深链与守卫
///
/// 本期没有需要登录态的路由，因此暂时不挂 `redirect`。
/// 协议自检页保持在 shell 之外（诊断页全屏使用，不需要底部导航）。
final goRouterProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    // P4 真机验收的主战场是对话页；设备连接在相邻 tab，一键可达。
    initialLocation: RoutePaths.chat,
    routes: <RouteBase>[
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) =>
            _AppShell(navigationShell: navigationShell),
        branches: <StatefulShellBranch>[
          // ------------------------------------------------------ 对话
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: RoutePaths.chat,
                builder: (context, state) => const ChatPage(),
              ),
            ],
          ),
          // ------------------------------------------------------ 设备
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: RoutePaths.device,
                name: RouteNames.device,
                builder: (context, state) => const DevicePage(),
                routes: <RouteBase>[
                  GoRoute(
                    path: 'scan',
                    name: RouteNames.deviceScan,
                    builder: (context, state) => const DeviceScanPage(),
                  ),
                  GoRoute(
                    path: 'log',
                    name: RouteNames.deviceLog,
                    builder: (context, state) => const DeviceLogPage(),
                  ),
                ],
              ),
            ],
          ),
          // ------------------------------------------------------ 波形
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: RoutePaths.waveformLibrary,
                name: RouteNames.waveformLibrary,
                builder: (context, state) => const WaveformLibraryPage(),
                routes: <RouteBase>[
                  GoRoute(
                    path: 'edit',
                    name: RouteNames.waveformEdit,
                    builder: (context, state) {
                      // `extra` 为空 = 新建；传 WavePattern = 编辑它（保存时沿用其 id）。
                      final extra = state.extra;
                      return WaveformEditorPage(
                        pattern: extra is WavePattern ? extra : null,
                      );
                    },
                  ),
                  GoRoute(
                    path: 'detail',
                    name: RouteNames.waveformDetail,
                    builder: (context, state) {
                      // 列表页通过 `extra` 直接传对象（无需查库、也不会因为
                      // 查不到而白屏）；深链场景退化为按 `?id=` 解析。
                      final extra = state.extra;
                      return WaveformDetailPage(
                        pattern: extra is WavePattern ? extra : null,
                        patternId: state.uri.queryParameters['id'],
                      );
                    },
                  ),
                ],
              ),
            ],
          ),
          // ------------------------------------------------------ 设置
          StatefulShellBranch(
            routes: <RouteBase>[
              GoRoute(
                path: RoutePaths.settings,
                builder: (context, state) => const SettingsPage(),
                routes: <RouteBase>[
                  GoRoute(
                    path: 'providers',
                    builder: (context, state) => const ProviderListPage(),
                    routes: <RouteBase>[
                      GoRoute(
                        path: 'add',
                        builder: (context, state) => const PresetPickerPage(),
                      ),
                      GoRoute(
                        path: 'edit',
                        // 深链缺参时传 ''：页面按「找不到该服务商」的空态处理，
                        // 比在这里抛异常或白屏都更接近用户预期。
                        builder: (context, state) => ProviderEditPage(
                          providerId: state.uri.queryParameters['id'] ?? '',
                        ),
                      ),
                      GoRoute(
                        path: 'models',
                        builder: (context, state) => ModelListPage(
                          providerId: state.uri.queryParameters['providerId'] ?? '',
                        ),
                        routes: <RouteBase>[
                          GoRoute(
                            path: 'edit',
                            builder: (context, state) => ModelEditPage(
                              providerId:
                                  state.uri.queryParameters['providerId'] ?? '',
                              modelId: state.uri.queryParameters['modelId'],
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  GoRoute(
                    path: 'roles',
                    builder: (context, state) => const RoleListPage(),
                    routes: <RouteBase>[
                      GoRoute(
                        path: 'edit',
                        // 同上：深链缺参 → '' → 页面空态。
                        builder: (context, state) => RoleEditPage(
                          roleId: state.uri.queryParameters['id'] ?? '',
                        ),
                      ),
                    ],
                  ),
                  GoRoute(
                    path: 'safety',
                    builder: (context, state) => const SafetyPage(),
                  ),
                  GoRoute(
                    path: 'about',
                    builder: (context, state) => const AboutPage(),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
      GoRoute(
        path: RoutePaths.protocolSelfCheck,
        name: RouteNames.protocolSelfCheck,
        builder: (context, state) => const ProtocolSelfCheckPage(),
      ),
      // 配置向导在 shell 之外：它是「一次性任务流程」，不该被底部导航
      // 打断，也不该在切 tab 时残留在某个 branch 的导航栈里。
      GoRoute(
        path: RoutePaths.setupWizard,
        name: RouteNames.setupWizard,
        builder: (context, state) => const SetupWizardPage(),
      ),
    ],
    errorBuilder: (context, state) => Scaffold(
      appBar: AppBar(title: const Text('页面不存在')),
      body: EmptyState(
        icon: Icons.explore_off_outlined,
        title: '找不到这个页面',
        description: state.uri.toString(),
        actionLabel: '回到设备页',
        onAction: () => context.go(RoutePaths.device),
      ),
    ),
  );
  ref.onDispose(router.dispose);
  return router;
}, retry: (_, _) => null);

/// 底部导航壳。
///
/// `goBranch(i, initialLocation: i == currentIndex)`：再次点击**当前** tab
/// 会把该 branch 弹回根页面（Material / 系统应用的通用习惯），
/// 点击其它 tab 只做切换、不动对方的栈。
class _AppShell extends StatelessWidget {
  const _AppShell({required this.navigationShell});

  final StatefulNavigationShell navigationShell;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: navigationShell,
      bottomNavigationBar: NavigationBar(
        selectedIndex: navigationShell.currentIndex,
        onDestinationSelected: (index) => navigationShell.goBranch(
          index,
          initialLocation: index == navigationShell.currentIndex,
        ),
        destinations: const <Widget>[
          NavigationDestination(
            icon: Icon(Icons.forum_outlined),
            selectedIcon: Icon(Icons.forum),
            label: '对话',
          ),
          NavigationDestination(
            icon: Icon(Icons.bluetooth_searching),
            selectedIcon: Icon(Icons.bluetooth),
            label: '设备',
          ),
          NavigationDestination(
            icon: Icon(Icons.graphic_eq_outlined),
            selectedIcon: Icon(Icons.graphic_eq),
            label: '波形',
          ),
          NavigationDestination(
            icon: Icon(Icons.settings_outlined),
            selectedIcon: Icon(Icons.settings),
            label: '设置',
          ),
        ],
      ),
    );
  }
}
