import 'package:dglab/core/ble/safety_config.dart';
import 'package:dglab/core/llm/llm_model.dart';
import 'package:dglab/core/llm/llm_provider.dart';
import 'package:dglab/core/llm/provider_presets.dart';
import 'package:dglab/core/llm/tool_names.dart';
import 'package:dglab/core/logging/app_logger.dart';
import 'package:dglab/core/storage/prefs_store.dart';
import 'package:dglab/features/settings/data/model_repository.dart';
import 'package:dglab/features/settings/data/provider_repository.dart';
import 'package:dglab/features/settings/data/role_repository.dart';
import 'package:dglab/features/settings/domain/chat_role.dart';
import 'package:flutter_test/flutter_test.dart';

import '../../support/fake_prefs_key_value_store.dart';

void main() {
  late FakePrefsKeyValueStore backend;
  late AppLogger logger;
  late PrefsStore prefs;

  setUp(() {
    backend = FakePrefsKeyValueStore();
    logger = AppLogger(capacity: 200);
    prefs = PrefsStore(backend: backend, logger: logger);
  });

  /// 取一个真的带种子模型的预置条目（不硬编码 id，预置目录改了也不会连坐）。
  ProviderPreset presetWithSeeds() =>
      ProviderPresets.all.firstWhere((preset) => preset.hasSeedModels);

  // ============================================================ 服务商

  group('ProviderRepository', () {
    late ProviderRepository repo;

    setUp(() => repo = ProviderRepository(prefs: prefs, logger: logger));
    tearDown(() => repo.dispose());

    test('落盘键名与 id 前缀是约定值（改了等于孤立老用户数据）', () {
      expect(repo.storageKey, 'llm.providers');
      expect(repo.idPrefix, 'prov');
    });

    test('导入预置 → 带 presetId、名字与地址来自预置', () async {
      final preset = presetWithSeeds();
      final result = await repo.importPreset(preset);

      expect(result.isOk, isTrue);
      final provider = result.valueOrNull!;
      expect(provider.presetId, preset.id);
      expect(provider.name, preset.name);
      expect(provider.baseUrl, preset.baseUrl);
      expect(provider.id, startsWith('prov_'));
      expect(provider.apiKeyRef, isEmpty, reason: '导入预置时还没配密钥');
      expect(provider.isUsable, isFalse, reason: '没启用也没密钥时不该直接可用');
    });

    test('⚠️ 重复导入同一预置是幂等的（设置页的按钮用户会连点）', () async {
      final preset = presetWithSeeds();

      final first = await repo.importPreset(preset);
      final second = await repo.importPreset(preset);
      final third = await repo.importPreset(preset);

      expect(second.valueOrNull!.id, first.valueOrNull!.id);
      expect(third.valueOrNull!.id, first.valueOrNull!.id);
      expect(await repo.all(), hasLength(1));
    });

    test('⚠️ 重复导入不覆盖用户改过的地址（要拿最新预置请先删再加）', () async {
      final preset = presetWithSeeds();
      final imported = (await repo.importPreset(preset)).valueOrNull!;
      await repo.updateBaseUrl(imported.id, 'https://my.proxy.example/v1');

      await repo.importPreset(preset);

      expect((await repo.byId(imported.id))!.baseUrl, 'https://my.proxy.example/v1');
    });

    test('手工新建：地址被规范化', () async {
      final result = await repo.addCustom(
        name: '本地推理',
        baseUrl: 'http://192.168.1.5:1234/v1/',
      );

      expect(result.isOk, isTrue);
      expect(result.valueOrNull!.baseUrl, 'http://192.168.1.5:1234/v1');
    });

    test('⚠️ 手工新建：不像地址的输入被拒（例如把整段 curl 粘进来）', () async {
      final result = await repo.addCustom(name: '错的', baseUrl: 'curl https://x');

      expect(result.isErr, isTrue);
      expect(await repo.all(), isEmpty);
    });

    test('⚠️ 副本不带密钥引用（否则副本会「看起来已配置」却与原件共用一把钥匙）', () async {
      final preset = presetWithSeeds();
      final imported = (await repo.importPreset(preset)).valueOrNull!;
      await repo.markApiKeySaved(imported.id);

      final copy = (await repo.duplicate(imported.id)).valueOrNull!;

      expect(copy.apiKeyRef, isEmpty);
      expect(copy.name, '${imported.name} 副本');
      expect(copy.baseUrl, imported.baseUrl);
      expect(copy.presetId, imported.presetId);
      expect(copy.lastTestStatus, isNull, reason: '测试历史属于原件');
    });

    test('密钥引用用 SecureStore 的推导键名，且改密钥会作废旧测试结果', () async {
      final imported = (await repo.importPreset(presetWithSeeds())).valueOrNull!;
      await repo.recordTest(imported.id, TestStatus.ok, at: DateTime.utc(2026, 9, 24));
      expect((await repo.byId(imported.id))!.lastTestStatus, TestStatus.ok);

      final marked = await repo.markApiKeySaved(imported.id);

      final provider = marked.valueOrNull!;
      expect(provider.apiKeyRef, 'llm_apikey_${imported.id}');
      expect(provider.hasApiKey, isTrue);
      expect(
        provider.lastTestStatus,
        isNull,
        reason: '旧结果属于上一把密钥，留着会显示一句属于别处的「连通正常」',
      );
    });

    test('清空密钥引用后 hasApiKey 回到 false', () async {
      final imported = (await repo.importPreset(presetWithSeeds())).valueOrNull!;
      await repo.markApiKeySaved(imported.id);

      final cleared = await repo.markApiKeyCleared(imported.id);

      expect(cleared.valueOrNull!.apiKeyRef, isEmpty);
      expect(cleared.valueOrNull!.hasApiKey, isFalse);
    });

    test('⚠️ 改地址会作废旧测试结果', () async {
      final imported = (await repo.importPreset(presetWithSeeds())).valueOrNull!;
      await repo.recordTest(imported.id, TestStatus.ok, at: DateTime.utc(2026, 9, 24));

      final updated = await repo.updateBaseUrl(imported.id, 'https://other.example/v1');

      expect(updated.valueOrNull!.lastTestStatus, isNull);
      expect(updated.valueOrNull!.lastTestedAt, isNull);
    });

    test('usable() 只给出启用 + 兼容 + 密钥齐备的服务商', () async {
      final imported = (await repo.importPreset(presetWithSeeds())).valueOrNull!;
      expect(await repo.usable(), isEmpty);

      await repo.markApiKeySaved(imported.id);
      expect(await repo.usable(), hasLength(1));

      await repo.setEnabled(imported.id, false);
      expect(await repo.usable(), isEmpty);
    });

    test('改不存在的 id → Err（不是凭空造一条出来）', () async {
      final result = await repo.rename('nope', '新名字');

      expect(result.isErr, isTrue);
      expect(await repo.all(), isEmpty);
    });

    test('name 为空或 id 为空的行读入时被丢弃', () async {
      backend.seed(
        'llm.providers',
        '[{"id":"","name":"没有 id","baseUrl":"https://a.example/v1"},'
            '{"id":"p1","name":"","baseUrl":"https://b.example/v1"},'
            '{"id":"p2","name":"正常","baseUrl":"https://c.example/v1"}]',
      );

      final providers = await repo.all();

      expect(providers, hasLength(1));
      expect(providers.single.id, 'p2');
    });
  });

  // ============================================================ 模型

  group('ModelRepository', () {
    late ModelRepository repo;

    setUp(() => repo = ModelRepository(prefs: prefs, logger: logger));
    tearDown(() => repo.dispose());

    test('落盘键名与 id 前缀是约定值', () {
      expect(repo.storageKey, 'llm.models');
      expect(repo.idPrefix, 'model');
    });

    test('⚠️ 读入时夹紧越界参数（用户可能手改过配置文件）', () async {
      backend.seed(
        'llm.models',
        '[{"id":"m1","providerId":"p1","modelName":"x","temperature":9.9,'
            '"maxTokens":-5,"topP":7,"contextWindow":-1}]',
      );

      final model = (await repo.all()).single;

      expect(model.temperature, LlmModel.maxTemperature);
      expect(model.maxTokens, LlmModel.minMaxTokens);
      expect(model.topP, LlmModel.maxTopP);
      expect(model.contextWindow, 0);
    });

    test('缺 providerId / modelName 的行被丢弃', () async {
      backend.seed(
        'llm.models',
        '[{"id":"m1","providerId":"","modelName":"x"},'
            '{"id":"m2","providerId":"p1","modelName":""},'
            '{"id":"m3","providerId":"p1","modelName":"good"}]',
      );

      expect((await repo.all()).single.id, 'm3');
    });

    test('byProvider 只给该服务商下的', () async {
      await repo.upsertAll(<LlmModel>[
        const LlmModel(id: 'a', providerId: 'p1', modelName: 'a'),
        const LlmModel(id: 'b', providerId: 'p2', modelName: 'b'),
        const LlmModel(id: 'c', providerId: 'p1', modelName: 'c'),
      ]);

      expect((await repo.byProvider('p1')).map((m) => m.id), <String>['a', 'c']);
    });

    test('defaultOf：优先 isDefault，没有则第一条（让对话直接可用）', () async {
      await repo.upsertAll(<LlmModel>[
        const LlmModel(id: 'a', providerId: 'p1', modelName: 'a'),
        const LlmModel(id: 'b', providerId: 'p1', modelName: 'b', isDefault: true),
      ]);

      expect((await repo.defaultOf('p1'))!.id, 'b');

      await repo.setDefault('a');
      expect((await repo.defaultOf('p1'))!.id, 'a');
    });

    test('defaultOf：该服务商没有模型时返回 null', () async {
      expect(await repo.defaultOf('nope'), isNull);
    });

    test('⚠️ setDefault 只在本服务商内互斥（换服务商不该丢掉各自的默认）', () async {
      await repo.upsertAll(<LlmModel>[
        const LlmModel(id: 'a1', providerId: 'p1', modelName: 'a1', isDefault: true),
        const LlmModel(id: 'a2', providerId: 'p1', modelName: 'a2'),
        const LlmModel(id: 'b1', providerId: 'p2', modelName: 'b1', isDefault: true),
      ]);

      await repo.setDefault('a2');

      expect((await repo.byId('a2'))!.isDefault, isTrue);
      expect((await repo.byId('a1'))!.isDefault, isFalse);
      expect(
        (await repo.byId('b1'))!.isDefault,
        isTrue,
        reason: '另一个服务商的默认值不该被波及',
      );
    });

    test('setDefault 不存在的 id → Err', () async {
      expect((await repo.setDefault('nope')).isErr, isTrue);
    });

    test('副本是新 id、不继承 isDefault', () async {
      await repo.upsert(
        const LlmModel(id: 'a', providerId: 'p1', modelName: 'a', isDefault: true, temperature: 0.3),
      );

      final copy = (await repo.duplicate('a')).valueOrNull!;

      expect(copy.id, startsWith('model_'));
      expect(copy.isDefault, isFalse);
      expect(copy.temperature, 0.3, reason: '其余参数照抄 —— 副本的用途是「在这个基础上改」');
      expect(copy.displayName, 'a 副本');
    });

    test('删除某服务商的模型', () async {
      await repo.upsertAll(<LlmModel>[
        const LlmModel(id: 'a', providerId: 'p1', modelName: 'a'),
        const LlmModel(id: 'b', providerId: 'p2', modelName: 'b'),
      ]);

      expect((await repo.removeByProvider('p1')).isOk, isTrue);
      expect((await repo.all()).single.id, 'b');
    });

    test('importSeeds 导入预置种子模型，且重复调用幂等', () async {
      final preset = presetWithSeeds();
      final providers = ProviderRepository(prefs: prefs, logger: logger);
      addTearDown(providers.dispose);
      final provider = (await providers.importPreset(preset)).valueOrNull!;

      final first = await repo.importSeeds(provider);
      final second = await repo.importSeeds(provider);

      expect(first.valueOrNull, preset.seedModels.length);
      expect(second.valueOrNull, 0, reason: '种子 id 是确定性的，连点两次不该得到重复项');
      expect(await repo.byProvider(provider.id), hasLength(preset.seedModels.length));
    });

    test('importSeeds 对「没有预置来源」的服务商返回 0（不是报错）', () async {
      final providers = ProviderRepository(prefs: prefs, logger: logger);
      addTearDown(providers.dispose);
      final custom = (await providers.addCustom(name: '自建', baseUrl: 'https://x.example/v1'))
          .valueOrNull!;

      expect((await repo.importSeeds(custom)).valueOrNull, 0);
    });

    test('⚠️ mergeFetchedNames 只增不删（服务商的 /models 常漏掉推理专用名）', () async {
      await repo.upsert(
        const LlmModel(id: 'keep:me', providerId: 'p1', modelName: 'reasoner-special'),
      );

      final added = await repo.mergeFetchedNames('p1', <String>['gpt-4o', 'claude-3']);

      expect(added.valueOrNull, 2);
      expect((await repo.byProvider('p1')).map((m) => m.modelName), contains('reasoner-special'));
      expect((await repo.byProvider('p1')), hasLength(3));
    });

    test('mergeFetchedNames 重复拉取幂等', () async {
      await repo.mergeFetchedNames('p1', <String>['a', 'b']);
      final second = await repo.mergeFetchedNames('p1', <String>['a', 'b', 'c']);

      expect(second.valueOrNull, 1);
      expect(await repo.byProvider('p1'), hasLength(3));
    });

    test('mergeFetchedNames 空清单 → 0（不误判成「全部要删」）', () async {
      await repo.upsert(const LlmModel(id: 'a', providerId: 'p1', modelName: 'a'));

      expect((await repo.mergeFetchedNames('p1', const <String>[])).valueOrNull, 0);
      expect(await repo.byProvider('p1'), hasLength(1));
    });

    test('手动新增的模型 id 走确定性规则（同一名字不会重复）', () async {
      final first = LlmModel.seedId('p1', 'gpt-4o');

      expect(first, 'seed:p1:gpt-4o');
      expect(LlmModel.seedId('p1', 'gpt-4o'), first);
      expect(LlmModel.seedId('p1', 'gpt-4o-mini'), isNot(first));
    });
  });

  // ============================================================ 角色

  group('RoleRepository', () {
    late RoleRepository repo;

    setUp(() => repo = RoleRepository(prefs: prefs, logger: logger));
    tearDown(() => repo.dispose());

    test('落盘键名与 id 前缀是约定值', () {
      expect(repo.storageKey, 'chat.roles');
      expect(repo.idPrefix, 'role');
    });

    test('首次初始化导入 4 个内置角色，再调一次不再重复', () async {
      final at = DateTime.utc(2026, 9, 24);

      final first = await repo.ensureBuiltins(at: at);
      final second = await repo.ensureBuiltins(at: at);

      expect(first.valueOrNull, 4);
      expect(second.valueOrNull, 0);
      expect(await repo.all(), hasLength(4));
      expect((await repo.all()).every((role) => role.createdAt == at), isTrue);
      expect(await repo.hasBuiltins(), isTrue);
    });

    test('⚠️ 用户改过内置角色后，再启动不会被他自己的修改覆盖', () async {
      await repo.ensureBuiltins(at: DateTime.utc(2026, 9, 24));
      await repo.updateById(
        BuiltinRoles.designerId,
        (role) => role.copyWith(systemPrompt: '我自己改的'),
      );

      await repo.ensureBuiltins(at: DateTime.utc(2026, 9, 25));

      expect((await repo.byId(BuiltinRoles.designerId))!.systemPrompt, '我自己改的');
    });

    test('⚠️ 内置角色拒绝删除（返回 Err 而不是静默不动）', () async {
      await repo.ensureBuiltins(at: DateTime.utc(2026, 9, 24));

      final result = await repo.remove(BuiltinRoles.keeperId);

      expect(result.isErr, isTrue);
      expect(result.failureOrNull!.message, contains('不可删除'));
      expect(await repo.all(), hasLength(4));
    });

    test('restoreBuiltins 把改乱的内置角色还原，且不动自定义角色', () async {
      await repo.ensureBuiltins(at: DateTime.utc(2026, 9, 24));
      await repo.updateById(BuiltinRoles.designerId, (role) => role.copyWith(name: '被我改坏了'));
      final custom = (await repo.createBlank()).valueOrNull!;
      await repo.updateById(custom.id, (role) => role.copyWith(name: '我的角色'));

      await repo.restoreBuiltins(at: DateTime.utc(2026, 9, 25));

      expect((await repo.byId(BuiltinRoles.designerId))!.name, '波形设计师');
      expect((await repo.byId(custom.id))!.name, '我的角色');
    });

    test('复制内置角色 → 副本是自定义角色（可删）', () async {
      await repo.ensureBuiltins(at: DateTime.utc(2026, 9, 24));

      final copy = (await repo.duplicate(BuiltinRoles.companionId)).valueOrNull!;

      expect(copy.isBuiltin, isFalse, reason: '否则副本会被「内置不可删」一起罩住');
      expect(copy.name, '陪练搭档 副本');
      expect(copy.enabledTools, BuiltinRoles.companion.enabledTools);
      expect((await repo.remove(copy.id)).isOk, isTrue);
    });

    test('builtins() / custom() 分开', () async {
      await repo.ensureBuiltins(at: DateTime.utc(2026, 9, 24));
      await repo.createBlank();

      expect(await repo.builtins(), hasLength(4));
      expect(await repo.custom(), hasLength(1));
    });

    test('草稿 id 带 role_ 前缀、名字为空、提示词有模板', () {
      final draft = RoleRepository.draft();

      expect(draft.id, startsWith('role_'));
      expect(draft.name, isEmpty);
      expect(draft.systemPrompt, contains('emergency_stop'));
      expect(draft.isBuiltin, isFalse);
    });

    test('modelId 为空 / 名字为空的行被丢弃；systemPrompt 为空仍保留', () async {
      backend.seed(
        'chat.roles',
        '[{"id":"","name":"没有 id","systemPrompt":"p"},'
            '{"id":"r1","name":"","systemPrompt":"p"},'
            '{"id":"r2","name":"先建了再说","systemPrompt":""}]',
      );

      final roles = await repo.all();

      expect(roles, hasLength(1));
      expect(roles.single.id, 'r2');
      expect(roles.single.systemPrompt, isEmpty);
    });

    test('unbindModel 把指向某模型的角色解绑', () async {
      await repo.ensureBuiltins(at: DateTime.utc(2026, 9, 24));
      final custom = (await repo.createBlank()).valueOrNull!;
      await repo.updateById(custom.id, (role) => role.copyWith(modelId: 'm1'));

      expect((await repo.boundToModel('m1')).single.id, custom.id);

      await repo.unbindModel('m1');

      expect((await repo.byId(custom.id))!.modelId, isNull);
      expect(await repo.boundToModel('m1'), isEmpty);
    });

    test('countBoundToModels 统计影响面（删除服务商前提示用）', () async {
      await repo.createBlank();
      final roles = await repo.all();
      await repo.updateById(roles.first.id, (role) => role.copyWith(modelId: 'm1'));

      expect(await repo.countBoundToModels(<String>['m1', 'm2']), 1);
      expect(await repo.countBoundToModels(<String>['m2']), 0);
      expect(await repo.countBoundToModels(const <String>[]), 0);
    });

    test('白名单在往返后仍然包含强制工具', () async {
      await repo.upsert(
        const ChatRole(
          id: 'r1',
          name: '自定',
          systemPrompt: 'p',
          enabledTools: <String>{ToolNames.playWaveform},
        ),
      );

      final reopened = RoleRepository(prefs: prefs);
      addTearDown(reopened.dispose);

      expect((await reopened.byId('r1'))!.allows(ToolNames.emergencyStop), isTrue);
    });

    test('strengthPolicy 往返保持（auto 不会被读成 inherit）', () async {
      await repo.upsert(
        const ChatRole(
          id: 'r1',
          name: '自定',
          systemPrompt: 'p',
          strengthPolicy: AiStrengthPolicy.confirmAll,
        ),
      );

      final reopened = RoleRepository(prefs: prefs);
      addTearDown(reopened.dispose);

      expect((await reopened.byId('r1'))!.strengthPolicy, AiStrengthPolicy.confirmAll);
    });
  });
}
