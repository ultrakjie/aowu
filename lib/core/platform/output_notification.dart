import 'package:flutter/services.dart';

/// Android 常驻「输出状态」通知的桥接。
///
/// 为什么需要它：BLE 连接与 100ms 帧循环都跑在 Flutter 引擎里。应用退到后台
/// 或锁屏后，没有前台服务的进程随时会被系统回收 —— 表现为「锁屏几分钟回来，
/// 输出自己停了」。前台服务把进程钉在「用户可感知的运行中」，并顺带让用户在
/// 通知栏就能看到当前强度，不必回到应用。
///
/// **永不抛异常**：通知是附加信息，任何平台缺失、权限被拒、后台启动受限
/// 都不该中断输出。调用方因此可以放心地 `unawaited(...)`。
class OutputNotification {
  const OutputNotification._();

  static const MethodChannel _channel = MethodChannel('aowu/output_notification');

  /// 启动前台服务并显示通知。重复调用等价于「复用服务 + 刷新内容」。
  static Future<void> start({required String title, required String text}) =>
      _invoke('start', <String, Object?>{'title': title, 'text': text});

  /// 只更新通知内容（服务已在运行时使用；不会触发前台服务启动限制）。
  static Future<void> update({required String title, required String text}) =>
      _invoke('update', <String, Object?>{'title': title, 'text': text});

  /// 停止前台服务并移除通知。
  static Future<void> stop() => _invoke('stop', const <String, Object?>{});

  static Future<void> _invoke(String method, Map<String, Object?> args) async {
    try {
      await _channel.invokeMethod<void>(method, args);
    } on MissingPluginException {
      // 测试环境、桌面端、iOS 都没有这个通道 —— 静默跳过。
    } on PlatformException {
      // 通知权限被拒、Android 12+ 后台启动受限等：宁可没有通知，也不影响输出。
    }
  }
}
