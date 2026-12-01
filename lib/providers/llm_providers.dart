import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/error/app_failure.dart';
import '../core/error/result.dart';
import '../core/llm/llm_model.dart';
import '../core/llm/llm_provider.dart';
import '../core/llm/provider_presets.dart';
import '../core/logging/log_entry.dart';
import '../features/settings/data/model_repository.dart';
import '../features/settings/data/provider_repository.dart';
import '../features/settings/data/role_repository.dart';
import '../features/settings/domain/chat_role.dart';
import 'app_providers.dart';

/// LLM 配置层的 app 级状态：服务商 / 模型 / 角色的列表与「当前选中」。
///
/// ## 为什么这一层不在 `features/settings/providers/`
///
/// 因为它**不是设置页私有的**：对话页要读「当前角色」组装 system prompt、
/// 要读「当前模型」发请求，工具层还要读角色的工具白名单。
/// 若把它放进 `features/settings/`，`features/chat` 就必须 import
/// `features/settings` —— 直接违反架构红线 1。
///
/// 所以它和 `app_providers.dart` 一样属于 **wiring 层**（与 feature 平级，
/// 只依赖 `core/` 与各 feature 的 `data` / `domain`，不依赖任何 `presentation`）。
/// `features/settings/providers/` 将来只放设置页**页面局部**的状态
/// （例如预置搜索词、表单草稿）。

// ==================================================================
// 当前选中（持久化的 id）
// ==================================================================

/// 「当前选中的 X」——只存 id，不存对象。
///
/// 存 id 而不是对象：对象会被删、会被改参数，存副本就会出现「选中的模型」
/// 与「设置里的模型」不一致、且无从同步（与 `ChatRole.modelId` 同一个理由）。
abstract class ActiveSelectionController extends Notifier<String?> {
  /// prefs 键名。
  String get prefsKey;

  bool _loaded = false;

  @override
  String? build() => null;

  /// 从本地读入一次（幂等）。
  ///
  /// 与 `BfConfigController.ensureLoaded` 同一个理由：`build()` 必须同步返回，
  /// 在 `build()` 里发起异步加载会让「首次请求用的是哪个模型」取决于加载是否已完成。
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final saved = await ref.read(prefsStoreProvider).getString(prefsKey);
    if (saved != null && saved != state) state = saved;
  }

  /// 选中某个 id；传 null = 恢复「自动选择」。
  void select(String? id) {
    if (id == state) return;
    state = id;

    final prefs = ref.read(prefsStoreProvider);
    final logger = ref.read(appLoggerProvider);
    if (id == null) {
      unawaited(
        prefs.remove(prefsKey).then((result) {
          if (result.isErr) logger.warn(LogTags.storage, '当前选择清除失败，重启后会沿用上次的选择');
        }),
      );
      return;
    }
    unawaited(
      prefs.setString(prefsKey, id).then((result) {
        if (result.isErr) logger.warn(LogTags.storage, '当前选择保存失败，重启后会回到自动选择');
      }),
    );
  }
}

/// 当前选中的模型 id（`null` = 自动）。
class ActiveModelController extends ActiveSelectionController {
  @override
  String get prefsKey => 'llm.activeModelId';
}

final activeModelIdProvider = NotifierProvider<ActiveModelController, String?>(
  ActiveModelController.new,
  retry: (_, _) => null,
);

/// 当前选中的角色 id（`null` = 自动）。
class ActiveRoleController extends ActiveSelectionController {
  @override
  String get prefsKey => 'chat.activeRoleId';
}

final activeRoleIdProvider = NotifierProvider<ActiveRoleController, String?>(
  ActiveRoleController.new,
  retry: (_, _) => null,
);

// ==================================================================
// 服务商
// ==================================================================

/// 服务商列表 + 变更操作。
///
/// 状态来源是仓储的变更广播（`watch()`），因此**每个变更方法都不需要手动
/// `invalidateSelf()`** —— 也就不存在「忘了刷新」这种漏改。
class LlmProvidersController extends AsyncNotifier<List<LlmProvider>> {
  ProviderRepository get _repo => ref.read(providerRepositoryProvider);

