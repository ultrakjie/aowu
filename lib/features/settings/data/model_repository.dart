import '../../../core/error/app_failure.dart';
import '../../../core/error/result.dart';
import '../../../core/llm/llm_model.dart';
import '../../../core/llm/llm_provider.dart';
import '../../../core/llm/provider_presets.dart';
import '../../../core/storage/crud_local_repository.dart';

/// 模型配置的本地仓储。
///
/// ## `isDefault` 是「每服务商一个」而不是全局唯一
///
/// 换服务商时用户并不想重设默认值（DeepSeek 下我习惯用 `deepseek-chat`，
/// 切到火山方舟我希望它也自动有个默认）。所以 [setDefault] 只在**同一服务商内**
/// 互斥，跨服务商互不影响。全局「当前用哪个」由设置层单独记（`llm.activeModelId`）。
final class ModelRepository extends CrudLocalRepository<LlmModel> {
  ModelRepository({required super.prefs, super.logger});

  @override
  String get idPrefix => 'model';

  @override
  String get storageKey => 'llm.models';

  @override
  String idOf(LlmModel item) => item.id;

  @override
  Map<String, dynamic> toJson(LlmModel item) => item.toJson();

  /// ⚠️ **必须 `clamped()`**：`fromJson` 直接读用户可能手改过的配置文件，
  /// 越界的温度会被服务商 400，而在 100ms 级 BLE 场景里这种失败极易和
  /// 「模型这次没调用工具」混在一起，排查成本极高。
  @override
  LlmModel? fromJson(Map<String, dynamic> json) {
    final model = LlmModel.fromJson(json);
    if (model.id.isEmpty || model.providerId.isEmpty || model.modelName.isEmpty) {
      return null;
    }
    return model.clamped();
  }

  /// 副本不带 `isDefault`，也**不继承** `maxTokens` 之外的手工调参？
  /// —— 不，除 `isDefault` 外全部照抄：副本的用途是「在这个基础上改一改」。
  @override
  LlmModel duplicateWith(LlmModel source, {required String newId, String? newName}) =>
      source.copyWith(
        id: newId,
        displayName: newName ?? '${source.label} 副本',
        isDefault: false,
      );

  // ------------------------------------------------------------ 查询

  Future<List<LlmModel>> byProvider(String providerId) async =>
      [for (final model in await all()) if (model.providerId == providerId) model];

  /// 某服务商下的生效默认模型：优先 `isDefault`，否则取第一条。
  ///
  /// 「否则取第一条」是刻意的：用户刚导入服务商还没有任何默认值时，
  /// 让对话直接可用，而不是逼他去模型列表里点一次「设为默认」。
  Future<LlmModel?> defaultOf(String providerId) async {
    final models = await byProvider(providerId);
    if (models.isEmpty) return null;
    for (final model in models) {
      if (model.isDefault) return model;
    }
    return models.first;
  }

  Future<LlmModel?> byProviderAndName(String providerId, String modelName) async {
    for (final model in await all()) {
      if (model.providerId == providerId && model.modelName == modelName) return model;
    }
    return null;
  }

  /// 全局第一个被标记为默认的模型（跨服务商）。只在没有「当前模型」时兜底。
  Future<LlmModel?> anyDefault() async {
    for (final model in await all()) {
      if (model.isDefault) return model;
    }
    return null;
  }

  // ------------------------------------------------------------ 变更

  /// 设为该服务商下的默认模型（同服务商内互斥，跨服务商互不影响）。
  Future<Result<void>> setDefault(String modelId) async {
    final target = await byId(modelId);
    if (target == null) {
      return Result.err(
        StorageFailure('模型不存在：$modelId', key: storageKey),
      );
    }

    final models = List<LlmModel>.of(await all());
    for (var i = 0; i < models.length; i++) {
      final model = models[i];
      final shouldBeDefault = model.id == modelId;
      // 只动「同一服务商」的其它模型。
      final isSameProvider = model.providerId == target.providerId;
      final next = isSameProvider
          ? model.copyWith(isDefault: shouldBeDefault)
          : model;
      models[i] = next;
    }
    return replaceAll(models);
  }

  /// 删除某服务商下的全部模型（删除服务商时连带）。
  ///
  /// 不删的话，模型列表里会留下 `providerId` 指向一个已不存在的服务商的孤儿项，
  /// 表现为「模型选择页里有一堆用不了的模型」。
  Future<Result<void>> removeByProvider(String providerId) async {
    final models = List<LlmModel>.of(await all());
    final before = models.length;
    models.removeWhere((model) => model.providerId == providerId);
    if (models.length == before) return const Result.ok(null);
    return replaceAll(models);
  }

  // ------------------------------------------------------------ 导入 / 合并

  /// 导入该服务商的预置种子模型。
  ///
  /// 幂等：种子模型 id 用 [LlmModel.seedId]（由 `providerId + modelName` 推导），
  /// 因此连点两次「导入预置模型」不会得到重复项，也不会覆盖用户改过的参数 ——
  /// 同 id 走 `upsertAll` 的语义是「覆盖」，而这里刻意**先过滤掉已存在的**。
  Future<Result<int>> importSeeds(LlmProvider provider) async {
    final presetId = provider.presetId;
    if (presetId == null) return const Result.ok(0);
    final preset = ProviderPresets.byId(presetId);
    if (preset == null || !preset.hasSeedModels) return const Result.ok(0);

    final existing = <String>{for (final model in await byProvider(provider.id)) model.id};
    final fresh = <LlmModel>[
      for (final model in preset.toSeedModels(provider.id))
        if (!existing.contains(model.id)) model,
    ];
    if (fresh.isEmpty) return const Result.ok(0);

    final written = await upsertAll(fresh);
    return written.fold(Result<int>.err, (_) => Result.ok(fresh.length));
  }

  /// 把「拉取到的模型名清单」合并进来。
  ///
  /// 三条规则：
  /// 1. **已有模型一律保留**（哪怕不在清单里）——服务商的 `/models` 常常漏掉
  ///    推理专用模型名或接入点 ID，照着清单删会把用户配好的东西删掉。
  /// 2. 新名字以**确定性 id** 建（`seed:provider:name`），因此反复拉取不会重复。
  /// 3. 返回「新增了几个」，让设置页能给出诚实的反馈（而不是永远说「成功」）。
  Future<Result<int>> mergeFetchedNames(String providerId, List<String> modelNames) async {
    if (modelNames.isEmpty) return const Result.ok(0);

    final existing = <String>{for (final model in await byProvider(providerId)) model.id};
    final fresh = <LlmModel>[
      for (final name in modelNames)
        if (!existing.contains(LlmModel.seedId(providerId, name)))
          LlmModel(
            id: LlmModel.seedId(providerId, name),
            providerId: providerId,
            modelName: name,
          ),
    ];
    if (fresh.isEmpty) return const Result.ok(0);

    final written = await upsertAll(fresh);
    return written.fold(Result<int>.err, (_) => Result.ok(fresh.length));
  }
}
