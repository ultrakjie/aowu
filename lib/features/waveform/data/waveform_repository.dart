import '../../../core/protocol/waveform_models.dart';
import '../../../core/storage/crud_local_repository.dart';

/// 「我的波形」持久化仓储（P4 预留的 4 个 `CrudLocalRepository` 复用点之一，
/// 2026-10-08 随「对话波形预览 + 保存」功能补齐）。
///
/// 波形数据量级：一条 300 帧波形 ≈ 15KB JSON —— 走 prefs 的 json list
/// 足够（与角色 / 服务商同量级）。
class WaveformRepository extends CrudLocalRepository<WavePattern> {
  WaveformRepository({required super.prefs});
  @override
  String get idPrefix => 'wave';

  @override
  String get storageKey => 'waveform.library';

  @override
  String idOf(WavePattern item) => item.id;

  @override
  Map<String, dynamic> toJson(WavePattern item) => item.toJson();

  @override
  WavePattern? fromJson(Map<String, dynamic> json) => WavePattern.fromJson(json);

  @override
  WavePattern duplicateWith(WavePattern source, {required String newId, String? newName}) {
    final base = source.createdAt ?? DateTime.now();
    return source.copyWith(
      id: newId,
      name: newName ?? '${source.name} 副本',
      createdAt: base,
    );
  }
}