  @override
  Future<List<LlmProvider>> build() async {
    // ⚠️ 引用必须在 build() 里缓存到局部变量：`ref.onDispose` 里不能 `ref.read`
    // （Riverpod 3.x 会抛 `Cannot use Ref ... inside life-cycles`）。
    final repo = ref.read(providerRepositoryProvider);

    // 用仓储的**同步**变更回调，而不是 `watch()` 流。
    //
    // ⚠️ 这条是在测试里撞出来的：`watch()` 是流，事件投递要经过若干微任务，
    // 于是「变更方法 `await` 返回后立刻读 state」拿到的还是旧值
    // （症状：断言先执行、事件随后才到）。UI 上只差一帧，但在
    // 「保存后立刻判断成功与否」的逻辑里就是错的。
    repo.onChanged = (items) {
      if (ref.mounted) state = AsyncData(items);
    };
    ref.onDispose(() => repo.onChanged = null);

    return repo.all();
  }

  // ---------------------------------------------------------- 增

  /// 从预置导入（幂等：已导入过则原样返回既有条目，见仓储文档）。
  Future<Result<LlmProvider>> importPreset(ProviderPreset preset) =>
      _repo.importPreset(preset);

  Future<Result<LlmProvider>> addCustom({
    required String name,
    required String baseUrl,
  }) =>
      _repo.addCustom(name: name, baseUrl: baseUrl);

  Future<Result<LlmProvider>> duplicate(String id) => _repo.duplicate(id);

  // ---------------------------------------------------------- 改

  Future<Result<LlmProvider>> setEnabled(String id, bool enabled) =>
      _repo.setEnabled(id, enabled);

  Future<Result<LlmProvider>> rename(String id, String name) => _repo.rename(id, name);

  Future<Result<LlmProvider>> updateBaseUrl(String id, String baseUrl) =>
      _repo.updateBaseUrl(id, baseUrl);

  /// 保存密钥。空白串等价于 [clearApiKey]。
  ///
  /// ⚠️ 顺序不能反：**先写密钥，成功后才改 `apiKeyRef`**。
  /// 反过来的话，写密钥失败时界面已经显示「已配置」——用户会以为配好了。
  Future<Result<void>> saveApiKey(String id, String plainKey) async {
    if (plainKey.trim().isEmpty) return clearApiKey(id);

    final saved = await ref.read(secureStoreProvider).putApiKey(id, plainKey);
    if (saved.isErr) return saved;

    final marked = await _repo.markApiKeySaved(id);
    return marked.fold(Result<void>.err, (_) => const Result.ok(null));
  }

  /// 清空密钥。同样**先删密钥，再改引用**：
  /// 反过来一旦删除失败，界面会说「未配置」而密钥其实还在。
  Future<Result<void>> clearApiKey(String id) async {
    final deleted = await ref.read(secureStoreProvider).deleteApiKey(id);
    if (deleted.isErr) return deleted;

    final marked = await _repo.markApiKeyCleared(id);
    return marked.fold(Result<void>.err, (_) => const Result.ok(null));
  }

  // ---------------------------------------------------------- 删

