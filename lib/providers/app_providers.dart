import 'dart:async';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/ble/ble_connection_manager.dart';
import '../core/ble/ble_constants.dart';
import '../core/ble/ble_transport.dart';
import '../core/ble/fake_ble_transport.dart';
import '../core/ble/fbp_ble_transport.dart';
import '../core/ble/safety_config.dart';
import '../core/ble/safety_guard.dart';
import '../core/ble/strength_handshake.dart';
import '../core/error/result.dart';
import '../core/llm/llm_client.dart';
import '../core/logging/app_logger.dart';
import '../core/logging/log_entry.dart';
import '../core/protocol/coyote_frame_codec.dart';
import '../core/protocol/waveform_models.dart';
import '../core/storage/json_file_store.dart';
import '../core/storage/prefs_store.dart';
import '../core/storage/secure_store.dart';
import '../features/chat/data/chat_session_repository.dart';
import '../features/device/data/device_repository.dart';
import '../features/settings/data/model_repository.dart';
import '../features/settings/data/provider_repository.dart';
import '../features/settings/data/role_repository.dart';
import '../features/waveform/providers/waveform_providers.dart';

/// app 级 wiring：**跨 feature 共享、且不属于任何单个 feature** 的单例。
///
/// ## 为什么需要这一层（而不是塞进某个 feature）
///
/// `SafetyConfig` / `SafetyGuard` / `AppLogger` / `BleTransport` 都会被**多个 feature**
/// 用到：设备页要改上限、AI 工具层要按上限夹紧、设置页（P4）要编辑上限、
/// 聊天页要显示连接徽标。若把它们放进 `features/device/providers`，
/// 那么 `features/settings` 就得 import `features/device` —— 直接违反架构红线 1。
///
/// 因此这里是一个**与 feature 平级的 wiring 层**：它只依赖 `core/`，
/// 不依赖任何 `features/`。feature 反过来依赖它是允许的（依赖只能自上而下）。
///
/// ## 三条 Riverpod 3.x 硬约束在这里的落点
///
/// 1. **必须是 keepAlive（非 autoDispose）**：`BleConnectionManager` 的 100ms 帧循环
///    不能因为「用户切走了设备页」而消失。默认 `isAutoDispose == false`，
///    这里全部显式依赖默认值，并且**不给任何页面独占监听的机会**。
/// 2. **禁用自动重试**：`retry: (_, _) => null`。3.x 默认会对失败的 provider
///    做指数退避重试，对 BLE 写入意味着「不可控时机地向设备重复发送」。
///    更根本的一层是这些 provider 内部不 throw，只用 `Result` 收敛失败。
/// 3. **值对象实现 `==`**：3.x 所有 provider 用 `==` 过滤通知，
///    `SafetyConfig` 已实现值相等，因此「配置没变」不会触发任何重建。

/// 全局日志单例。
///
/// BLE、安全层、协议层三处都要记日志，因此放在 app 级。
final appLoggerProvider = Provider<AppLogger>((ref) {
  final logger = AppLogger();
  ref.onDispose(() => unawaited(logger.dispose()));
  return logger;
});

/// 安全配置的可写控制器。
///
/// 每次写入都过一遍 `sanitized()`：让「非法配置」在类型层面就无法被构造出来，
/// 比在每个使用点各写一次 `clamp` 更可靠（见 `docs/02-...` §10）。
///
/// ## 持久化
///
/// 读写都走 [PrefsStore]（`app.safetyConfig` 存 JSON Map）。
/// **`build()` 仍然同步返回默认值**（改成 AsyncNotifier 会迫使全部 9 处
/// `watch(safetyConfigProvider)` 跟着变异步，代价不成比例）——
/// 「上一次的配置」由 [ensureLoaded] 在启动期（`appBootstrapProvider`）读回，
/// 入口在首帧前 await 它，之后状态里就只会是持久化的真值。
class SafetyConfigController extends Notifier<SafetyConfig> {
  static const String _storageKey = 'app.safetyConfig';

