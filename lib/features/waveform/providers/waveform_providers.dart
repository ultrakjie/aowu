import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../../core/ble/ble_connection_manager.dart';
import '../../../core/ble/ble_transport.dart';
import '../../../core/ble/safety_guard.dart';
import '../../../core/logging/log_entry.dart';
import '../../../core/protocol/waveform_models.dart';
import '../../../providers/app_providers.dart';
import '../data/builtin_waveforms.dart';
import '../data/waveform_repository.dart';
import '../domain/wave_player.dart';
import '../domain/waveform_synthesizer.dart';

/// 内置波形对应的 `WavePattern`，**只构造一次**。
///
/// 每次重建都重新合成会让列表滚动时反复分配（12–23 帧 × N 条），
/// 而它们是纯常量数据 —— 没有理由重复算。
final builtinWaveformPatternsProvider = Provider<Map<BuiltinWaveform, WavePattern>>((ref) {
  return <BuiltinWaveform, WavePattern>{
    for (final waveform in BuiltinWaveform.values) waveform: WaveformSynthesizer.fromBuiltin(waveform).pattern,
  };
});

/// 「我的波形」持久化仓储（P4 预留复用点）。
final waveformRepositoryProvider = Provider<WaveformRepository>((ref) {
  return WaveformRepository(prefs: ref.watch(prefsStoreProvider));
});

/// 「我的波形」库。**已持久化**（`WaveformRepository`，2026-10-08 补齐）。
///
/// ## 读写模型
///
/// - **读**：`build()` 返回空列表，由 [WaveformLibraryController.ensureLoaded]
///   （app bootstrap 调用）异步从仓储灌入 —— `build()` 必须同步返回，
///   在里面 await 会让首帧被磁盘 IO 拖住。
/// - **写**：内存先行（UI 即时反馈），随后 `unawaited` 落盘；落盘成功后
///   仓储的 `onChanged` 同步回调会用权威快照再刷一次 state（约定见
///   `CrudLocalRepository` 头部：不要用 `watch()` 流喂 Riverpod）。
/// - 落盘失败只记日志不打断 UI —— 内存态已经生效，重启后丢失的是
///   「刚才那一次保存」，不是整个库。
class WaveformLibraryController extends Notifier<List<WavePattern>> {
  WaveformRepository? _repo;
  bool _loaded = false;

  @override
  List<WavePattern> build() {
    _repo = ref.read(waveformRepositoryProvider);
    // 同步回调喂状态（约定）；onDispose 置空，防「写已销毁的 notifier」。
    _repo!.onChanged = (items) {
      if (ref.mounted) state = List<WavePattern>.unmodifiable(items);
    };
    ref.onDispose(() => _repo?.onChanged = null);
    return const <WavePattern>[];
  }

  /// 从仓储灌入。幂等；由 app bootstrap 与保存动作调用。
  Future<void> ensureLoaded() async {
    if (_loaded) return;
    _loaded = true;
    final items = await _repo!.all();
    if (!ref.mounted) return;
    state = List<WavePattern>.unmodifiable(items);
  }

  /// 保存。内存即时更新；返回的 Future 在**落盘完成**后结束 ——
  /// 调用方可以不 await（UI 即时反馈），但测试与「保存后立即做别的事」
  /// 的场景可以等它，避免「读盘还没写完」的时序竞态。
  Future<void> add(WavePattern pattern) async {
    // 同 id 覆盖：从 AI 结果「另存为」时可能重复点击。
    final next = <WavePattern>[pattern, ...state.where((p) => p.id != pattern.id)];
    state = List<WavePattern>.unmodifiable(next);
    final repo = _repo;
    if (repo == null) return;
    final result = await repo.upsert(pattern);
    result.fold(
      (failure) =>
          ref.read(appLoggerProvider).warn(LogTags.storage, '波形库保存失败：${failure.message}'),
      (_) {},
    );
  }

