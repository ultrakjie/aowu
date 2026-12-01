import 'package:flutter/foundation.dart';

import '../../../core/ble/ble_constants.dart';
import '../../../core/protocol/b0_frame_composer.dart';
import '../../../core/protocol/waveform_models.dart';

/// 波形播放器：把一条 [WavePattern] 按 100ms 一帧推给 `B0FrameComposer`。
///
/// ## 它只做三件事
///
/// 1. **位置推进**：位置只在 [onFrameSent] 里前进 —— 也就是**只有帧真的写出去了**才算播过。
///    被安全覆盖抢占时帧并未使用本源的意图，此时不推进，否则波形会「凭空跳过一段」。
/// 2. **循环**：[loopCount] 为 0 表示无限循环（由 [SafetyGuard] 的会话超时兜底）。
/// 3. **频道独立停止**：停掉 A 通道后 B 继续播 —— 单通道驱动是常用玩法，
///    停一个通道必须能停得掉，且不能连带停掉另一个。
///
/// ## 抢占由持有者负责，不在这里
///
/// 「同一时刻只允许一个播放器」是**全局约束**，而播放器自身看不到全局。
/// 因此抢占逻辑在 `WavePlaybackController` 里（后启动者停掉前者并顶替其注册）。
/// 本类提供 [preempt] 只是为了让「被抢占」与「自然播完」在状态上可区分 ——
/// 两者对用户的含义完全不同（一个是被别的波形顶掉，一个是放完了）。
class WavePlayer implements B0IntentSource {
  WavePlayer({
    required this.pattern,
    this.loopCount = 1,
    Set<ChannelId>? stoppedChannels,
    this.onProgress,
  }) : _stopped = <ChannelId>{...?stoppedChannels};

  final WavePattern pattern;

  /// 播放遍数。0 表示无限循环（直到被停、被抢占或会话超时）。
  final int loopCount;

  /// 每次「帧被写出」后的回调：`(position, loopsDone, isFinished)`。
  ///
  /// 由持有者用来推进 UI 进度与在播完后注销自己。刻意做成回调而不是流：
  /// 它必须与帧发送**同步**发生，晚一个微任务就可能让进度条与体感错位。
  final void Function(WavePlayer player)? onProgress;

  final Set<ChannelId> _stopped;

  int _position = 0;
  int _loopsDone = 0;
  bool _finished = false;
  bool _preempted = false;
  bool _paused = false;

  @override
  B0IntentPriority get priority => B0IntentPriority.wave;

  /// 当前帧下标（下一帧将要送出的位置）。
  int get position => _position;

  /// 已完整播完的遍数。
  int get loopsDone => _loopsDone;

  bool get isFinished => _finished;

  bool get wasPreempted => _preempted;

  /// 是否处于暂停（位置保留，但不贡献波形帧）。
  bool get isPaused => _paused;

  bool get isInfinite => loopCount <= 0;

  bool get isEmpty => pattern.frames.isEmpty;

  Set<ChannelId> get stoppedChannels => Set<ChannelId>.unmodifiable(_stopped);

  bool isChannelActive(ChannelId id) => !_stopped.contains(id);

  /// 暂停：停止贡献波形，**位置保留**。
  ///
  /// 为什么不是 `stop()` + 重新 `play()`：那会回到第一帧，
  /// 用户点「继续」时听到的是「又从头开始」—— 与「暂停」这个词的承诺不符。
  ///
  /// 注意：强度归零与租约释放**不在本类**做。播放器只知道自己这一路意图，
  /// 而「暂停整个输出」是会话级动作（见 `WavePlaybackController.pause`）。
  void pause() {
    if (_paused || _finished) return;
    _paused = true;
    _notify();
  }

  /// 恢复：从 paused 时的位置继续。
  void resume() {
    if (!_paused) return;
    _paused = false;
    _notify();
  }

  /// 进度（0–1）。无限循环时用当前遍的进度。
  double get progress {
    if (pattern.frames.isEmpty) return 1;
    return (_position / pattern.frames.length).clamp(0.0, 1.0);
  }

  @override
  B0Intent? contribute(int tickIndex, DateTime at) {
    // 暂停时**不贡献任何意图**：合成器会回落到强度源（已归零），
    // 因此设备输出为零，但播放位置停在这一帧 —— 继续时接得上。
    if (_paused) return null;
    if (_finished || _stopped.length == ChannelId.values.length || isEmpty) return null;
    return B0Intent(wave: _frameAt(_position));
  }

  @override
  void onFrameSent(int tickIndex) {
    if (_finished || isEmpty) return;
    _position += 1;
    if (_position < pattern.frames.length) {
      _notify();
      return;
    }

    _loopsDone += 1;
    final exhausted = !isInfinite && _loopsDone >= loopCount;
    if (exhausted) {
      _position = pattern.frames.length;
      _finished = true;
    } else {
      _position = 0;
    }
    _notify();
  }

