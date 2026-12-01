import 'package:uuid/uuid.dart';

/// 实体 id 生成器。
///
/// 复用点 6 处（见 `docs/04-模块复用矩阵.md` R16）：会话、消息、波形、角色、模型、服务商。
///
/// ## 为什么不用 `DateTime.now().microsecondsSinceEpoch`
///
/// 波形回放与消息流会在一帧内创建多个实体，时间戳会撞号；而撞号的后果
/// （两条消息共用一个 id）是持久化层直接覆盖数据。更不用说多设备同时编辑的将来。
///
/// ## 为什么保留 `timeOrdered` 变体
///
/// 会话列表需要「按创建时间排序」，用 v4 随机 UUID 就得额外存时间戳。
/// v7（时间有序）把时间编进前缀，排序即字符串排序 —— 但**本项目的列表都存了
/// `createdAt`**，所以默认仍用 v4：随机性更强，也不会泄漏创建时间。
abstract final class IdGenerator {
  static const Uuid _uuid = Uuid();

  /// 随机 v4 id。
  static String next() => _uuid.v4();

  /// 带前缀的 id，便于日志与调试时一眼看出实体类型（如 `msg_3f2a...`）。
  static String prefixed(String prefix) => '${prefix}_${_uuid.v4()}';

  /// 时间有序 id（v7）。仅用于确实需要按 id 排序的新实体。
  static String timeOrdered() => _uuid.v7();
}