  /// 删除服务商，并**连带清理**它名下的模型与角色绑定。
  ///
  /// 不清理的后果：模型列表里留下一批 `providerId` 指向已不存在服务商的孤儿项
  /// （表现为「模型选择页里一堆用不了的模型」），角色则悄悄回落到别的模型。
  ///
  /// 级联里的失败只记日志、不中断：这些操作都是幂等的，
  /// 而「删了一半就报错」比「删干净」更难让用户收拾。
  Future<Result<void>> remove(String id) async {
    final logger = ref.read(appLoggerProvider);
    final models = ref.read(modelRepositoryProvider);
    final roles = ref.read(roleRepositoryProvider);

    for (final model in await models.byProvider(id)) {
      final unbound = await roles.unbindModel(model.id);
      if (unbound.isErr) {
        logger.warn(LogTags.storage, '解绑角色失败（模型 ${model.id}），该角色会回落到默认模型');
      }
    }

    final removedModels = await models.removeByProvider(id);
    if (removedModels.isErr) {
      logger.warn(LogTags.storage, '删除该服务商的模型失败：${removedModels.failureOrNull?.message}');
    }

    // 密钥删除失败**不阻断**：配置已经删了，残留一条无主的密钥只是占位数据。
    final keyDeleted = await ref.read(secureStoreProvider).deleteApiKey(id);
    if (keyDeleted.isErr) {
      logger.warn(LogTags.storage, '删除密钥失败，已跳过（该条密钥已成为无主数据）');
    }

    return _repo.remove(id);
  }

  // ---------------------------------------------------------- 连通性

  /// 连通性测试。用 `GET /models` 做探针。
  ///
  /// 为什么用 `/models` 而不是发一次真实对话：它**不消耗 token**，且几乎所有
  /// OpenAI 兼容服务商都会校验 `Authorization` —— 列表能拉到 ≈ 密钥有效。
  ///
  /// ⚠️ 它证明不了「具体模型名可调用」。那只能靠发一次真实对话，
  /// 所以失败结论里有 [TestStatus.modelNotFound] 一类值时，提示语要指向模型名。
  Future<Result<TestStatus>> testConnectivity(String id) async {
    final provider = await _repo.byId(id);
    if (provider == null) {
      return Result.err(StorageFailure('服务商不存在：$id', key: 'llm.providers'));
    }
    if (!provider.hasValidBaseUrl) {
      await _repo.recordTest(id, TestStatus.unreachable, at: DateTime.now());
      return const Result.err(
        LlmFailure('请先填写接口地址', kind: LlmFailureKind.badRequest),
      );
    }
    if (!_supportsModelListing(provider)) {
      return const Result.err(
        LlmFailure(
          '该服务商不提供模型列表接口，请直接发一条对话来验证',
          kind: LlmFailureKind.badRequest,
        ),
      );
    }

    final result = await ref.read(llmClientProvider).listModels(provider: provider);
    final status = result.isOk ? TestStatus.ok : _statusFromFailure(result.failureOrNull!);
    await _repo.recordTest(id, status, at: DateTime.now());
    return result.fold((failure) => Result.err(failure), (_) => Result.ok(status));
  }

  /// 拉取模型清单并合并进本地模型列表。返回**新增**了几个。
  ///
  /// 成功即视为密钥有效，顺带把测试结果记成 `ok`（省用户再点一次「测试」）。
  Future<Result<int>> fetchModels(String id) async {
    final provider = await _repo.byId(id);
    if (provider == null) {
      return Result.err(StorageFailure('服务商不存在：$id', key: 'llm.providers'));
    }
    if (!_supportsModelListing(provider)) {
      return const Result.err(
        LlmFailure('该服务商不提供模型列表接口，请手动填写模型名', kind: LlmFailureKind.badRequest),
      );
    }

    final result = await ref.read(llmClientProvider).listModels(provider: provider);
    if (result.isErr) {
      await _repo.recordTest(
        id,
        _statusFromFailure(result.failureOrNull!),
        at: DateTime.now(),
      );
      return Result.err(result.failureOrNull!);
    }

    final merged = await ref.read(modelRepositoryProvider).mergeFetchedNames(id, result.requireValue);
    if (merged.isOk) {
      await _repo.recordTest(id, TestStatus.ok, at: DateTime.now());
    }
    return merged;
  }

  /// 该服务商是否实现了 `GET {baseUrl}/models`。
  ///
  /// 预置里记了这个能力（少数服务商只有对话接口）；用户自建的配置默认按「有」处理
  /// —— 试一次失败给出的信息，比「我猜你没有所以不让你试」更有用。
  bool _supportsModelListing(LlmProvider provider) {
    final presetId = provider.presetId;
    if (presetId == null) return true;
    return ProviderPresets.byId(presetId)?.supportsModelListing ?? true;
  }

