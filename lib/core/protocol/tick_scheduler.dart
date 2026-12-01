import 'dart:async';

import '../ble/ble_constants.dart';

/// 100ms 绝对时间对齐调度器。
///
/// ## 为什么不用裸 `Timer.periodic`
///
/// BLE 写入耗时（实测 5–20ms）会累加到周期上，一百个 tick 之后就漂移出好几帧，
/// 波形会被听成「节奏不稳」。
///
/// ## 策略
///
/// - 以 `start()` 时刻为纪元，纪元内第 n 个 tick 的目标时刻是 `纪元 + n × period`（绝对对齐）
/// - 每次只 sleep 到下一个目标时刻，因此写入耗时被自动吸收
/// - 若某次迟到超过一个周期，**跳过**错过的 tick 索引而不是补发
///   （补发会造成强度突刺，比丢一帧危险得多）
/// - [realign] 把纪元重置到当前时刻。长时间挂起（App 切后台再回来）后必须调用，
///   否则目标时刻早已成为过去，会一次性跳掉成百上千个 tick。
///
/// 时钟可注入，因此可用 `fake_async` 做确定性测试。
class TickScheduler {
  TickScheduler({
    required this.onTick,
    this.period = WaveSegmentsPerFrame.frameDuration,
    DateTime Function()? clock,
  }) : _clock = clock ?? DateTime.now {
    if (period <= Duration.zero) {
      throw ArgumentError.value(period, 'period', '调度周期必须为正');
    }
  }

  /// 每次触发回调。
  ///
  /// [tickIndex] 全局单调递增（跨 realign 也不回退），且**跳过错过的索引**，
  /// 因此它可直接作为波形播放位置。
  /// [scheduledAt] 是该 tick 的理想时刻（绝对对齐），用于日志与抖动统计。
  final void Function(int tickIndex, DateTime scheduledAt) onTick;

  final Duration period;

  final DateTime Function() _clock;

  Timer? _timer;
  DateTime? _epoch;

  /// 当前纪元内已走过（或被跳过）的 tick 数。realign 时归零。
  int _epochTicks = 0;

  /// 全局 tick 序号，从 0 开始，`start()` 后每次触发自增。
  int _index = 0;

  double _lastJitterMs = 0;
  int _droppedTicks = 0;

  bool get isRunning => _epoch != null;

  /// 全局 tick 序号。
  int get tickIndex => _index;

  /// 上一次触发的抖动（毫秒）。正值表示迟到。
  double get jitterMs => _lastJitterMs;

  /// 累计被跳过的 tick 数。持续增长说明调度跟不上，应降级为无响应写或降帧。
  int get droppedTicks => _droppedTicks;

  /// 自当前纪元以来的实际耗时。
  Duration get elapsed => _epoch == null ? Duration.zero : _clock().difference(_epoch!);

  void start() {
    if (_epoch != null) return;
    _epoch = _clock();
    _epochTicks = 0;
    _index = 0;
    _droppedTicks = 0;
    _lastJitterMs = 0;
    _scheduleNext();
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _epoch = null;
    _epochTicks = 0;
  }

  /// 把纪元重置到当前时刻（不清零 [tickIndex]，波形播放位置不会被破坏）。
  void realign() {
    if (_epoch == null) return;
    _timer?.cancel();
    _timer = null;
    _epoch = _clock();
    _epochTicks = 0;
    _scheduleNext();
  }

  void _scheduleNext() {
    final epoch = _epoch;
    if (epoch == null) return;

    final target = epoch.add(period * (_epochTicks + 1));
    final now = _clock();
    var delay = target.difference(now);

    if (delay.isNegative) {
      final periodMs = period.inMilliseconds;
      if (periodMs > 0) {
        final missed = (-delay.inMilliseconds) ~/ periodMs;
        if (missed > 0) {
          _droppedTicks += missed;
          _epochTicks += missed;
          _index += missed;
        }
      }
      delay = Duration.zero;
    }

    _timer = Timer(delay, _fire);
  }

  void _fire() {
    _timer = null;
    final epoch = _epoch;
    if (epoch == null) return;

    final scheduledAt = epoch.add(period * (_epochTicks + 1));
    _lastJitterMs = _clock().difference(scheduledAt).inMicroseconds / 1000.0;
    _epochTicks += 1;
    _index += 1;

    onTick(_index, scheduledAt);

    if (_epoch != null) {
      _scheduleNext();
    }
  }
}
