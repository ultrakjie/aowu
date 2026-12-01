import '../../../core/error/app_failure.dart';
import '../../../core/error/result.dart';
import '../../../core/llm/llm_endpoints.dart';
import '../../../core/llm/llm_provider.dart';
import '../../../core/llm/provider_presets.dart';
import '../../../core/storage/crud_local_repository.dart';
import '../../../core/storage/secure_store.dart';
import '../../../core/utils/id_generator.dart';

/// 服务商配置的本地仓储。
///
/// 复用 `CrudLocalRepository` 的全部能力（JSON 往返、脏数据逐条容错、
/// 写成功才更新缓存、变更广播），这里只补三类「服务商特有」的语义：
///
/// 1. **预置导入是幂等的**（按 `presetId` 去重），因为设置页的「添加」按钮
///    用户会连点，而重复导入应当只是「什么都没发生」。
/// 2. **改地址/密钥必须作废旧测试结果**。旧结果属于旧地址、旧密钥，
///    留着会让用户看到一句属于别处的「连通正常」——这比「未测试」更糟。
/// 3. **副本不带密钥引用**（见 [duplicateWith]）。
final class ProviderRepository extends CrudLocalRepository<LlmProvider> {
  ProviderRepository({required super.prefs, super.logger});

  @override
  String get idPrefix => 'prov';

  @override
  String get storageKey => 'llm.providers';

  @override
  String idOf(LlmProvider item) => item.id;

  @override
  Map<String, dynamic> toJson(LlmProvider item) => item.toJson();

  /// `name` 也要求非空：设置页的列表全是靠名字区分的，
  /// 一个空名字的服务商在界面上是一行点不出所以然的空白。
  @override
  LlmProvider? fromJson(Map<String, dynamic> json) {
    final provider = LlmProvider.fromJson(json);
    if (provider.id.isEmpty || provider.name.isEmpty) return null;
    return provider;
  }

  /// 副本**继承不了密钥**。
  ///
  /// 若照抄 `apiKeyRef`，副本会显示成「已配置」，但它俩指向 SecureStore 里
  /// **同一个键**：用户删掉原件的密钥时副本会静默失效，反之亦然。
  /// 所以副本一律回到「未配置」，让用户显式决定要不要给它配一把新的。
  @override
  LlmProvider duplicateWith(
    LlmProvider source, {
    required String newId,
    String? newName,
  }) =>
      LlmProvider(
        id: newId,
        name: newName ?? '${source.name} 副本',
        baseUrl: source.baseUrl,
        apiKeyRef: '',
        enabled: source.enabled,
        openAiCompatible: source.openAiCompatible,
        requiresApiKey: source.requiresApiKey,
        presetId: source.presetId,
        note: source.note,
        // lastTestedAt / lastTestStatus 同样不带 —— 那是原件的历史。
      );

  // ------------------------------------------------------------ 预置导入

  Future<LlmProvider?> byPresetId(String presetId) async {
    for (final provider in await all()) {
      if (provider.presetId == presetId) return provider;
    }
    return null;
  }

  /// 从预置条目生成一份**尚未落盘**的配置（设置页的「添加」预览用）。
  LlmProvider draftFromPreset(ProviderPreset preset, {String? name, String? baseUrl}) =>
      preset.toProvider(
        id: IdGenerator.prefixed(idPrefix),
        name: name,
        baseUrl: baseUrl,
      );

  /// 导入预置。已导入过（`presetId` 相同）则**原样返回既有条目**，
  ///
  /// 不做「用预置覆盖用户改过的配置」——用户可能已经改过地址或备注，
  /// 覆盖等于把他改的东西悄悄丢掉。要拿最新的预置，先删再加。
  Future<Result<LlmProvider>> importPreset(ProviderPreset preset) async {
    final existing = await byPresetId(preset.id);
    if (existing != null) return Result.ok(existing);

    final created = draftFromPreset(preset);
    final written = await upsert(created);
    return written.fold(Result<LlmProvider>.err, (_) => Result.ok(created));
  }

  // ------------------------------------------------------------ 变更

  /// 手工新建一个**非预置**的服务商配置（尚未落盘）。
  LlmProvider draftCustom({required String name, required String baseUrl}) => LlmProvider(
        id: IdGenerator.prefixed(idPrefix),
        name: name,
        // ⚠️ 必须显式规范化：`LlmProvider` 是 `const` 构造函数，里面调不了函数，
        // 「baseUrl 已规范化」这条只能由创建路径负责（`fromJson`/`copyWith` 已各自处理）。
        baseUrl: LlmEndpoints.normalizeBaseUrl(baseUrl),
      );

  /// 手工新建并落盘。
  ///
  /// 地址先过一次「长得像不像可用地址」的校验：本地推理服务（`http://192.168.1.5:1234/v1`）
  /// 也必须能过，所以校验刻意宽松，只拦明显的手误（例如把整段 curl 粘进来）。
  Future<Result<LlmProvider>> addCustom({
    required String name,
    required String baseUrl,
  }) async {
    final created = draftCustom(name: name, baseUrl: baseUrl);
    if (!created.hasValidBaseUrl) {
      return Result.err(
        StorageFailure('接口地址不像一个可用地址：${created.baseUrl}', key: storageKey),
      );
    }
    final written = await upsert(created);
    return written.fold(Result<LlmProvider>.err, (_) => Result.ok(created));
  }

  /// 可直接用于对话的服务商（启用 + 协议兼容 + 密钥已配）。
  Future<List<LlmProvider>> usable() async =>
      [for (final provider in await all()) if (provider.isUsable) provider];

  Future<Result<LlmProvider>> setEnabled(String id, bool enabled) =>
      updateById(id, (provider) => provider.copyWith(enabled: enabled));

  Future<Result<LlmProvider>> rename(String id, String name) =>
      updateById(id, (provider) => provider.copyWith(name: name));

  /// 改地址。**必然同时作废旧测试结果**（见类文档第 2 条）。
  Future<Result<LlmProvider>> updateBaseUrl(String id, String baseUrl) =>
      updateById(id, (provider) => provider.copyWith(baseUrl: baseUrl).clearedTestResult());

  /// 标记「已为该服务商保存过密钥」。键名由 [SecureStore.storeKeyFor] 推导，
  /// 保证「界面说有」与「实际能读到」用的是同一个字符串。
  Future<Result<LlmProvider>> markApiKeySaved(String id) => updateById(
        id,
        (provider) => provider.withApiKeyRef(SecureStore.storeKeyFor(id)),
      );

  /// 标记「密钥已被清空」。`apiKeyRef` 必须一起清掉，否则界面会一直显示「已配置」。
  Future<Result<LlmProvider>> markApiKeyCleared(String id) =>
      updateById(id, (provider) => provider.withApiKeyRef(''));

  Future<Result<LlmProvider>> recordTest(
    String id,
    TestStatus status, {
    required DateTime at,
  }) =>
      updateById(id, (provider) => provider.withTestResult(status, at: at));

  /// 清掉某服务商的测试结果（用户在别处改了密钥时用）。
  Future<Result<LlmProvider>> clearTestResult(String id) =>
      updateById(id, (provider) => provider.clearedTestResult());
}
