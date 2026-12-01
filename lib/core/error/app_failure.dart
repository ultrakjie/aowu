/// 统一异常体系。
///
/// 约定：data 层捕获底层异常（PlatformException / DioException / 文件 IO）
/// 并转换为 [AppFailure]，向上只暴露 `Result<T>`，禁止让底层异常穿透到 domain 以上。
sealed class AppFailure {
  const AppFailure(this.message, {this.cause});

  /// 面向用户的中文描述（可直接展示）
  final String message;

  /// 原始异常，仅用于日志
  final Object? cause;
}

/// 蓝牙相关失败：权限、未找到、连接失败、写入超时。
final class BleFailure extends AppFailure {
  const BleFailure(super.message, {super.cause, this.kind = BleFailureKind.unknown});

  final BleFailureKind kind;
}

enum BleFailureKind {
  /// 未授予蓝牙 / 定位权限
  permissionDenied,

  /// 蓝牙适配器关闭
  adapterOff,

  /// 扫描未发现设备
  deviceNotFound,

  /// 连接超时或失败
  connectFailed,

  /// 写入失败或响应超时
  writeFailed,

  /// 连接已断开
  disconnected,

  unknown,
}

/// 协议层失败：帧长不符、取值越界等。
final class ProtocolFailure extends AppFailure {
  const ProtocolFailure(super.message, {super.cause, this.expectedLength, this.actualLength});

  final int? expectedLength;
  final int? actualLength;
}

/// 大模型服务失败。
final class LlmFailure extends AppFailure {
  const LlmFailure(super.message, {super.cause, this.kind = LlmFailureKind.unknown, this.statusCode});

  final LlmFailureKind kind;
  final int? statusCode;
}

enum LlmFailureKind {
  /// 未配置密钥
  missingApiKey,

  /// 401 / 403
  unauthorized,

  /// 429
  rateLimited,

  /// 连接或读取超时
  timeout,

  /// 5xx
  serverError,

  /// 请求体非法
  badRequest,

  /// 模型不支持工具调用
  toolsUnsupported,

  /// 响应无法解析
  malformedResponse,

  /// 用户主动取消
  cancelled,

  unknown,
}

/// 本地存储失败：prefs / 加密存储 / 文件读写。
final class StorageFailure extends AppFailure {
  const StorageFailure(super.message, {super.cause, this.key});
  final String? key;
}

/// 被安全策略拦截或修正。
final class SafetyFailure extends AppFailure {
  const SafetyFailure(super.message, {super.cause, this.kind = SafetyFailureKind.blocked});

  final SafetyFailureKind kind;
}

enum SafetyFailureKind {
  /// 数值越界，已被夹紧（不是拒绝，是修正）
  clamped,

  /// 已被安全策略拒绝执行
  blocked,

  /// 波形会话超时
  sessionExpired,

  /// 用户拒绝了确认
  userDenied,
}