  /// 删除。语义同 [add]：内存即时 + 可等待落盘。
  Future<void> remove(String id) async {
    state = List<WavePattern>.unmodifiable(state.where((p) => p.id != id));
    final repo = _repo;
    if (repo == null) return;
    final result = await repo.remove(id);
    result.fold(
      (failure) =>
          ref.read(appLoggerProvider).warn(LogTags.storage, '波形库删除失败：${failure.message}'),
      (_) {},
    );
  }

  /// 改名。语义同 [add]。
  Future<void> rename(String id, String name) async {
    state = List<WavePattern>.unmodifiable([
      for (final pattern in state)
        if (pattern.id == id) pattern.copyWith(name: name) else pattern,
    ]);
    final repo = _repo;
    if (repo == null) return;
    final result = await repo.updateById(id, (pattern) => pattern.copyWith(name: name));
    result.fold(
      (failure) =>
          ref.read(appLoggerProvider).warn(LogTags.storage, '波形库改名失败：${failure.message}'),
      (_) {},
    );
  }

  void clear() {
    state = const <WavePattern>[];
    final repo = _repo;
    if (repo == null) return;
    unawaited(repo.replaceAll(const <WavePattern>[]));
  }

  WavePattern? byId(String id) {
    for (final pattern in state) {
      if (pattern.id == id) return pattern;
    }
    return null;
  }
}

final waveformLibraryProvider =
    NotifierProvider<WaveformLibraryController, List<WavePattern>>(
  WaveformLibraryController.new,
  retry: (_, _) => null,
);

/// 波形播放控制器。
///
/// ## 为什么播放状态必须放在 app 级而不是页面里
///
/// 波形播放是**对设备的持续输出**，它的生命周期绝不能跟着页面走：
/// 「切到聊天页看 AI 说了什么」时波形必须继续。
/// 因此本控制器是 keepAlive（Riverpod 3.x 的默认行为），
/// 持有 [WavePlayer] 的唯一引用，并把注册/注销收敛在 `play` / `stop` 两处。
///
/// ## 断线即停
///
/// 断线后**不自动续播**：即使重连成功，也要等用户再点一次。
/// 理由是「刚才在播」与「现在继续出」之间隔了一次链路中断，
/// 而中断期间的设备状态是未知的（可能被别的 App 连走过）。
/// 这类「不把旧意图自动恢复」的处理，与急停不随重连自动解除是同一条原则。
class WavePlaybackController extends Notifier<WavePlaybackState> {
  WavePlayer? _player;
  int _revision = 0;
  bool _disposed = false;
  StreamSubscription<ConnectionStatus>? _statusSub;

  /// 当前连接管理器。
  ///
  /// ⚠️ **必须在 `build()` 里缓存下来，不能在 `ref.onDispose` 里 `ref.read`**：
  /// Riverpod 3.x 明确禁止在生命周期回调（dispose / listen / selector）里读或写其他
  /// provider，会直接抛断言。而 `onDispose` 又必须把播放器从合成器注销掉
  /// （否则留下一个永不产出意图的僵尸源），所以引用只能提前拿在手里。
  BleConnectionManager? _manager;

  @override
  WavePlaybackState build() {
    final manager = ref.read(bleConnectionManagerProvider);
    _manager = manager;
    _statusSub = manager.statusChanges.listen(_onConnectionChanged);

    // 管理器被整体替换（切演示模式、provider 重建）时，旧合成器随之废弃，
    // 我们的注册也就不复存在 —— 此时必须停播，否则状态会指向一个不再输出的播放器。
    ref.listen<BleConnectionManager>(
      bleConnectionManagerProvider,
      (previous, next) {
        if (!identical(previous, next)) stop(reason: '连接管理器已重建');
      },
    );

    ref.onDispose(() {
      _disposed = true;
      unawaited(_statusSub?.cancel());
      _statusSub = null;
      _detach();
    });

    return WavePlaybackState.idle;
  }

  WavePlayer? get player => _player;

