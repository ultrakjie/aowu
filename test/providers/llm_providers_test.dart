import 'package:dglab/core/error/app_failure.dart';
import 'package:dglab/core/error/result.dart';
import 'package:dglab/core/llm/llm_client.dart';
import 'package:dglab/core/llm/llm_interceptors.dart';
import 'package:dglab/core/llm/llm_model.dart';
import 'package:dglab/core/llm/llm_provider.dart';
import 'package:dglab/core/llm/provider_presets.dart';
import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/storage/prefs_store.dart';
import 'package:dglab/core/storage/secure_store.dart';
import 'package:dglab/features/settings/domain/chat_role.dart';
import 'package:dglab/providers/app_providers.dart';
import 'package:dglab/providers/llm_providers.dart';
import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/fake_http_adapter.dart';
import '../support/fake_prefs_key_value_store.dart';
import '../support/fake_secure_key_value_store.dart';

/// LLM 配置层的 app 级状态：列表、变更、当前选中、连通性测试。
///
/// 这里最有价值的三条：
/// 1. **删除服务商必须级联**（模型 + 角色绑定 + 密钥），否则留下孤儿数据。
/// 2. **当前选中的解析有三条优先级**，且选中项失效时要静默回落而不是报错。
/// 3. **控制器不许在生命周期回调里 `ref.read`** —— 这条只在容器 dispose
///    时才炸（症状是「断言全过了却判失败」），所以必须真的走一遍容器销毁。
///
/// ## 两条读状态的前提（踩过坑，务必照做）
///
/// - 控制器是 `AsyncNotifier`，`build()` 是异步的。**只 `read(provider)` 之后
///   立刻读 `.value` 会拿到 null**（那是「加载中」，不是「空列表」）。
///   要断言必须 `await container.read(xxxProvider.future)`。
/// - 组合类的派生 provider（`activeModelProvider` 等）只认**已经加载完**的列表。
///   所以先 `await` 上游，再读派生 —— 否则会把「还没加载」误判成「没有可用模型」。
void main() {
  late FakePrefsKeyValueStore backend;
  late FakeSecureKeyValueStore keyBackend;
  late FakeHttpAdapter adapter;
  late AppLogger logger;
  late ProviderContainer container;
  late SecureStore secureStore;

  ProviderPreset preset() => ProviderPresets.all.firstWhere(
        (candidate) => candidate.hasSeedModels && candidate.supportsModelListing,
      );

  /// 一个需要密钥的服务商（预置第一条带种子模型的，即小米 MiMo）。
  ProviderPreset keyedPreset() => preset();

  /// 一个不需要密钥的服务商（本地推理）。
  ProviderPreset localPreset() => ProviderPresets.byId('ollama-local')!;

  setUp(() {
    backend = FakePrefsKeyValueStore();
    keyBackend = FakeSecureKeyValueStore();
    adapter = FakeHttpAdapter();
    logger = AppLogger(capacity: 400);
    secureStore = SecureStore(backend: keyBackend, logger: logger);

    container = ProviderContainer.test(
      overrides: [
        prefsStoreProvider.overrideWithValue(PrefsStore(backend: backend, logger: logger)),
        secureStoreProvider.overrideWithValue(secureStore),
        llmClientProvider.overrideWithValue(
          LlmClient(
            dio: Dio(BaseOptions(responseType: ResponseType.json))
              ..httpClientAdapter = adapter,
            secureStore: secureStore,
            logger: logger,
            // 关掉重试：否则一个 500 会真的等 1s+2s+4s，单测会慢成分钟级，
            // 而且「重试了几次」是拦截器自己的测试该管的事。
            retryPolicy: const LlmRetryPolicy(maxRetries: 0),
          ),
        ),
      ],
    );
  });

  // ========================================================== 纯函数

  group('resolveActiveModel', () {
    LlmProvider provider(String id, {bool enabled = true, bool configured = true}) => LlmProvider(
          id: id,
          name: id,
          baseUrl: 'https://$id.example/v1',
          apiKeyRef: configured ? 'llm_apikey_$id' : '',
          enabled: enabled,
        );

    LlmModel model(String id, String providerId, {bool isDefault = false}) =>
        LlmModel(id: id, providerId: providerId, modelName: id, isDefault: isDefault);

    test('没有任何可用服务商 → null', () {
      expect(
        resolveActiveModel(
          models: <LlmModel>[model('m1', 'p1')],
          providers: <LlmProvider>[provider('p1', configured: false)],
          selectedId: null,
        ),
        isNull,
      );
    });

    test('优先级 1：用户显式选中的（其服务商可用）', () {
      final resolved = resolveActiveModel(
        models: <LlmModel>[model('m1', 'p1'), model('m2', 'p1', isDefault: true)],
        providers: <LlmProvider>[provider('p1')],
        selectedId: 'm1',
      );

      expect(resolved!.id, 'm1', reason: '显式选择优先于默认标记');
    });

    test('优先级 2：任一被标记为默认的模型', () {
      final resolved = resolveActiveModel(
        models: <LlmModel>[
          model('m1', 'p1'),
          model('m2', 'p1', isDefault: true),
          model('m3', 'p2'),
        ],
        providers: <LlmProvider>[provider('p1'), provider('p2')],
        selectedId: null,
      );

      expect(resolved!.id, 'm2');
    });

    test('优先级 3：第一个可用服务商下的第一条（没标默认也能用）', () {
      final resolved = resolveActiveModel(
        models: <LlmModel>[model('m1', 'p1'), model('m2', 'p1')],
        providers: <LlmProvider>[provider('p1')],
        selectedId: null,
      );

      expect(resolved!.id, 'm1');
    });

    test('⚠️ 第一个服务商不可用时跳过它，去问下一个', () {
      final resolved = resolveActiveModel(
        models: <LlmModel>[model('m1', 'p1'), model('m2', 'p2')],
        providers: <LlmProvider>[provider('p1', enabled: false), provider('p2')],
        selectedId: null,
      );

      expect(resolved!.id, 'm2');
    });

    test('⚠️ 选中项已失效 → 静默回落到自动选择（不报错）', () {
      final resolved = resolveActiveModel(
        models: <LlmModel>[model('m1', 'p1'), model('m2', 'p1', isDefault: true)],
        providers: <LlmProvider>[provider('p1')],
        selectedId: '已经被删掉的模型',
      );

      expect(resolved!.id, 'm2');
    });
  });

  group('resolveActiveRole', () {
    const custom = ChatRole(id: 'mine', name: '我的', systemPrompt: 'p');
    const builtins = BuiltinRoles.all;

    test('空列表 → null', () {
      expect(resolveActiveRole(roles: const <ChatRole>[], selectedId: null), isNull);
    });

    test('显式选中优先', () {
      final resolved = resolveActiveRole(
        roles: <ChatRole>[custom, ...builtins],
        selectedId: 'mine',
      );

      expect(resolved!.id, 'mine');
    });

    test('⚠️ 没选过时落到「陪练搭档」而不是列表第一条（新用户第一次进对话页）', () {
      final resolved = resolveActiveRole(
        roles: <ChatRole>[...builtins, custom],
        selectedId: null,
      );

      expect(resolved!.id, BuiltinRoles.companionId);
    });

    test('列表里没有陪练搭档时取第一条', () {
      final resolved = resolveActiveRole(roles: <ChatRole>[custom], selectedId: null);

      expect(resolved!.id, 'mine');
    });

    test('选中项已失效 → 回落', () {
      final resolved = resolveActiveRole(
        roles: <ChatRole>[...builtins],
        selectedId: '被删掉的角色',
      );

      expect(resolved!.id, BuiltinRoles.companionId);
    });
  });

  // ========================================================== 启动初始化

  group('启动初始化', () {
    test('首次启动导入 3 个内置角色', () async {
      await container.read(appBootstrapProvider.future);

      final roles = await container.read(chatRolesProvider.future);
      expect(roles, hasLength(4));
      expect(roles.every((role) => role.isBuiltin), isTrue);
    });

    test('重复调用不产生重复项', () async {
      await container.read(appBootstrapProvider.future);
      container.invalidate(appBootstrapProvider);
      await container.read(appBootstrapProvider.future);

      expect(await container.read(chatRolesProvider.future), hasLength(4));
    });

    test('⚠️ 存储不可用时**不抛**（导入失败不该拦住应用启动）', () async {
      backend.failWrites = true;

      await expectLater(container.read(appBootstrapProvider.future), completes);
    });
  });

  // ========================================================== 服务商

  group('服务商控制器', () {
    test('初始加载 + 导入预置后列表刷新（靠仓储广播，不用手动 invalidate）', () async {
      expect(await container.read(llmProvidersProvider.future), isEmpty);

      final imported = await container.read(llmProvidersProvider.notifier).importPreset(preset());

      expect(imported.isOk, isTrue);
      final list = container.read(llmProvidersProvider).value!;
      expect(list, hasLength(1));
      expect(list.single.presetId, preset().id);
    });

    test('保存密钥：先写密钥后改引用，成功才显示成「已配置」', () async {
      final imported =
          (await container.read(llmProvidersProvider.notifier).importPreset(preset())).valueOrNull!;

      final saved = await container
          .read(llmProvidersProvider.notifier)
          .saveApiKey(imported.id, '  sk-test-1234567890  ');

      expect(saved.isOk, isTrue);
      expect(container.read(llmProvidersProvider).value!.single.hasApiKey, isTrue);
      // 粘贴带进来的空白必须被去掉，否则会成为「密钥无效」的假象来源。
      expect(await secureStore.getApiKey(imported.id), isA<Ok<String?>>());
      expect((await secureStore.getApiKey(imported.id)).valueOrNull, 'sk-test-1234567890');
    });

    test('⚠️ 写密钥失败时，界面不能显示成「已配置」', () async {
      final imported =
          (await container.read(llmProvidersProvider.notifier).importPreset(preset())).valueOrNull!;
      keyBackend.failure = StateError('模拟 Keystore 写失败');

      final saved = await container
          .read(llmProvidersProvider.notifier)
          .saveApiKey(imported.id, 'sk-test-1234567890');

      expect(saved.isErr, isTrue);
      expect(container.read(llmProvidersProvider).value!.single.hasApiKey, isFalse);
    });

    test('保存空白串等价于清空密钥', () async {
      final notifier = container.read(llmProvidersProvider.notifier);
      final imported = (await notifier.importPreset(preset())).valueOrNull!;
      await notifier.saveApiKey(imported.id, 'sk-test-1234567890');

      final cleared = await notifier.saveApiKey(imported.id, '   ');

      expect(cleared.isOk, isTrue);
      expect(container.read(llmProvidersProvider).value!.single.hasApiKey, isFalse);
    });

    test('清空密钥会把密钥本体与引用一起删掉', () async {
      final notifier = container.read(llmProvidersProvider.notifier);
      final imported = (await notifier.importPreset(preset())).valueOrNull!;
      await notifier.saveApiKey(imported.id, 'sk-test-1234567890');

      await notifier.clearApiKey(imported.id);

      expect((await secureStore.hasApiKey(imported.id)).valueOrNull, isFalse);
      expect(container.read(llmProvidersProvider).value!.single.apiKeyRef, isEmpty);
    });

    test('⚠️ 删除服务商级联清理：模型、角色绑定、密钥', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      final models = container.read(llmModelsProvider.notifier);
      final roles = container.read(chatRolesProvider.notifier);

      final provider = (await providers.importPreset(preset())).valueOrNull!;
      await providers.saveApiKey(provider.id, 'sk-test-1234567890');
      await models.importSeeds(provider.id);
      final mine = (await roles.createBlank()).valueOrNull!;
      final model = (await models.importSeeds(provider.id)).valueOrNull; // 0，已导入过
      expect(model, 0);
      final firstModel = container.read(modelsOfProviderProvider(provider.id)).first;
      await roles.upsert(mine.copyWith(modelId: firstModel.id));

      final removed = await providers.remove(provider.id);

      expect(removed.isOk, isTrue);
      expect(container.read(llmProvidersProvider).value, isEmpty);
      expect(container.read(llmModelsProvider).value, isEmpty, reason: '不清理会留下孤儿模型');
      expect(
        container.read(chatRolesProvider).value!.firstWhere((r) => r.id == mine.id).modelId,
        isNull,
        reason: '不解绑会让角色悄悄换模型',
      );
      expect((await secureStore.hasApiKey(provider.id)).valueOrNull, isFalse);
    });

    test('删除不存在的 id 是幂等的（重复点删除不该报错）', () async {
      expect((await container.read(llmProvidersProvider.notifier).remove('nope')).isOk, isTrue);
    });

    test('usableProviders 只给可用项', () async {
      final notifier = container.read(llmProvidersProvider.notifier);
      final provider = (await notifier.importPreset(preset())).valueOrNull!;

      expect(container.read(usableProvidersProvider), isEmpty);

      await notifier.saveApiKey(provider.id, 'sk-test-1234567890');

      expect(container.read(usableProvidersProvider), hasLength(1));
    });
  });

  // ========================================================== 连通性

  group('连通性测试与拉取模型', () {
    test('⚠️ 需要密钥但没配 → 本地就挡下，提示去配密钥（记为 unauthorized）', () async {
      final notifier = container.read(llmProvidersProvider.notifier);
      final provider = (await notifier.importPreset(keyedPreset())).valueOrNull!;

      final result = await notifier.testConnectivity(provider.id);

      expect(result.isErr, isTrue);
      expect(
        result.failureOrNull,
        isA<LlmFailure>().having((f) => f.kind, 'kind', LlmFailureKind.missingApiKey),
      );
      // 这一条是刻意的：密钥没配就没有「发出去试一下」的余地，
      // 真发出去只会拿到一个 401，而用户看到「密钥无效」时手里根本没有密钥。
      expect(adapter.requests, isEmpty, reason: '不该把一个没有凭据的请求发到服务商');
      expect(container.read(llmProvidersProvider).value!.single.lastTestStatus,
          TestStatus.unauthorized);
    });

    test('不需要密钥的服务商（本地推理）→ 无密钥也能探活成功', () async {
      final notifier = container.read(llmProvidersProvider.notifier);
      final provider = (await notifier.importPreset(localPreset())).valueOrNull!;
      adapter.always(
        () => FakeResponses.json(<String, dynamic>{
          'data': <Object>[
            <String, dynamic>{'id': 'qwen3:8b'},
          ],
        }),
      );

      final result = await notifier.testConnectivity(provider.id);

      expect(result.valueOrNull, TestStatus.ok);
      expect(adapter.requests, hasLength(1), reason: '本地服务不该被「密钥」这个前置条件挡住');
      expect(container.read(llmProvidersProvider).value!.single.lastTestStatus, TestStatus.ok);
    });

    test('⚠️ 401 → unauthorized（对用户就是「密钥不对」）', () async {
      final notifier = container.read(llmProvidersProvider.notifier);
      final provider = (await notifier.importPreset(preset())).valueOrNull!;
      // 必须先配上密钥：否则请求根本发不出去，这条用例会「因为错误的原因通过」。
      await notifier.saveApiKey(provider.id, 'sk-test-1234567890');
      adapter.always(
        () => FakeResponses.errorBody(
          <String, dynamic>{
            'error': <String, dynamic>{'message': 'Invalid API key'},
          },
          status: 401,
        ),
      );

      final result = await notifier.testConnectivity(provider.id);

      expect(result.isErr, isTrue);
      expect(adapter.requests, hasLength(1), reason: '401 必须来自服务端，不是本地前置检查');
      expect(
        result.failureOrNull,
        isA<LlmFailure>().having((f) => f.kind, 'kind', LlmFailureKind.unauthorized),
      );
      expect(container.read(llmProvidersProvider).value!.single.lastTestStatus,
          TestStatus.unauthorized);
    });

    test('地址不像地址 → 直接判不可达，连请求都不发', () async {
      final notifier = container.read(llmProvidersProvider.notifier);
      final provider = (await notifier.importPreset(preset())).valueOrNull!;
      await notifier.updateBaseUrl(provider.id, '');

      final result = await notifier.testConnectivity(provider.id);

      expect(result.isErr, isTrue);
      expect(adapter.requests, isEmpty);
      expect(container.read(llmProvidersProvider).value!.single.lastTestStatus,
          TestStatus.unreachable);
    });

    test('拉取模型：合并进列表并把测试结果记为 ok', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      // 派生 provider 只认已加载完的列表，先走一遍启动预热。
      await container.read(llmConfigBootstrapProvider.future);
      final provider = (await providers.importPreset(preset())).valueOrNull!;
      await providers.saveApiKey(provider.id, 'sk-test-1234567890');
      adapter.always(
        () => FakeResponses.json(<String, dynamic>{
          'data': <Object>[
            <String, dynamic>{'id': 'model-a'},
            <String, dynamic>{'id': 'model-b'},
          ],
        }),
      );

      final result = await providers.fetchModels(provider.id);

      expect(result.valueOrNull, 2);
      expect(
        container.read(modelsOfProviderProvider(provider.id)).map((m) => m.modelName),
        <String>['model-a', 'model-b'],
      );
      expect(container.read(llmProvidersProvider).value!.single.lastTestStatus, TestStatus.ok);
    });

    test('拉取失败时也记下失败结论（省用户再点一次「测试」）', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      final provider = (await providers.importPreset(preset())).valueOrNull!;
      await providers.saveApiKey(provider.id, 'sk-test-1234567890');
      adapter.always(() => FakeResponses.errorBody('nope', status: 500));

      final result = await providers.fetchModels(provider.id);

      expect(result.isErr, isTrue);
      expect(container.read(llmProvidersProvider).value!.single.lastTestStatus,
          TestStatus.unreachable);
    });

    test('重复拉取同两份清单 → 第二次新增 0（幂等）', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      await container.read(llmConfigBootstrapProvider.future);
      final provider = (await providers.importPreset(preset())).valueOrNull!;
      await providers.saveApiKey(provider.id, 'sk-test-1234567890');
      adapter.always(
        () => FakeResponses.json(<String, dynamic>{
          'data': <Object>[
            <String, dynamic>{'id': 'model-a'},
          ],
        }),
      );

      expect((await providers.fetchModels(provider.id)).valueOrNull, 1);
      expect((await providers.fetchModels(provider.id)).valueOrNull, 0);
      expect(container.read(modelsOfProviderProvider(provider.id)), hasLength(1));
    });
  });

  // ========================================================== 模型

  group('模型控制器', () {
    test('importSeeds 导入种子模型并播到状态里', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      final provider = (await providers.importPreset(preset())).valueOrNull!;

      final added = await container.read(llmModelsProvider.notifier).importSeeds(provider.id);

      expect(added.valueOrNull, preset().seedModels.length);
      expect(container.read(modelsOfProviderProvider(provider.id)), hasLength(added.valueOrNull!));
    });

    test('删除模型会解掉角色绑定', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      final models = container.read(llmModelsProvider.notifier);
      final roles = container.read(chatRolesProvider.notifier);

      final provider = (await providers.importPreset(preset())).valueOrNull!;
      await models.importSeeds(provider.id);
      final model = container.read(modelsOfProviderProvider(provider.id)).first;
      final role = (await roles.createBlank()).valueOrNull!;
      await roles.upsert(role.copyWith(modelId: model.id));

      expect((await models.remove(model.id)).isOk, isTrue);

      expect(container.read(modelsOfProviderProvider(provider.id)), isNot(contains(model)));
      expect(
        container.read(chatRolesProvider).value!.firstWhere((r) => r.id == role.id).modelId,
        isNull,
      );
    });

    test('setDefault 播到状态里', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      final models = container.read(llmModelsProvider.notifier);
      final provider = (await providers.importPreset(preset())).valueOrNull!;
      await models.importSeeds(provider.id);
      final list = container.read(modelsOfProviderProvider(provider.id));
      final second = list[1];

      await models.setDefault(second.id);

      final updated = container.read(modelsOfProviderProvider(provider.id));
      expect(updated.firstWhere((m) => m.id == second.id).isDefault, isTrue);
      expect(updated.where((m) => m.isDefault), hasLength(1));
    });
  });

  // ========================================================== 角色

  group('角色控制器', () {
    test('内置角色删除被拒（Err 带可操作的提示）', () async {
      await container.read(appBootstrapProvider.future);
      await container.read(chatRolesProvider.future);

      final result =
          await container.read(chatRolesProvider.notifier).remove(BuiltinRoles.keeperId);

      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('复制'));
      expect(container.read(chatRolesProvider).value, hasLength(4));
    });

    test('builtinRoles / customRoles 分开', () async {
      await container.read(appBootstrapProvider.future);
      await container.read(chatRolesProvider.future);
      await container.read(chatRolesProvider.notifier).createBlank();

      expect(container.read(builtinRolesProvider), hasLength(4));
      expect(container.read(customRolesProvider), hasLength(1));
    });

    test('⚠️ 删除正在使用的角色会把「当前选中」清掉', () async {
      await container.read(chatRolesProvider.future);
      final roles = container.read(chatRolesProvider.notifier);
      final mine = (await roles.createBlank()).valueOrNull!;
      container.read(activeRoleIdProvider.notifier).select(mine.id);

      await roles.remove(mine.id);

      expect(container.read(activeRoleIdProvider), isNull);
      expect(container.read(chatRolesProvider).value, isEmpty);
      expect(container.read(activeRoleProvider), isNull, reason: '没有角色时也应为 null，不该指向幽灵');
    });

    test('activeRoleProvider 跟随显式选择', () async {
      await container.read(appBootstrapProvider.future);
      await container.read(chatRolesProvider.future);
      final mine = (await container.read(chatRolesProvider.notifier).createBlank()).valueOrNull!;

      container.read(activeRoleIdProvider.notifier).select(mine.id);

      expect(container.read(activeRoleProvider)!.id, mine.id);
    });
  });

  // ========================================================== 当前选中

  group('当前选中（持久化）', () {
    test('选中后写入 prefs，重建容器能读回', () async {
      container.read(activeModelIdProvider.notifier).select('m1');
      await pumpEventQueue();

      expect(backend.values['llm.activeModelId'], 'm1');

      final reloaded = ProviderContainer.test(
        overrides: [
          prefsStoreProvider.overrideWithValue(PrefsStore(backend: backend, logger: logger)),
        ],
      );
      await reloaded.read(activeModelIdProvider.notifier).ensureLoaded();

      expect(reloaded.read(activeModelIdProvider), 'm1');
    });

    test('选 null = 恢复自动，且把 prefs 里的记录删掉', () async {
      final notifier = container.read(activeModelIdProvider.notifier);
      notifier.select('m1');
      await pumpEventQueue();

      notifier.select(null);
      await pumpEventQueue();

      expect(notifier.state, isNull);
      expect(backend.values.containsKey('llm.activeModelId'), isFalse);
    });

    test('重复选同一个 id 不重复写盘', () async {
      final notifier = container.read(activeModelIdProvider.notifier);
      notifier.select('m1');
      await pumpEventQueue();
      final writes = backend.writeCount;

      notifier.select('m1');

      expect(backend.writeCount, writes);
    });

    test('模型与角色的选择互不串味', () async {
      container.read(activeModelIdProvider.notifier).select('m1');
      container.read(activeRoleIdProvider.notifier).select('r1');
      await pumpEventQueue();

      expect(backend.values['llm.activeModelId'], 'm1');
      expect(backend.values['chat.activeRoleId'], 'r1');
    });
  });

  // ========================================================== 端到端组合

  group('配置 → 可用性（组合）', () {
    test('导入 → 配密钥 → 拉模型 → 当前模型自动就位', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      final provider = (await providers.importPreset(preset())).valueOrNull!;
      await providers.saveApiKey(provider.id, 'sk-test-1234567890');
      // 先把配置读进内存：`activeModelProvider` 是同步派生 provider，
      // 上游还在加载时它只能读到空列表，那会被误判成「没有可用模型」。
      await container.read(llmConfigBootstrapProvider.future);
      adapter.always(
        () => FakeResponses.json(<String, dynamic>{
          'data': <Object>[
            <String, dynamic>{'id': 'model-a'},
          ],
        }),
      );
      await providers.fetchModels(provider.id);

      final active = container.read(activeModelProvider);

      expect(active, isNotNull);
      expect(active!.modelName, 'model-a', reason: '用户没选过时也应当有一个可用的模型');
    });

    test('服务商被停用 → 当前模型回落为空', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      final provider = (await providers.importPreset(preset())).valueOrNull!;
      await providers.saveApiKey(provider.id, 'sk-test-1234567890');
      await container.read(llmConfigBootstrapProvider.future);
      adapter.always(
        () => FakeResponses.json(<String, dynamic>{
          'data': <Object>[
            <String, dynamic>{'id': 'model-a'},
          ],
        }),
      );
      await providers.fetchModels(provider.id);
      expect(container.read(activeModelProvider), isNotNull);

      await providers.setEnabled(provider.id, false);

      expect(container.read(activeModelProvider), isNull);
    });
  });

  // ========================================================== 生命周期

  group('生命周期', () {
    test('⚠️ 容器销毁不会因「生命周期里 ref.read」抛断言', () async {
      // 刻意单独建一个容器：`ProviderContainer.test` 会在 tearDown 里再 dispose
      // 一次，而这里要的正是「手动销毁那一下」把 onDispose 链真的走一遍。
      final local = ProviderContainer(
        overrides: [
          prefsStoreProvider.overrideWithValue(PrefsStore(backend: backend, logger: logger)),
          secureStoreProvider.overrideWithValue(secureStore),
        ],
      );

      await local.read(llmProvidersProvider.notifier).importPreset(preset());
      await local.read(appBootstrapProvider.future);
      local.read(activeModelIdProvider.notifier).select('m1');
      await pumpEventQueue();

      // 若控制器在 onDispose 里 ref.read（或没把仓储引用缓存到 build() 的局部变量），
      // 这里会抛 `Cannot use Ref or modify other providers inside life-cycles/selectors`。
      local.dispose();

      expect(true, isTrue);
    });

    test('仓储写失败时控制器不崩，状态保持上一次的值', () async {
      final providers = container.read(llmProvidersProvider.notifier);
      await providers.importPreset(preset());
      backend.failWrites = true;

      final result = await providers.rename(
        container.read(llmProvidersProvider).value!.single.id,
        '新名字',
      );

      expect(result.isErr, isTrue);
      expect(container.read(llmProvidersProvider).value!.single.name, preset().name);
    });
  });
}
