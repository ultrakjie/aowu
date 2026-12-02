import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/platform/output_notification.dart';
import '../features/device/providers/manual_control_controller.dart';
import '../features/waveform/domain/wave_player.dart';
import '../features/waveform/providers/waveform_providers.dart';
import 'device_link_providers.dart';

/// 把「设备正在输出什么」同步到 Android 常驻通知。
///
/// ## 为什么启动条件是「已连接」而不是「正在输出」
///
/// 前台服务的价值是**保活**，而需要保活的是「连接与帧循环」这件事 ——
/// 即使当前强度是 0，只要连着就要维持进程，否则用户切回来时连接已经断了。
/// 内容里的「待命」就是为这个状态准备的。
///
/// ## 为什么更新节流到 1Hz
///
/// 强度每秒变十次，通知也每秒刷十次会被系统限流（严重时抛
/// RemoteServiceException，通知直接卡住不动）。1Hz 已经完全够看，
/// 且文本没变时直接跳过，连一次 notify 都不发。
class OutputNotificationSync extends Notifier<int> {
  Timer? _ticker;
  bool _running = false;
  String _lastTitle = '';
  String _lastText = '';

  @override
  int build() {
    // 只在连接状态变化时启停服务；内容变化靠 1Hz 轮询读取。
    ref.listen(deviceLinkProvider, (_, _) => _evaluate());

    ref.onDispose(() {
      _ticker?.cancel();
      if (_running) unawaited(OutputNotification.stop());
    });

    // 首帧可能已经连上（演示模式自动连接），主动判一次。
    Future<void>.microtask(_evaluate);
    return 0;
  }

  void _evaluate() {
    final connected = ref.read(deviceLinkProvider).isConnected;

    if (!connected) {
      if (!_running) return;
      _running = false;
      _ticker?.cancel();
      _ticker = null;
      unawaited(OutputNotification.stop());
      return;
    }

    if (_running) return;
    _running = true;
    _lastTitle = _composeTitle();
    _lastText = _composeText();
    unawaited(OutputNotification.start(title: _lastTitle, text: _lastText));
    _ticker = Timer.periodic(const Duration(seconds: 1), (_) => _tick());
  }

  void _tick() {
    final title = _composeTitle();
    final text = _composeText();
    if (title == _lastTitle && text == _lastText) return;
    _lastTitle = title;
    _lastText = text;
    unawaited(OutputNotification.update(title: title, text: text));
  }

  String _composeTitle() {
    final manual = ref.read(manualControlProvider);
    if (manual.isEmergencyStopped) return 'AOWU · 已急停';
    if (_playback().isPlaying) return 'AOWU · 正在输出';
    return 'AOWU · 已连接';
  }

  String _composeText() {
    final manual = ref.read(manualControlProvider);
    if (manual.isEmergencyStopped) return '输出为 0，需在应用内解除急停';

    final parts = <String>['A ${manual.actualA}', 'B ${manual.actualB}'];
    final playback = _playback();

    if (playback.isPlaying) {
      final phase = playback.isPaused ? '已暂停' : '播放中';
      parts.add('${playback.name ?? '波形'} · $phase');
    } else if (manual.actualA + manual.actualB == 0) {
      parts.add('待命');
    }

    return parts.join(' · ');
  }

  WavePlaybackState _playback() => ref.read(wavePlaybackProvider);
}

/// 保活入口：在应用根部 `ref.watch` 一次即可（见 `app.dart`）。
final outputNotificationSyncProvider = NotifierProvider<OutputNotificationSync, int>(
  OutputNotificationSync.new,
  retry: (_, _) => null,
);