  /// 读取管理器并顺手刷新缓存（`_detach` 不能读 provider，只能靠这里喂）。
  BleConnectionManager _readManager() {
    final manager = ref.read(bleConnectionManagerProvider);
    _manager = manager;
    return manager;
  }

  /// 播放一条波形。**后启动者抢占前者**（同一时刻只允许一个播放器）。
  ///
  /// 抢占的必要性来自 `B0FrameComposer` 的语义：两个波形源同时注册时，
  /// 只有一个能占用 `wave` 字段，另一个的意图会被静默丢弃 ——
  /// 那意味着「第二条波形明明点了但没反应，只是第一条播完了才轮到」。
  /// 显式抢占让行为变成可预期的「新的一条立刻生效」。
  ///
  /// [holdFor] 是本次申请的持续时长（长时输出）：非 null 时波形**循环**播放，
  /// 直到授权用完或用户停止。返回实际授予的租约 —— 调用方要把
  /// 「真实批了多少」回填给模型，否则模型会以为它拿到了自己申请的长度。
  SessionGrant play(WavePattern pattern, {int loopCount = 1, Duration? holdFor}) {
    if (pattern.frames.isEmpty) {
      return const SessionGrant.denied('波形为空，未播放');
    }

    final manager = _readManager();
    final composer = manager.composer;

    // 先确认还有额度再拆分旧播放器：额度用完时若先把旧的顶掉，
    // 用户会看到「点了播放 → 原来的停了 → 新的也没起来」，比直接拒绝更糟。
    if (manager.safety.sessionCapacity <= Duration.zero) {
      return const SessionGrant.denied(
        '已达到单次最长输出的上限，请先停止当前输出再重新开始',
      );
    }

    // 先标记旧播放器「被顶掉」再注销：`preempt` 与 `stop` 对用户的含义不同
    // （一个是被别的波形换掉，一个是自己放完了），UI 与日志据此措辞。
    _detach(preempt: true);

    // 长时输出靠循环：波形本身只有 ≤30s，循环到授权结束由租约兜底。
    final player = WavePlayer(
      pattern: pattern,
      loopCount: holdFor == null ? loopCount : 0,
      onProgress: _onPlayerProgress,
    );
    _player = player;
    composer.register(player);

    // 会话从这里开始计时；[holdFor] 决定这次买多长，实际授予可能被
    // 「单次最长输出」天花板压缩（返回值里体现）。
    final grant = manager.safety.beginSession(holdFor: holdFor);
    manager.logger?.info(
      'BLE',
      '开始播放波形「${pattern.name}」：${pattern.frameCount} 帧，'
      '${holdFor == null ? (loopCount <= 0 ? '循环' : '$loopCount 遍') : '持续 ${grant.granted.inSeconds}s'}'
      '${grant.capped ? '（申请 ${holdFor!.inSeconds}s，受单次最长输出限制压缩）' : ''}',
    );
    _publish();
    return grant;
  }

  /// 停止播放并注销意图源。**不做任何确认** —— 停是安全方向的操作。
  void stop({String? reason}) {
    final player = _player;
    if (player == null) return;
    final manager = _readManager();
    player.stop();
    manager.safety.endSession();
    if (reason != null) {
      manager.logger?.info('BLE', '停止波形播放：$reason');
    }
    _detach();
    _publish();
  }

  /// 暂停：波形停在当前位置、**释放会话租约**。
  ///
  /// 释放租约是刻意为之：租约代表「这次连续输出还能跑多久」。暂停期间若继续
  /// 计时，用户停五分钟回来点「继续」会立刻被会话超时急停 ——
  /// 那是把「暂停」做成了陷阱。
  void pause() {
    final player = _player;
    if (player == null || player.isPaused || player.isFinished) return;
    final manager = _readManager();
    player.pause();
    manager.safety.endSession();
    manager.logger?.info('BLE', '输出已暂停（波形停在第 ${player.position} 帧）');
    _publish();
  }