  static TestStatus _statusFromFailure(AppFailure failure) {
    if (failure is! LlmFailure) return TestStatus.unreachable;
    return switch (failure.kind) {
      // 401/403 与「没配密钥」对用户是同一件事：去把密钥弄对。
      LlmFailureKind.unauthorized || LlmFailureKind.missingApiKey => TestStatus.unauthorized,
      // 其余（超时、5xx、地址写错导致的 404、坏响应…）都归到「连不上」。
      // 具体原因由 failure.message 带给用户，不在这里再编一层语义。
      _ => TestStatus.unreachable,
    };
  }
}

final llmProvidersProvider =
    AsyncNotifierProvider<LlmProvidersController, List<LlmProvider>>(
  LlmProvidersController.new,
  retry: (_, _) => null,
);

/// 可直接用于对话的服务商（派生）。
final usableProvidersProvider = Provider<List<LlmProvider>>((ref) {
  final providers = ref.watch(llmProvidersProvider).value ?? const <LlmProvider>[];
  return List<LlmProvider>.unmodifiable(
    [for (final provider in providers) if (provider.isUsable) provider],
  );
});

// ==================================================================
// 模型
// ==================================================================

/// 模型列表 + 变更操作（状态来源同服务商：仓储的变更广播）。
class LlmModelsController extends AsyncNotifier<List<LlmModel>> {
  ModelRepository get _repo => ref.read(modelRepositoryProvider);

  @override
  Future<List<LlmModel>> build() async {
    final repo = ref.read(modelRepositoryProvider);
    repo.onChanged = (items) {
      if (ref.mounted) state = AsyncData(items);
    };
    ref.onDispose(() => repo.onChanged = null);

    return repo.all();
  }

  Future<Result<void>> upsert(LlmModel model) => _repo.upsert(model);

  Future<Result<void>> setDefault(String id) => _repo.setDefault(id);

  Future<Result<LlmModel>> duplicate(String id) => _repo.duplicate(id);

  /// 删除模型，并解掉引用它的角色绑定。
  ///
  /// 不解绑的话，角色会静默回落到默认模型 —— 用户不会知道自己的角色
  /// 什么时候换的脑子。所以这里顺手解绑（UI 侧则应先提示影响面）。
  Future<Result<void>> remove(String id) async {
    final unbound = await ref.read(roleRepositoryProvider).unbindModel(id);
    if (unbound.isErr) {
      ref.read(appLoggerProvider).warn(LogTags.storage, '解绑角色失败，该角色会回落到默认模型');
    }
    return _repo.remove(id);
  }

  /// 导入该服务商的预置种子模型，返回新增数量。
  Future<Result<int>> importSeeds(String providerId) async {
    final provider = await ref.read(providerRepositoryProvider).byId(providerId);
    if (provider == null) {
      return Result.err(StorageFailure('服务商不存在：$providerId', key: 'llm.providers'));
    }
    return _repo.importSeeds(provider);
  }

  /// 手动新增一个模型（`modelName` 必须与服务商文档完全一致）。
  Future<Result<void>> addCustom({
    required String providerId,
    required String modelName,
    String? displayName,
  }) =>
      _repo.upsert(
        LlmModel(
          id: LlmModel.seedId(providerId, modelName),
          providerId: providerId,
          modelName: modelName,
          displayName: displayName,
        ),
      );
}

final llmModelsProvider = AsyncNotifierProvider<LlmModelsController, List<LlmModel>>(
  LlmModelsController.new,
  retry: (_, _) => null,
);

/// 某服务商下的模型（派生）。
final modelsOfProviderProvider = Provider.family<List<LlmModel>, String>((ref, providerId) {
  final models = ref.watch(llmModelsProvider).value ?? const <LlmModel>[];
  return List<LlmModel>.unmodifiable(
    [for (final model in models) if (model.providerId == providerId) model],
  );
});