  @override
  SafetyConfig build() => const SafetyConfig();

  /// 启动期把上一次保存的配置读回内存。
  ///
  /// 幂等：读到的值与当前相等（含首次启动没存过 → null → 默认）就不动状态。
  Future<void> ensureLoaded() async {
    final json = await ref.read(prefsStoreProvider).readJsonMap(_storageKey);
    if (json == null) return;

    var restored = SafetyConfig.fromJson(json);

    // 迁移（2026-11-28）：旧版把「单次最长输出」默认成 10 分钟并写进了 prefs。
    // 只改代码里的默认值对已安装用户完全无效 —— 他们读到的是存下来的 10 分钟，
    // 表现为「更新了还是只有十分钟」。这里识别「旧版 schema + 恰好等于旧默认」
    // 并抬到新的 60 分钟；用户主动改过的其他值（5 分钟、30 分钟）不动。
    final legacySchema = json['schemaVersion'] == null;
    if (legacySchema && restored.maxSessionTotalDuration == const Duration(minutes: 10)) {
      restored = restored.copyWith(
        maxSessionTotalDuration: SafetyConfig.defaultMaxSessionTotalDuration,
      );
    }

    if (restored != state) state = restored;
    // 迁移后立即回写（带 schemaVersion），避免每次启动都重判一次。
    if (legacySchema) unawaited(_persist());
  }

  Future<void> _persist() async {
    final result = await ref
        .read(prefsStoreProvider)
        .writeJsonMap(_storageKey, state.toJson());
    // 写失败只记日志：内存态已经是新值，回落反而会造成「UI 显示 A、下次启动变 B」
    // 的不一致。prefs 损坏由 fromJson 的逐字段兜底承接。
    result.fold(
      (failure) => ref.read(appLoggerProvider).warn(
            LogTags.storage,
            '安全配置保存失败：${failure.message}',
          ),
      (_) {},
    );
  }

  /// 整体替换（设置页保存）。
  void replace(SafetyConfig next) {
    final sanitized = next.sanitized();
    if (sanitized == state) return;
    final lowered = sanitized.strictestMax < state.strictestMax;
    state = sanitized;
    unawaited(_persist());
    ref.read(appLoggerProvider).info(
          'SAFETY',
          '上限改为 A=${sanitized.hardMaxStrengthA} / B=${sanitized.hardMaxStrengthB}'
          '${lowered ? '（已调低，强度将在 ≤200ms 内收敛）' : ''}',
        );
  }

  /// 改单通道上限。越界值会被 [SafetyConfig.sanitizeCap] 回落到默认值而不是夹到边界。
  void setMaxFor(ChannelId channel, int value) => replace(state.withMaxFor(channel, value));

  void setMaxRamp(int per100ms) => replace(state.copyWith(maxRampPer100ms: per100ms));

  void setSessionDuration(Duration duration) => replace(state.copyWith(maxSessionDuration: duration));

  /// 改单次连续输出的总时长天花板。
  ///
  /// 同时把租约（[SafetyConfig.maxSessionDuration]）一并不动 —— 两者独立：
  /// 租约是「AI 多久不表态就停」，天花板是「一次最多输出多久」。
  void setSessionTotalDuration(Duration duration) =>
      replace(state.copyWith(maxSessionTotalDuration: duration));

  void setAiPolicy(AiStrengthPolicy policy) => replace(state.copyWith(aiPolicy: policy));

  void resetToDefaults() => replace(const SafetyConfig());
}

/// 安全配置。
///
/// `retry: (_, _) => null` —— 见文件头第 2 条。
final safetyConfigProvider = NotifierProvider<SafetyConfigController, SafetyConfig>(
  SafetyConfigController.new,
  retry: (_, _) => null,
);

