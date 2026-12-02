/// 全部路由路径常量。
///
/// 集中定义而不是在各处写字符串：深链（P6）与 `redirect` 守卫都依赖这些路径，
/// 散落的字面量会让「改一个路径」变成一次全局搜索。
abstract final class RoutePaths {
  /// 对话页（P4 落地）。
  static const String chat = '/chat';

  /// 设备页。
  static const String device = '/device';

  /// 设备扫描页。
  static const String deviceScan = '/device/scan';

  /// BLE 日志页。
  static const String deviceLog = '/device/log';

  /// 协议层自检页（P1 交付物，保留为可随时打开的诊断页）。
  static const String protocolSelfCheck = '/debug/protocol';

  /// 波形库（P3）。
  static const String waveformLibrary = '/waveform';

  /// 波形详情（P3）。`extra` 传 `WavePattern`。
  static const String waveformDetail = '/waveform/detail';

  /// 波形编辑（新建 / 修改）。`extra` 传要编辑的 `WavePattern`，为空即新建。
  static const String waveformEdit = '/waveform/edit';

  /// 新手配置向导（全屏，独立于底部导航）—— 三步配好大模型。
  static const String setupWizard = '/setup';

  // ---------------------------------------------------------------- 设置

  /// 设置首页（P4）。
  static const String settings = '/settings';

  /// 服务商列表。
  static const String providerList = '/settings/providers';

  /// 添加服务商（预置目录 + 手动填写）。
  static const String providerAdd = '/settings/providers/add';

  /// 编辑某个服务商。`?id=<providerId>`
  static const String providerEdit = '/settings/providers/edit';

  /// 某服务商下的模型列表。`?providerId=<id>`
  static const String modelList = '/settings/providers/models';

  /// 新建 / 编辑模型。`?providerId=<id>`，编辑时另加 `&modelId=<id>`
  static const String modelEdit = '/settings/providers/models/edit';

  /// 角色列表。
  static const String roleList = '/settings/roles';

  /// 编辑某个角色。`?id=<roleId>`
  static const String roleEdit = '/settings/roles/edit';

  /// 安全上限设置页。
  static const String safety = '/settings/safety';

  /// 关于页。
  static const String about = '/settings/about';
}

/// 路由名（用于 `context.goNamed`）。
///
/// 只给**需要传 `extra` 对象**或会被 `goNamed` 调用的路由起名；
/// 其余走 `RoutePaths` 常量 + `context.go` 即可 ——
/// 两套并存时，多起的名字只会让人犹豫该用哪个。
abstract final class RouteNames {
  static const String setupWizard = 'setupWizard';
  static const String device = 'device';
  static const String deviceScan = 'deviceScan';
  static const String deviceLog = 'deviceLog';
  static const String protocolSelfCheck = 'protocolSelfCheck';
  static const String waveformLibrary = 'waveformLibrary';
  static const String waveformDetail = 'waveformDetail';
  static const String waveformEdit = 'waveformEdit';
}