// ==================================================================
// 角色
// ==================================================================

class ChatRolesController extends AsyncNotifier<List<ChatRole>> {
  RoleRepository get _repo => ref.read(roleRepositoryProvider);

  @override
  Future<List<ChatRole>> build() async {
    final repo = ref.read(roleRepositoryProvider);
    // 同服务商 / 模型控制器：用**同步**回调而不是 `watch()` 流。
    // 三个控制器必须用同一种机制 —— 混用会让「有的操作立刻刷新、有的慢一帧」，
    // 那种不一致在界面上表现为「点了删除，列表过一帧才变」，最难归因。
    repo.onChanged = (items) {
      if (ref.mounted) state = AsyncData(items);
    };
    ref.onDispose(() => repo.onChanged = null);

    return repo.all();
  }

  Future<Result<void>> upsert(ChatRole role) => _repo.upsert(role);

  Future<Result<ChatRole>> duplicate(String id, {String? newName}) =>
      _repo.duplicate(id, newName: newName);

  /// 删除角色。
  ///
  /// 「内置角色不可删」由 `RoleRepository.remove` 拦下（数据层不变量，
  /// 见那里的文档），这里只负责顺手把「当前选中」指针清掉 ——
  /// 否则用户删掉正在用的角色后，选择会一直指向一个不存在的 id。
  Future<Result<void>> remove(String id) async {
    final result = await _repo.remove(id);
    if (result.isOk && ref.read(activeRoleIdProvider) == id) {
      ref.read(activeRoleIdProvider.notifier).select(null);
    }
    return result;
  }

  /// 把内置角色恢复出厂（不动自定义角色）。
  Future<Result<void>> restoreBuiltins() =>
      _repo.restoreBuiltins(at: DateTime.now());

  /// 新建并落盘一个空白角色草稿。
  Future<Result<ChatRole>> createBlank() => _repo.createBlank();
}

final chatRolesProvider = AsyncNotifierProvider<ChatRolesController, List<ChatRole>>(
  ChatRolesController.new,
  retry: (_, _) => null,
);

/// 内置角色（派生）。
final builtinRolesProvider = Provider<List<ChatRole>>((ref) {
  final roles = ref.watch(chatRolesProvider).value ?? const <ChatRole>[];
  return List<ChatRole>.unmodifiable([for (final role in roles) if (role.isBuiltin) role]);
});

/// 自定义角色（派生）。
final customRolesProvider = Provider<List<ChatRole>>((ref) {
  final roles = ref.watch(chatRolesProvider).value ?? const <ChatRole>[];
  return List<ChatRole>.unmodifiable([for (final role in roles) if (!role.isBuiltin) role]);
});

// ==================================================================
// 派生：当前生效的模型 / 角色
// ==================================================================

/// 启动期把 LLM 配置读进内存（**入口组件必须 await 它**）。
///
/// ## 为什么必须有这一步
///
/// 本文件下面的派生 provider（[activeModelProvider] / [modelsOfProviderProvider] /
/// [activeRoleProvider]）都是**同步**的：它们读上游 `.value`。而上游是
/// `AsyncNotifier`，**首次 `read` 时是 `AsyncLoading`，`.value` 为 null**。
/// 于是「还没加载完」会被表达成「没有可用模型 / 没有角色」——
/// 界面表现是先闪一帧「未配置可用模型」，一帧后才变正常。
///
/// 比闪一帧更麻烦的是**语义歧义**：`activeModelProvider == null` 同时意味着
/// 「加载中」和「用户一个服务商都没配」，而这两者该给的提示完全不同
/// （前者什么都不该说，后者要说「去设置里添加服务商」）。
/// 让入口在启动期 `await` 一次，这个歧义就不存在了 —— 页面拿到这些 provider 时
/// 数据一定已经在内存里，`null` 只可能是真的没配。
///
/// ## 为什么不用 `appBootstrapProvider`
///
/// 那个在 `app_providers.dart`，而本文件依赖 `app_providers.dart`（取仓储与客户端），
/// 反向 import 会成环。且两者职责不同：那边是「落盘数据的首次初始化」，
/// 这边是「把配置读进内存」。
final llmConfigBootstrapProvider = FutureProvider<void>((ref) async {
  // 用 read 而不是 watch：这是一次性的预热，不需要在配置变化时重跑
  // （值恒为 null，重跑也没有任何意义）。
  await Future.wait<void>(<Future<void>>[
    ref.read(llmProvidersProvider.future),
    ref.read(llmModelsProvider.future),
    ref.read(chatRolesProvider.future),
  ]);
}, retry: (_, _) => null);