/// 安全层单例。
///
/// **全局唯一**：它同时持有急停状态、软上限记录与节流后的事件环形缓冲。
/// 造出第二个实例的后果是「在 A 实例上按急停，B 实例照常放行」。
final safetyGuardProvider = Provider<SafetyGuard>((ref) {
  final guard = SafetyGuard(config: ref.read(safetyConfigProvider), logger: ref.read(appLoggerProvider));

  // 用 listen 而不是 watch：watch 会在配置变化时**重建 guard**，
  // 而 guard 持有急停位与计数器，重建等于把急停悄悄解除。
  ref.listen<SafetyConfig>(
    safetyConfigProvider,
    (_, next) => guard.updateConfig(next),
  );
  return guard;
}, retry: (_, _) => null);

/// 演示模式：用 `FakeBleTransport` 代替真机传输层。
///
/// 没有设备时也能把「扫描 → 连接 → 手动调强度 → 日志」整条 UI 链路跑通，
/// 因此它是设备页开发期间的默认调试手段。
///
/// 开关**持久化**：这个状态直接决定「连的是真设备还是假设备」，
/// 若重启后悄悄回到真机模式，用户会以为设备坏了（反之亦然）。
class DemoModeController extends Notifier<bool> {
  static const String prefsKey = 'app.demoMode';

  bool _loaded = false;

  @override
  bool build() => false;

  /// 从本地读入一次（幂等），由入口组件显式调用。
  ///
  /// 与 [BfConfigController.ensureLoaded] 同一个理由：`build()` 必须同步返回，
  /// 在 `build()` 里发起异步加载会让「首次连接用的是真机还是假设备」
  /// 取决于加载是否已完成 —— 那种偶发错误最难查。
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final saved = await ref.read(prefsStoreProvider).getBool(prefsKey);
    if (saved != null && saved != state) state = saved;
  }

  void toggle() => set(!state);

  void set(bool on) {
    if (on == state) return;
    state = on;

    final prefs = ref.read(prefsStoreProvider);
    final logger = ref.read(appLoggerProvider);
    logger.warn(LogTags.ble, '演示模式已${on ? '开启（使用假设备）' : '关闭'}');

    unawaited(
      prefs.setBool(prefsKey, on).then((result) {
        if (result.isErr) {
          logger.warn(LogTags.ui, '演示模式开关保存失败，下次启动会回到默认（关）');
        }
      }),
    );
  }
}

final demoModeProvider = NotifierProvider<DemoModeController, bool>(DemoModeController.new);

/// 蓝牙传输层。
///
/// 真机用 `FbpBleTransport`（唯一 import `flutter_blue_plus` 的文件），
/// 演示模式用 `FakeBleTransport`。测试通过 `overrideWithValue` 注入自己的 Fake。
///
/// 真机传输层带上 `AppLogger`：服务/特征定位结果只在真机上有意义，
/// 而它恰好是「连不上」时唯一能自证的证据（命中了哪个服务、设备到底暴露了什么）。
final bleTransportProvider = Provider<BleTransport>((ref) {
  if (ref.watch(demoModeProvider)) {
    final fake = FakeBleTransport();
    ref.onDispose(() => unawaited(fake.dispose()));
    return fake;
  }
  return FbpBleTransport(logger: ref.read(appLoggerProvider));
});

// ---------------------------------------------------------------- 设备侧配置

/// 设备相关的本地持久化。
///
/// ## 组合根（composition root）的特权
///
/// 这是本层**唯一**允许依赖 `features/*` 具体实现的理由：装配单例时必须知道
/// 「用哪个实现」。这属于组合根职责，不是「feature 依赖 feature」——
/// `features/device/data/device_repository.dart` 本身只依赖 `core/`，
/// 它并不知道自己被谁装配。红线 1 仍然成立：**feature 之间依然禁止互相 import**。
final deviceRepositoryProvider = Provider<DeviceRepository>((ref) => DeviceRepository());