  /// 继续：从暂停位置接着输出，重新申请一次默认租约。
  ///
  /// 不重放、不回到第一帧 —— 这正是与 `restart()` 的区别。
  void resume() {
    final player = _player;
    if (player == null || !player.isPaused) return;
    final manager = _readManager();
    if (manager.safety.sessionCapacity <= Duration.zero) {
      manager.logger?.warn('BLE', '继续被拒绝：已达单次最长输出上限，请先停止再开始');
      return;
    }
    player.resume();
    manager.safety.beginSession();
    manager.logger?.info('BLE', '输出已继续（从第 ${player.position} 帧）');
    _publish();
  }

  /// 停单通道：另一个通道继续播。
  void stopChannel(ChannelId id) {
    _player?.stopChannel(id);
    _publish();
  }

  void resumeChannel(ChannelId id) {
    _player?.resumeChannel(id);
    _publish();
  }

  /// 从头再播一遍。
  ///
  /// 重播**不重置**总时长累计：它还在同一次连续输出里。额度用完时直接不动，
  /// 否则用户点了重播、波形闪一下就被急停，看起来像功能坏了。
  void restart() {
    final player = _player;
    if (player == null) return;
    final manager = _readManager();
    if (manager.safety.sessionCapacity <= Duration.zero) {
      manager.logger?.warn('BLE', '重播被拒绝：已达单次最长输出上限，请先停止再开始');
      return;
    }
    player.restart();
    manager.safety.beginSession();
    _publish();
  }

  void _onPlayerProgress(WavePlayer player) {
    if (_disposed) return;
    // 播完 / 被停：注销并结束会话，避免留下一个永远不再贡献意图的注册项
    // （它会一直占着 `_sources`，让「下一个播放器抢不到 wave 字段」变得难以解释）。
    if (player.isFinished && identical(_player, player)) {
      _manager?.safety.endSession();
      _detach();
    }
    _publish();
  }

  void _onConnectionChanged(ConnectionStatus status) {
    if (status.isConnected) return;
    if (_player == null) return;
    stop(reason: '连接已断开');
  }

  /// 从合成器注销并清空引用。**注册与注销必须成对**：
  /// 漏掉一次注销，合成器里就会留着一个永不产出意图的僵尸源。
  ///
  /// 先把 `_player` 置空再通知：否则 `preempt()` 触发的 `_onPlayerProgress`
  /// 会把「正在被顶掉的旧播放器」误判成「当前播放器自然结束」，顺手把会话也结束了。
  void _detach({bool preempt = false}) {
    final player = _player;
    _player = null;
    if (player == null) return;
    if (preempt) player.preempt();
    _manager?.composer.unregister(player);
  }

  void _publish() {
    if (_disposed) return;
    _revision += 1;
    final player = _player;
    state = player == null
        ? WavePlaybackState(
            patternId: null,
            name: null,
            frameCount: state.frameCount,
            position: state.frameCount,
            isFinished: true,
            revision: _revision,
          )
        : WavePlaybackState.of(player, revision: _revision);
  }
}

final wavePlaybackProvider =
    NotifierProvider<WavePlaybackController, WavePlaybackState>(
  WavePlaybackController.new,
  retry: (_, _) => null,
);

/// 把「某个波形是否正在播放」压成一个布尔量，避免 UI 整体 watch 10Hz 的状态。
final isPatternPlayingProvider = Provider.family<bool, String>((ref, patternId) {
  return ref.watch(wavePlaybackProvider.select((s) => s.patternId == patternId && !s.isFinished));
});

/// A/B 通道各自的播放中布尔量（进度条之外的地方用这个，避免 10Hz 重建）。
final isChannelPlayingProvider = Provider.family<bool, ChannelId>((ref, channel) {
  return ref.watch(
    wavePlaybackProvider.select((s) => s.hasPattern && !s.isFinished && !s.stoppedChannels.contains(channel)),
  );
});

// touch-test-line