/// 当前生效的模型。
///
/// ## 解析顺序（[resolveActiveModel]，纯函数、有单测）
///
/// 1. 用户显式选中的（若它所属服务商仍可用）
/// 2. 任一被标记为默认的模型（服务商可用）
/// 3. 第一个可用服务商下的默认模型（没标默认就取第一条）
///
/// 用同步 `Provider` 而不是 `FutureProvider`：它只依赖三个已加载的列表，
/// 同步派生能让 UI 少写一层 `AsyncValue`（加载中就是 `null`）。
final activeModelProvider = Provider<LlmModel?>((ref) {
  return resolveActiveModel(
    models: ref.watch(llmModelsProvider).value ?? const <LlmModel>[],
    providers: ref.watch(llmProvidersProvider).value ?? const <LlmProvider>[],
    selectedId: ref.watch(activeModelIdProvider),
  );
});

/// 当前生效的角色。
///
/// 解析顺序：显式选中 → 「陪练搭档」（内置唯一能全流程控制的角色）→ 第一条。
/// 中间那一步是刻意的：新用户第一次进对话页时，一个能调强度的角色
/// 比「随机第一个」更符合期待（列表顺序将来若调整，这一步也不会跟着漂）。
final activeRoleProvider = Provider<ChatRole?>((ref) {
  return resolveActiveRole(
    roles: ref.watch(chatRolesProvider).value ?? const <ChatRole>[],
    selectedId: ref.watch(activeRoleIdProvider),
  );
});

/// 纯函数：解析当前该用哪个模型。抽出来是为了能直接单测三条优先级规则。
LlmModel? resolveActiveModel({
  required List<LlmModel> models,
  required List<LlmProvider> providers,
  required String? selectedId,
}) {
  final usableProviderIds = <String>{
    for (final provider in providers)
      if (provider.isUsable) provider.id,
  };
  final usable = <LlmModel>[
    for (final model in models)
      if (usableProviderIds.contains(model.providerId)) model,
  ];
  if (usable.isEmpty) return null;

  if (selectedId != null) {
    for (final model in usable) {
      if (model.id == selectedId) return model;
    }
    // 选中项已不可用（服务商被删/密钥被清）→ **不报错**，回落到自动选择。
    // 报错只会让用户在「改回设置页」和「发消息」之间来回跳。
  }

  for (final model in usable) {
    if (model.isDefault) return model;
  }

  for (final provider in providers) {
    if (!provider.isUsable) continue;
    final owned = <LlmModel>[
      for (final model in usable)
        if (model.providerId == provider.id) model,
    ];
    if (owned.isEmpty) continue;
    for (final model in owned) {
      if (model.isDefault) return model;
    }
    return owned.first;
  }
  return null;
}

/// 纯函数：解析当前该用哪个角色。
ChatRole? resolveActiveRole({
  required List<ChatRole> roles,
  required String? selectedId,
}) {
  if (roles.isEmpty) return null;

  if (selectedId != null) {
    for (final role in roles) {
      if (role.id == selectedId) return role;
    }
  }

  for (final role in roles) {
    if (role.id == BuiltinRoles.companionId) return role;
  }

  return roles.first;
}