/// 用户配置的 BF（软上限 + 平衡参数）。
///
/// 放在 app 级而不是设备页局部：`BleConnectionManager` 在**每次连接**时都要读它
/// 来重写软上限（设备不记忆，协议也无读取指令），而这个时机与「用户是否打开了
/// 设备页」无关 —— 后台自动重连同样要写对的值。
class BfConfigController extends Notifier<BFConfig> {
  bool _loaded = false;

  @override
  BFConfig build() => const BFConfig();

  /// 从本地读入一次（幂等）。
  ///
  /// 由设备 feature 显式调用，而不是在 `build()` 里自动发起：`build()` 必须同步返回，
  /// 在里面启动异步加载会让「首次连接写下去的软上限」取决于加载是否已完成 ——
  /// 那是一个偶发且难以复现的错误（有时写 50、有时写 120）。
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final loaded = await ref.read(deviceRepositoryProvider).loadBfConfig();
    // 读盘可能比容器的寿命长（测试里容器先释放、页面先销毁都会发生）。
    // 不加这道检查会抛「Cannot use the Ref after it has been disposed」——
    // 而它发生在异步回调里，往往表现为「另一个完全无关的用例莫名失败」。
    if (!ref.mounted) return;
    if (loaded != state) state = loaded;
  }

  void replace(BFConfig next) {
    if (next == state) return;
    state = next;
  }

  void setSoftLimit(ChannelId channel, int value) {
    final safe = value.clamp(ChannelStrengthRange.min, ChannelStrengthRange.max);
    replace(
      channel == ChannelId.a ? state.copyWith(softLimitA: safe) : state.copyWith(softLimitB: safe),
    );
  }

  void setFreqBalance(ChannelId channel, int value) {
    final safe = value.clamp(BalanceRange.min, BalanceRange.max);
    replace(
      channel == ChannelId.a ? state.copyWith(freqBalanceA: safe) : state.copyWith(freqBalanceB: safe),
    );
  }

  void setStrengthBalance(ChannelId channel, int value) {
    final safe = value.clamp(BalanceRange.min, BalanceRange.max);
    replace(
      channel == ChannelId.a
          ? state.copyWith(strengthBalanceA: safe)
          : state.copyWith(strengthBalanceB: safe),
    );
  }

  /// 把软上限对齐到用户配置的安全上限。
  void followSafetyCap(SafetyConfig config) =>
      replace(state.copyWith(softLimitA: config.hardMaxStrengthA, softLimitB: config.hardMaxStrengthB));

  /// 落盘。失败返回 [Result.err] —— 调用方（设备页）需要提示用户，
  /// 因为「写入设备成功但没存下来」意味着重装/重连后软上限会退回默认值。
  Future<Result<void>> persist() => ref.read(deviceRepositoryProvider).saveBfConfig(state);
}

final bfConfigProvider = NotifierProvider<BfConfigController, BFConfig>(
  BfConfigController.new,
  retry: (_, _) => null,
);

// ------------------------------------------------------------ 连接管理器