  /// 立即停止（播完/被停/断线共用）。
  void stop() {
    if (_finished) return;
    _finished = true;
    _notify();
  }

  /// 被另一个播放器顶替。语义上区别于 [stop]，便于日志与 UI 措辞。
  void preempt() {
    if (_finished) return;
    _preempted = true;
    _finished = true;
    _notify();
  }

  /// 停止单通道：该通道从下一帧起静音，另一通道不受影响。
  void stopChannel(ChannelId id) {
    if (_stopped.add(id)) _notify();
  }

  /// 恢复单通道。
  void resumeChannel(ChannelId id) {
    if (_stopped.remove(id)) _notify();
  }

  /// 回到起点重新播（用户点「重播」）。
  void restart() {
    _position = 0;
    _loopsDone = 0;
    _finished = false;
    _preempted = false;
    _paused = false;
    _notify();
  }

  WaveFrame _frameAt(int index) {
    var frame = pattern.frames[index.clamp(0, pattern.frames.length - 1)];
    for (final id in _stopped) {
      frame = frame.withChannel(id, ChannelBuffer.muted);
    }
    return frame;
  }

  void _notify() => onProgress?.call(this);

  @override
  String toString() => 'WavePlayer(${pattern.name}, $_position/${pattern.frames.length}, '
      'loops: $_loopsDone/$loopCount, finished: $_finished)';
}

/// 播放位置快照，供 UI 展示进度。
///
/// 10Hz 变化是**设计如此**（它描述的就是 100ms 粒度的时间轴）。
/// 只关心「在播什么/是否结束」的地方请用 `select` 取出单个字段，
/// 不要整体 watch —— 否则每秒会重建十次。
@immutable
class WavePlaybackState {
  const WavePlaybackState({
    this.patternId,
    this.name,
    this.frameCount = 0,
    this.position = 0,
    this.loopCount = 1,
    this.isFinished = true,
    this.isInfinite = false,
    this.isPaused = false,
    this.stoppedChannels = const <ChannelId>{},
    this.revision = 0,
  });

  static const WavePlaybackState idle = WavePlaybackState();

  final String? patternId;
  final String? name;
  final int frameCount;
  final int position;
  final int loopCount;
  final bool isFinished;
  final bool isInfinite;

  /// 已暂停（位置保留，等待继续）。
  final bool isPaused;

  final Set<ChannelId> stoppedChannels;

  /// 每次位置/状态变化自增，供 `select` 做粗粒度订阅。
  final int revision;

  bool get isPlaying => !isFinished && patternId != null;

  bool get hasPattern => patternId != null;

  double get progress => frameCount == 0 ? 0 : (position / frameCount).clamp(0.0, 1.0);

  /// 已播时长。
  Duration get elapsed =>
      Duration(milliseconds: position * WaveSegmentsPerFrame.frameDuration.inMilliseconds);

  static WavePlaybackState of(WavePlayer player, {required int revision}) => WavePlaybackState(
        patternId: player.pattern.id,
        name: player.pattern.name,
        frameCount: player.pattern.frames.length,
        position: player.position,
        loopCount: player.loopCount,
        isFinished: player.isFinished,
        isInfinite: player.isInfinite,
        isPaused: player.isPaused,
        stoppedChannels: player.stoppedChannels,
        revision: revision,
      );

  @override
  bool operator ==(Object other) =>
      other is WavePlaybackState &&
      other.patternId == patternId &&
      other.name == name &&
      other.frameCount == frameCount &&
      other.position == position &&
      other.loopCount == loopCount &&
      other.isFinished == isFinished &&
      other.isInfinite == isInfinite &&
      other.isPaused == isPaused &&
      setEquals(other.stoppedChannels, stoppedChannels) &&
      other.revision == revision;

  @override
  int get hashCode => Object.hash(
        patternId,
        name,
        frameCount,
        position,
        loopCount,
        isFinished,
        isInfinite,
        isPaused,
        Object.hashAll(stoppedChannelKeys),
        revision,
      );

  /// `Set` 的 hash 必须按**排序后**的内容算，否则两个内容相同的集合可能得到不同 hash
  /// （`Set` 的迭代顺序不保证稳定），从而让 Riverpod 的 `==` 过滤误判成变化。
  List<String> get stoppedChannelKeys {
    final keys = stoppedChannels.map((c) => c.name).toList()..sort();
    return keys;
  }

  @override
  String toString() => 'WavePlaybackState($name, $position/$frameCount, '
      '${isFinished ? '已结束' : '播放中'})';
}
