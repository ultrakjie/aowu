import '../../../core/error/app_failure.dart';
import '../../../core/error/result.dart';
import '../../../core/storage/crud_local_repository.dart';
import '../domain/chat_role.dart';

/// 角色配置的本地仓储。
final class RoleRepository extends CrudLocalRepository<ChatRole> {
  RoleRepository({required super.prefs, super.logger});

  @override
  String get idPrefix => 'role';

  @override
  String get storageKey => 'chat.roles';

  @override
  String idOf(ChatRole item) => item.id;

  @override
  Map<String, dynamic> toJson(ChatRole item) => item.toJson();

  /// `name` 必填（列表全靠它区分）；`systemPrompt` **允许为空** ——
  /// 用户可能先建个角色、回头再填人设，此时拦住整条记录会让刚建的角色凭空消失。
  @override
  ChatRole? fromJson(Map<String, dynamic> json) {
    final role = ChatRole.fromJson(json);
    if (role.id.isEmpty || role.name.isEmpty) return null;
    return role;
  }

  /// 副本**一定是自定义角色**（`isBuiltin: false`）——
  /// 否则「内置角色不可删」的保护会把这个副本一起罩住，用户删不掉自己的角色。
  @override
  ChatRole duplicateWith(ChatRole source, {required String newId, String? newName}) =>
      source.copyWith(
        id: newId,
        name: newName ?? BuiltinRoles.copyName(source.name),
        isBuiltin: false,
        createdAt: DateTime.now(),
        // modelId 刻意保留：副本通常是想「换个模型再试一次」，
        // 但如果源角色绑了模型，继承它更符合「复制」的直觉。
      );

  // ------------------------------------------------------------ 内置角色

  /// ⚠️ **内置角色拒绝删除**：返回 `Err` 而不是静默不动。
  ///
  /// 静默失败会让用户以为删掉了，回头发现还在（然后开始怀疑是不是自己记错了）。
  /// 这条约束放在数据层而不是控制器：内置角色「不可删」是**数据不变量**，
  /// 任何将来新增的删除路径（批量清理、导入覆盖）都该被它挡住。
  /// 用户改乱了内置角色，正确的出口是 [restoreBuiltins]，不是删掉。
  @override
  Future<Result<void>> remove(String id) async {
    final role = await byId(id);
    if (role != null && role.isBuiltin) {
      return Result.err(
        StorageFailure('内置角色不可删除，可以「复制」出一个自己的版本再改', key: storageKey),
      );
    }
    return super.remove(id);
  }

  /// 首次启动导入内置角色。
  ///
  /// 幂等且**不回写**：已存在的 id 一律跳过，所以用户在设置页改过内置角色的
  /// 提示词之后，下次启动不会被他自己的修改覆盖掉。
  ///
  /// 返回「新增了几个」（0 表示已经有过了）。
  Future<Result<int>> ensureBuiltins({required DateTime at}) async {
    final existing = <String>{for (final role in await all()) role.id};
    final fresh = <ChatRole>[
      for (final role in BuiltinRoles.seeded(at: at))
        if (!existing.contains(role.id)) role,
    ];
    if (fresh.isEmpty) return const Result.ok(0);

    final written = await upsertAll(fresh);
    return written.fold(Result<int>.err, (_) => Result.ok(fresh.length));
  }

  /// 是否已经导入过内置角色（判断「首次启动」用）。
  Future<bool> hasBuiltins() async {
    final ids = <String>{for (final role in await all()) role.id};
    return BuiltinRoles.all.any((role) => ids.contains(role.id));
  }

  /// 把内置角色恢复出厂（用户改乱了提示词时的逃生口）。
  ///
  /// 用 `upsertAll` 覆盖，**不动自定义角色**。
  Future<Result<void>> restoreBuiltins({required DateTime at}) =>
      upsertAll(BuiltinRoles.seeded(at: at));

  // ------------------------------------------------------------ 查询

  Future<List<ChatRole>> builtins() async =>
      [for (final role in await all()) if (role.isBuiltin) role];

  Future<List<ChatRole>> custom() async =>
      [for (final role in await all()) if (!role.isBuiltin) role];

  /// 新建一个空白角色的草稿（尚未落盘）。
  static ChatRole draft() => ChatRole(
        id: BuiltinRoles.newId(),
        name: '',
        systemPrompt: BuiltinRoles.blankTemplate,
      );

  /// 新建并落盘一个空白角色草稿（设置页的「＋」按钮）。
  ///
  /// 一建就先落盘、再让用户去编辑：否则用户填了一半退出去，
  /// 那些输入会连同草稿一起消失（没有草稿箱的产品里，这是最惹人烦的一类丢失）。
  Future<Result<ChatRole>> createBlank() async {
    final draft = RoleRepository.draft();
    final written = await upsert(draft);
    return written.fold(Result<ChatRole>.err, (_) => Result.ok(draft));
  }

  /// 列出引用了某模型 / 某服务商的角色，供「删除前提示影响面」用。
  ///
  /// 删除模型时若仍有角色绑着它，直接删会让那些角色静默回落到默认模型 ——
  /// 用户不会知道自己的角色什么时候换的脑子。所以先问一句。
  Future<List<ChatRole>> boundToModel(String modelId) async =>
      [for (final role in await all()) if (role.modelId == modelId) role];

  /// 把指向某模型的绑定解掉（删除模型时连带，避免悬空 id）。
  Future<Result<void>> unbindModel(String modelId) async {
    final roles = List<ChatRole>.of(await all());
    var changed = false;
    for (var i = 0; i < roles.length; i++) {
      if (roles[i].modelId != modelId) continue;
      roles[i] = roles[i].copyWith(modelId: null);
      changed = true;
    }
    if (!changed) return const Result.ok(null);
    return replaceAll(roles);
  }

  /// 统计「该服务商下有多少模型被角色绑定」，删除服务商前提示用。
  Future<int> countBoundToModels(Iterable<String> modelIds) async {
    final ids = modelIds.toSet();
    if (ids.isEmpty) return 0;
    var count = 0;
    for (final role in await all()) {
      final bound = role.modelId;
      if (bound != null && ids.contains(bound)) count++;
    }
    return count;
  }
}