/// 连接管理器（全局唯一）。
///
/// ## 为什么它必须在 app 级 provider 里
///
/// 1. **跨 feature**：设备页要连接/断开，聊天页要显示连接徽标，AI 工具层要下发强度 ——
///    放在某个 feature 里就会逼出跨 feature import。
/// 2. **keepAlive**：它持有 100ms 帧循环。若被设备页独占监听且该页被销毁，
///    Riverpod 3.x 的 provider 生命周期会跟着页面走，循环随之消失 ——
///    表现是「切走设备页后设备停在最后一个强度上」（见 `01-架构规划.md` §2.1）。
///    `Provider` 默认 `isAutoDispose == false`，因此状态与循环都活到应用结束。
/// 3. **禁用自动重试**：3.x 会对失败的 provider 指数退避重试。对 BLE 写入而言，
///    重试 = 不可控时机地向设备重复发送。这里显式关掉，且管理器内部只用 `Result` 收敛失败、
///    从不 throw，从源头绕开重试机制。
final bleConnectionManagerProvider = Provider<BleConnectionManager>((ref) {
  final safety = ref.watch(safetyGuardProvider);
  final logger = ref.watch(appLoggerProvider);

  final manager = BleConnectionManager(
    transport: ref.watch(bleTransportProvider),
    safety: safety,
    handshake: StrengthHandshake(safety: safety, logger: logger),
    logger: logger,
    // 闭包读 provider 而不是捕获一份值：BF 配置改了之后，
    // 下一次重连与下一次手动写入都会自动用到新值，无需重建管理器
    // （重建会丢掉急停状态与计数器）。
    bfProvider: () => ref.read(bfConfigProvider),
  );

  // 演示模式：假设备不需要「扫描 → 点连接」这一步，直接连上。
  //
  // 这不是便利性问题。切演示模式会让本 provider 重建（transport 变了），
  // 新管理器是**未连接**状态；不自动连的话，对话页每一个工具都返回
  // 「设备未连接」，用户看到的就是「演示模式根本不能用」。
  // 只在这里连一次，之后用户主动断开不会被偷偷连回去。
  if (ref.read(demoModeProvider)) {
    unawaited(_connectDemoDevice(ref, manager));
  }

  ref.onDispose(() => unawaited(manager.dispose()));
  return manager;
}, retry: (_, _) => null);

/// 演示模式下的自动连接。
///
/// 先等 BF 配置读盘完成再连：连接过程会立刻写一次软上限，用默认值写进去
/// 会让演示模式的设备状态与用户在设置里配的对不上。
Future<void> _connectDemoDevice(Ref ref, BleConnectionManager manager) async {
  final logger = ref.read(appLoggerProvider);
  try {
    await ref.read(bfConfigProvider.notifier).ensureLoaded();
    if (!ref.mounted) return;

    final device = FakeBleTransport.defaultDevices.first;
    final result = await manager.connect(device.id);
    result.fold(
      (failure) => logger.warn(LogTags.ble, '演示模式自动连接失败：${failure.message}'),
      (_) => logger.info(LogTags.ble, '演示模式已自动连接模拟设备 ${device.name}'),
    );
  } on Object catch (error) {
    logger.warn(LogTags.ble, '演示模式自动连接异常：$error');
  }
}

// ---------------------------------------------------------------- 存储层

/// 类型化 prefs 封装（全局唯一）。
///
/// 与 [secureStoreProvider] **刻意分开**：prefs 存非敏感配置（服务商 / 模型 /
/// 角色 / 会话索引），密钥一律走加密存储。两者混用最典型的后果是
/// 「导出配置时把密钥一起导出去了」。
final prefsStoreProvider = Provider<PrefsStore>((ref) {
  return PrefsStore(logger: ref.read(appLoggerProvider));
});

/// 密钥仓库（全局唯一）。**全应用唯一允许接触密钥明文的地方。**
final secureStoreProvider = Provider<SecureStore>((ref) {
  return SecureStore(logger: ref.read(appLoggerProvider));
});

// ---------------------------------------------------------------- LLM 客户端

/// LLM 客户端（全局唯一）。
///
/// ## 为什么 Dio 只在这里构造
///
/// `LlmClient` 会把 4 个拦截器**追加**到传入的 Dio 上，顺序写死在它的构造函数里
/// （Auth → Log → Retry → ErrorMap，见 docs/03 §3.1）。于是：
/// - 同一个 Dio 交给两个 `LlmClient` → 拦截器装两遍 → 重试次数翻倍；
/// - 在外部再添一轮 LLM 拦截器 → 同样的问题。
///
/// 只在这里构造，就让「一个 Dio ↔ 一个客户端」成为结构上的事实，
/// 而不是一条要靠人记住的约定。
final llmClientProvider = Provider<LlmClient>((ref) {
  final logger = ref.read(appLoggerProvider);
  return LlmClient(
    dio: Dio(
      BaseOptions(
        connectTimeout: const Duration(seconds: 15),
        // 流式对话可能几十秒才出下一段文字，receiveTimeout 必须放宽。
        // 真正防「挂死」的机制是用户可取消（CancelToken），不是这个超时。
        receiveTimeout: const Duration(minutes: 5),
        sendTimeout: const Duration(seconds: 30),
        responseType: ResponseType.json,
      ),
    ),
    secureStore: ref.read(secureStoreProvider),
    logger: logger,
  );
});

// ------------------------------------------------------------ 设置模块仓储
//
// 仓储放组合根而不是 `features/settings/providers/`：它们是**单例**，
// 且被「对话/工具层」直接使用（组装 system prompt 要读角色、发起请求要读模型）。
// 放 feature 里就会逼出 `features/chat` → `features/settings` 的跨 feature import。

final providerRepositoryProvider = Provider<ProviderRepository>(
  (ref) => ProviderRepository(
    prefs: ref.read(prefsStoreProvider),
    logger: ref.read(appLoggerProvider),
  ),
);

final modelRepositoryProvider = Provider<ModelRepository>(
  (ref) => ModelRepository(
    prefs: ref.read(prefsStoreProvider),
    logger: ref.read(appLoggerProvider),
  ),
);

final roleRepositoryProvider = Provider<RoleRepository>(
  (ref) => RoleRepository(
    prefs: ref.read(prefsStoreProvider),
    logger: ref.read(appLoggerProvider),
  ),
);

// ---------------------------------------------------------------- 会话仓储

/// JSON 文件存储（全局唯一）。
///
/// 会话正文（几十条消息）与将来的波形导出都落这里；prefs 只存索引。
/// 单例的理由与 [prefsStoreProvider] 相同：根目录解析（path_provider）
/// 与缓存不该被造出第二份。
final jsonFileStoreProvider = Provider<JsonFileStore>((ref) {
  return JsonFileStore(logger: ref.read(appLoggerProvider));
});

/// 会话仓储（全局唯一）：正文在 JsonFileStore、索引在 prefs。
///
/// 放组合根的理由同上：会话列表是对话页与设置页（将来「导出数据」）共用的，
/// 放进 `features/chat/providers/` 会让设置侧反向依赖 chat feature。
final chatSessionRepositoryProvider = Provider<ChatSessionRepository>(
  (ref) => ChatSessionRepository(
    fileStore: ref.read(jsonFileStoreProvider),
    prefs: ref.read(prefsStoreProvider),
    logger: ref.read(appLoggerProvider),
  ),
);

/// 启动期一次性初始化。
///
/// 目前只做一件事：**首次启动导入内置角色**（可复制不可删）。
///
/// 之所以要有这个 provider，而不是在设置页的 `build()` 里顺手做：
/// 内置角色是对话页的前置条件 —— 用户从对话页进来时它们必须已经存在，
/// 而他不一定会先打开设置页。
///
/// 失败不抛，只记日志：导入失败最坏的后果是角色列表为空，
/// 此时设置页仍可新建角色，不该因此拦住整个应用启动。
final appBootstrapProvider = FutureProvider<void>((ref) async {
  final logger = ref.read(appLoggerProvider);
  // 安全配置必须在任何页面读它之前恢复 —— 否则首帧显示默认上限 50，
  // 用户改过的 80 会在下一帧「跳变」，且 BF 软上限可能已按 50 写进设备。
  await ref.read(safetyConfigProvider.notifier).ensureLoaded();
  final result = await ref.read(roleRepositoryProvider).ensureBuiltins(at: DateTime.now());
  result.fold(
    (failure) => logger.warn(LogTags.storage, '内置角色导入失败：${failure.message}'),
    (added) {
      if (added > 0) logger.info(LogTags.storage, '已导入 $added 个内置角色');
    },
  );
  // 「我的波形」库（含 AI 保存的波形）也在首帧前恢复，否则对话页的
  // 「已保存」徽标与波形库页首屏会闪一下空列表。
  await ref.read(waveformRepositoryProvider).all();
  await ref.read(waveformLibraryProvider.notifier).ensureLoaded();
}, retry: (_, _) => null);
