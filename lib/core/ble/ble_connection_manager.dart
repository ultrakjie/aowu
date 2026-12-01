import 'dart:async';
import 'dart:typed_data';

import '../error/app_failure.dart';
import '../error/result.dart';
import '../logging/app_logger.dart';
import '../protocol/b0_frame_composer.dart';
import '../protocol/coyote_frame_codec.dart';
import '../protocol/tick_scheduler.dart';
import '../utils/hex.dart';
import 'ble_transport.dart';
import 'safety_guard.dart';
import 'strength_handshake.dart';

/// 蓝牙连接管理器：扫描、连接、重连，以及**唯一的写帧路径**。
///
/// ## 为什么由它持有 TickScheduler 与 B0FrameComposer
///
/// 100ms 帧循环的生命周期必然等于「连接的生命周期」：连接建立时启动、断开时停止。
/// 把循环放在别处，就得在断线、重连、切页等多个时机手动同步两边的状态 ——
/// 那是所有「设备停在上一个强度上」类 bug 的来源。
///
/// 因此本类同时是架构红线「任何 B0 帧发送必须经 B0FrameComposer」的执行点：
/// 编码与写入是私有的，外部**没有**任何绕过合成器的入口。
///
/// ## 不 await 写入，但也不放任堆积
///
/// 每 tick 的写入是 fire-and-forget：`await` 会把 5–20ms 的写入耗时串进节奏里。
/// 但完全不管会形成队列堆积，所以用一个「在途」标志做背压 ——
/// 上一次写入还没回来时，本 tick **跳过**，并计入 [skippedWrites]。
///
/// 跳帧带来的副作用（合成器以为写了、其实没写）由 `StrengthHandshake` 的
/// 超时重发自动兜住：它等不到 B1 确认就会用同一个绝对值重发，因此不会超调。
class BleConnectionManager {
  BleConnectionManager({
    required this._transport,
    required this._safety,
    required this._handshake,
    this._logger,
    B0FrameComposer? composer,
    BFConfig Function()? bfProvider,
    DateTime Function()? clock,
    this.reconnectDelays = defaultReconnectDelays,
    this.maxBfWriteAttempts = 3,
    this.maxConsecutiveWriteFailures = 10,
    this.emergencyOverrideTicks = 5,
  })  : _clock = clock ?? DateTime.now,
        // keepAliveAfter 为 0：连接期间**必须**保持 10Hz 连续写入。
        //
        // 空闲时不写「什么都不发」而是写一帧双通道静音，理由是设备侧行为未知：
        // 若它在数据流中断后仍保持上一次的波形与强度，那么「什么都不发」
        // 就等于「持续输出上一个波形」。而写一帧静音是确定的「不出力」。
        _composer = composer ?? B0FrameComposer(keepAliveAfter: Duration.zero),
        _bfProvider = bfProvider ?? (() => const BFConfig()) {
    _safety.addEmergencyListener(_onEmergencyStop);
  }

  /// 断线重连的退避序列（1s → 2s → 4s → 8s，之后维持 8s）。
  /// 序列长度即最大重试次数，用尽后进入 [ConnectionStatus.failed]。
  static const List<Duration> defaultReconnectDelays = <Duration>[
    Duration(seconds: 1),
    Duration(seconds: 2),
    Duration(seconds: 4),
    Duration(seconds: 8),
    Duration(seconds: 8),
    Duration(seconds: 8),
  ];

  final BleTransport _transport;
  final SafetyGuard _safety;
  final StrengthHandshake _handshake;
  final AppLogger? _logger;
  final DateTime Function() _clock;

  final B0FrameComposer _composer;

  /// 100ms 调度器。
  ///
  /// 用 `late` 字段初始化式绑定时序回调：初始化列表无法引用实例方法 [_handleTick]，
  /// 而放进构造函数体又会让字段无法是 `final`。
  late final TickScheduler _ticker = TickScheduler(onTick: _handleTick, clock: _clock);

  final BFConfig Function() _bfProvider;

  final List<Duration> reconnectDelays;
  final int maxBfWriteAttempts;
  final int maxConsecutiveWriteFailures;
  final int emergencyOverrideTicks;

  final StreamController<ConnectionStatus> _statusController = StreamController<ConnectionStatus>.broadcast();
  final StreamController<B1Message> _strengthController = StreamController<B1Message>.broadcast();
  final StreamController<int> _batteryController = StreamController<int>.broadcast();

  CoyoteSession? _session;
  final List<StreamSubscription<dynamic>> _subs = <StreamSubscription<dynamic>>[];

  ConnectionStatus _status = ConnectionStatus.idle;
  String? _deviceId;
  BFConfig _bfConfig = const BFConfig();
  bool _bfConfigured = false;
  int? _batteryLevel;
  B1Message? _lastB1;

  bool _autoReconnect = true;
  bool _manualDisconnect = false;
  int _reconnectAttempt = 0;
  Timer? _reconnectTimer;

  Timer? _scanTimer;

  bool _writeInFlight = false;
  bool _disposed = false;

  int _framesWritten = 0;
  int _skippedWrites = 0;
  int _writeFailures = 0;
  int _consecutiveWriteFailures = 0;

  /// 是否把每一帧的 HEX 写进日志。默认关闭：10Hz × 每秒 1 条会把日志环形缓冲冲干净。
  bool logOutgoingFrames = false;

  /// 是否把收到的通知写进日志。
  bool logIncomingFrames = false;

  // ------------------------------------------------------------ 对外读取

  ConnectionStatus get status => _status;

  Stream<ConnectionStatus> get statusChanges => _statusController.stream;

  /// B1 强度回报流（设备实际值）。
  Stream<B1Message> get strengthUpdates => _strengthController.stream;

  /// 电量流（百分比）。
  Stream<int> get batteryUpdates => _batteryController.stream;

  /// 扫描结果，直接透传传输层。
  Stream<List<BleDeviceInfo>> get scanResults => _transport.scanResults;

  String? get connectedDeviceId => _deviceId;

  bool get isConnected => _status == ConnectionStatus.connected;

  /// BF 软上限是否已成功写入。**每次重连都会置回 false**，因为设备不记忆。
  bool get bfConfigured => _bfConfigured;

  BFConfig get bfConfig => _bfConfig;

  int? get batteryLevel => _batteryLevel;

  B1Message? get lastB1 => _lastB1;

  bool get autoReconnectEnabled => _autoReconnect;

  int get reconnectAttempt => _reconnectAttempt;

  bool get isReconnecting => _reconnectTimer != null || _status == ConnectionStatus.reconnecting;

  /// 合成器。各意图源（波形播放、手动/AI 强度）在此注册，**不要**各自写帧。
  B0FrameComposer get composer => _composer;

  /// 强度握手器。手动控制与 AI 工具层共用同一个实例。
  StrengthHandshake get handshake => _handshake;

  SafetyGuard get safety => _safety;

  int get framesWritten => _framesWritten;

  int get skippedWrites => _skippedWrites;

  int get writeFailures => _writeFailures;

  int get droppedTicks => _ticker.droppedTicks;

  double get tickJitterMs => _ticker.jitterMs;

  bool get isTickLoopRunning => _ticker.isRunning;

  // ---------------------------------------------------------------- 扫描

  Future<Result<void>> startScan({Duration timeout = const Duration(seconds: 15)}) async {
    if (_status == ConnectionStatus.connected || _status == ConnectionStatus.connecting) {
      return const Result.err(BleFailure('已连接设备，无法同时扫描', kind: BleFailureKind.unknown));
    }
    _scanTimer?.cancel();
    _setStatus(ConnectionStatus.scanning);
    logger?.info('BLE', '开始扫描（${timeout.inSeconds}s 超时）');

    final result = await _transport.startScan(timeout: timeout);
    result.fold(
      (failure) {
        logger?.error('BLE', '扫描启动失败：${failure.message}');
        _setStatus(ConnectionStatus.idle);
      },
      (_) {
        _scanTimer = Timer(timeout, () {
          unawaited(stopScan());
        });
      },
    );
    return result;
  }

  Future<void> stopScan() async {
    _scanTimer?.cancel();
    _scanTimer = null;
    await _transport.stopScan();
    if (_status == ConnectionStatus.scanning) {
      _setStatus(ConnectionStatus.idle);
    }
  }

  // ---------------------------------------------------------------- 连接

  /// 连接设备。
  ///
  /// 成功返回意味着**固定动作序列已全部完成**：Notify 已订阅、电量已读、
  /// BF 软上限已写入、归零帧已下发、100ms 调度已启动。
  ///
  /// [isRetry] 由自动重连内部使用，用于保持 `reconnecting` 状态展示。
  Future<Result<void>> connect(String deviceId, {bool isRetry = false}) async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    if (_disposed) {
      return const Result.err(BleFailure('连接管理器已释放', kind: BleFailureKind.unknown));
    }

    if (!isRetry) {
      _reconnectAttempt = 0;
      _manualDisconnect = false;
    }

    await _teardownSession(disposeOnly: true);

    _deviceId = deviceId;
    _setStatus(isRetry ? ConnectionStatus.reconnecting : ConnectionStatus.connecting);
    logger?.info('BLE', '正在连接 $deviceId${isRetry ? '（第 $_reconnectAttempt 次重试）' : ''}');

    final connectResult = await _transport.connect(deviceId);
    if (connectResult.isErr) {
      final failure = connectResult.failureOrNull!;
      logger?.error('BLE', '连接失败：${failure.message}');
      _setStatus(ConnectionStatus.idle);
      _maybeScheduleReconnect();
      return Result.err(failure);
    }

    final session = connectResult.valueOrNull!;
    _session = session;
    _safety.clearSoftLimit();

    try {
      _listenTo(session);
      await _writeBfOrThrow(session);
      await _sendZeroFrame(session);
    } on AppFailure catch (failure) {
      logger?.error('BLE', '连接后初始化失败：${failure.message}');
      await _teardownSession(disposeOnly: true);
      _setStatus(ConnectionStatus.idle);
      _maybeScheduleReconnect();
      return Result.err(failure);
    }

    _composer.reset();
    _handshake.reset();
    _handshake.zeroTargets();
    _composer.register(_handshake);
    _reconnectAttempt = 0;
    _consecutiveWriteFailures = 0;

    _setStatus(ConnectionStatus.connected);
    _ticker.start();
    logger?.info(
      'BLE',
      '已连接 $deviceId：软上限 A=${_bfConfig.softLimitA} / B=${_bfConfig.softLimitB} 已写入，'
      '归零帧已下发，100ms 帧循环已启动',
    );
    return const Result.ok(null);
  }

  /// 主动断开。**不会**触发自动重连。
  Future<void> disconnect() async {
    _manualDisconnect = true;
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    await _teardownSession(disposeOnly: true);
    _setStatus(ConnectionStatus.idle);
    logger?.info('BLE', '已主动断开连接');
  }

  /// 开关自动重连。默认开启。
  void setAutoReconnect(bool on) {
    _autoReconnect = on;
    if (!on) {
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
    }
    logger?.info('BLE', '自动重连已${on ? '开启' : '关闭'}');
  }

  // ---------------------------------------------------------------- 写入

  /// 写入 BF（软上限 + 平衡参数）。设备页手动调用。
  ///
  /// BF 无返回值，所以这里只能确认「已经写下去」。写入成功后回填
  /// [SafetyGuard.recordSoftLimitWritten]，使有效上限随之更新。
  Future<Result<void>> applyBfConfig(BFConfig config) async {
    final session = _session;
    if (session == null) {
      return const Result.err(BleFailure('尚未连接设备，无法写入软上限', kind: BleFailureKind.disconnected));
    }
    if (!_safety.aiMayModifySoftLimit && _bfProvider() != config) {
      // 这里刻意不加限制：设备页是用户自己的操作，`allowAiModifySoftLimit`
      // 约束的是 **AI 工具层**（它根本不注册 set_soft_limit 工具）。
    }

    final result = await session.write(CoyoteFrameCodec.encodeBF(config));
    return result.fold(
      (failure) {
        logger?.warn('BLE', '软上限写入失败：${failure.message}');
        return Result<void>.err(failure);
      },
      (_) {
        _bfConfig = config;
        _bfConfigured = true;
        _safety.recordSoftLimitWritten(a: config.softLimitA, b: config.softLimitB);
        logger?.info('BLE', '软上限已写入 A=${config.softLimitA} / B=${config.softLimitB}');
        return const Result.ok(null);
      },
    );
  }

  // ------------------------------------------------------------ 紧急停止

  /// 一键急停。清空合成器意图 + 立即写归零帧 + 停止帧循环。
  ///
  /// **不弹确认**：它是反向操作（立刻降下来），确认框只会延误。
  Future<void> emergencyStop({String reason = '用户急停'}) async {
    // SafetyGuard 负责置位与广播；本方法负责设备侧的实际动作。
    // 若已经处于急停态，guard 的调用是幂等的，但设备侧动作仍要保证执行过一次。
    _safety.emergencyStop(reason: reason);
    await _applyEmergencyOutput();
  }

  Future<void> _applyEmergencyOutput() async {
    // 清空强度目标：急停期间设备必须归零，且**解除急停后也不许回到急停前的强度**
    // （用户按停的心智是「停下来」，重新开始时从 0 爬升才是可预期的）。
    // 放在这里而不是 emergencyStop() 里，是为了覆盖会话超时等自动触发的急停。
    _handshake.zeroTargets();
    _composer.requestOverride(B0Payload.zeroStrength, ticks: emergencyOverrideTicks);

    final session = _session;
    if (session == null) return;

    // 不等下一个 tick：急停早 100ms 生效就是真的少 100ms 的输出。
    // 这一帧是无条件归零，只可能降低输出，因此不违反「同一 tick 只发一帧」的初衷。
    await _writeFrame(CoyoteFrameCodec.encodeB0(B0Payload.zeroStrength));
    logger?.warn('SAFETY', '急停归零帧已立即下发');
  }

  /// 解除急停并回到 0 起点。
  ///
  /// 刻意**不恢复**急停前的强度：用户按停时的心智是「停下来」，
  /// 恢复时从 0 重新爬升才是可预期的。因此这里把目标清 0 并再补一帧归零，
  /// 然后才撤掉覆盖 —— 撤掉覆盖的那一帧恢复成「按目标出力」，而目标已是 0。
  Future<void> resumeFromEmergencyStop() async {
    if (!_safety.isEmergencyStopped) return;
    _safety.clearEmergencyStop();
    _handshake.reset();
    _handshake.zeroTargets();
    try {
      await _applyEmergencyOutput();
    } finally {
      // 覆盖必须撤掉，哪怕上面写帧失败：残留的 zero 覆盖会让设备
      // 在「已经解除」的状态下继续输出零，症状正是「解除急停没反应」。
      _composer.cancelOverride();
    }
    logger?.info('SAFETY', '急停已解除，强度从 0 重新开始');
  }

  void _onEmergencyStop(SafetyEvent event) {
    unawaited(_applyEmergencyOutput());
  }

  // ------------------------------------------------------------ 内部实现

  Future<void> _writeBfOrThrow(CoyoteSession session) async {
    final config = _bfProvider();
    AppFailure? lastFailure;
    for (var attempt = 1; attempt <= maxBfWriteAttempts; attempt++) {
      final result = await session.write(CoyoteFrameCodec.encodeBF(config));
      if (result.isOk) {
        _bfConfig = config;
        _bfConfigured = true;
        _safety.recordSoftLimitWritten(a: config.softLimitA, b: config.softLimitB);
        logger?.debug('BLE', 'BF 已写入（第 $attempt 次尝试）', detail: HexUtil.toHex(CoyoteFrameCodec.encodeBF(config)));
        return;
      }
      lastFailure = result.failureOrNull;
      logger?.warn('BLE', 'BF 写入失败（第 $attempt/$maxBfWriteAttempts 次）：${lastFailure?.message}');
    }

    // 软上限是安全后盾：写不进去意味着设备的物理滚轮可能突破用户设定的上限，
    // 因此这里判定为连接失败并走重连，而不是带着未知的软上限继续工作。
    throw BleFailure(
      '软上限写入失败 $maxBfWriteAttempts 次，已中止连接（避免在设备软上限未知的情况下出力）',
      kind: BleFailureKind.writeFailed,
      cause: lastFailure,
    );
  }

  Future<void> _sendZeroFrame(CoyoteSession session) async {
    final result = await session.write(CoyoteFrameCodec.encodeB0(B0Payload.zeroStrength));
    result.fold(
      (failure) => logger?.warn('BLE', '归零帧下发失败：${failure.message}'),
      (_) => logger?.debug('BLE', '归零帧已下发（防止设备残留上次的强度）'),
    );
  }

  void _listenTo(CoyoteSession session) {
    _subs.add(session.connectionState.listen((connected) {
      if (connected) return;
      if (_manualDisconnect || _disposed) return;
      logger?.warn('BLE', '设备连接已断开', detail: _deviceId);
      unawaited(_teardownSession(disposeOnly: false));
    }));

    _subs.add(session.notifications.listen(_onNotification));

    _subs.add(session.battery.listen((level) {
      final normalized = level.clamp(0, 100);
      _batteryLevel = normalized;
      if (!_batteryController.isClosed) _batteryController.add(normalized);
    }));
  }

  void _onNotification(Uint8List data) {
    if (logIncomingFrames) {
      logger?.debug('PROTOCOL', 'RX', detail: HexUtil.toHex(data));
    }

    final b1 = CoyoteFrameCodec.decodeB1(data);
    if (b1 == null) {
      logger?.debug('PROTOCOL', '收到非 B1 通知（${data.length}B）', detail: HexUtil.toHex(data));
      return;
    }

    _lastB1 = b1;
    _handshake.onB1(b1);
    if (!_strengthController.isClosed) _strengthController.add(b1);
    logger?.debug('PROTOCOL', 'RX B1', detail: 'seq=${b1.sequence} A=${b1.strengthA} B=${b1.strengthB}');
  }

  /// 100ms 调度回调。**这是全应用唯一组装并写出 B0 的地方。**
  void _handleTick(int tickIndex, DateTime scheduledAt) {
    // 1) 会话超时检查：可能触发急停，急停后 guardFrame 会把帧强制归零。
    _safety.tickSession(scheduledAt);

    // 2) 合成唯一一帧。
    final payload = _composer.compose(tickIndex, scheduledAt);
    if (payload == null) return;

    // 3) 安全层裁决（急停期间会无条件返回归零帧）。
    final guarded = _safety.guardFrame(payload);
    final bytes = CoyoteFrameCodec.encodeB0(guarded);

    // 4) fire-and-forget，由 _writeFrame 内的在途标志做背压。
    unawaited(_writeFrame(bytes));
  }

  Future<void> _writeFrame(Uint8List bytes) async {
    final session = _session;
    if (session == null) return;

    if (_writeInFlight) {
      _skippedWrites += 1;
      return;
    }
    _writeInFlight = true;
    try {
      if (logOutgoingFrames) {
        logger?.debug('PROTOCOL', 'TX', detail: HexUtil.toHex(bytes));
      }
      final result = await session.write(bytes);
      result.fold(
        (failure) {
          _writeFailures += 1;
          _consecutiveWriteFailures += 1;
          logger?.warn('BLE', '写入失败：${failure.message}', detail: HexUtil.toHex(bytes));
          if (_consecutiveWriteFailures >= maxConsecutiveWriteFailures) {
            logger?.error('BLE', '连续 $_consecutiveWriteFailures 次写入失败，判定连接已失效并触发重连');
            _consecutiveWriteFailures = 0;
            unawaited(_teardownSession(disposeOnly: false));
          }
        },
        (_) {
          _framesWritten += 1;
          _consecutiveWriteFailures = 0;
        },
      );
    } finally {
      _writeInFlight = false;
    }
  }

  /// 拆除会话。
  ///
  /// [disposeOnly] 为 true 时只做资源回收，不安排重连（连接流程与手动断开用）；
  /// 为 false 时表示「意外的断线」，会按退避序列安排重连。
  Future<void> _teardownSession({required bool disposeOnly}) async {
    _ticker.stop();
    _composer.unregister(_handshake);
    _composer.reset();
    _handshake.reset();
    _safety.clearSoftLimit();
    _safety.endSession();

    _bfConfigured = false;
    _batteryLevel = null;
    _lastB1 = null;

    // 不 await cancel：广播流的 `cancel()` 返回的是**已在 root zone 完成**的 Future，
    // 等待它只多一次微任务调度，而在 fake_async 里那个微任务永远不会被 drain ——
    // 会让整个 teardown 挂死（测试与真机行为不一致的典型陷阱）。
    // 取消本身是同步生效的（removeListener 在 cancel() 内立即执行），因此不等也安全。
    final subs = List<StreamSubscription<dynamic>>.of(_subs);
    _subs.clear();
    for (final sub in subs) {
      unawaited(sub.cancel());
    }

    final session = _session;
    _session = null;
    if (session != null) {
      await session.dispose();
    }

    if (!disposeOnly && !_manualDisconnect && !_disposed) {
      _maybeScheduleReconnect();
    }
  }

  void _maybeScheduleReconnect() {
    if (!_autoReconnect || _manualDisconnect || _disposed) {
      _setStatus(ConnectionStatus.idle);
      return;
    }
    final deviceId = _deviceId;
    if (deviceId == null) {
      _setStatus(ConnectionStatus.idle);
      return;
    }

    if (_reconnectAttempt >= reconnectDelays.length) {
      _setStatus(ConnectionStatus.failed);
      logger?.error(
        'BLE',
        '自动重连已用尽 ${reconnectDelays.length} 次尝试，停止重连（可手动重新扫描连接）',
      );
      return;
    }

    final delay = reconnectDelays[_reconnectAttempt];
    _reconnectAttempt += 1;
    _setStatus(ConnectionStatus.reconnecting);
    logger?.info('BLE', '将在 ${delay.inMilliseconds}ms 后重连 $deviceId（第 $_reconnectAttempt/${reconnectDelays.length} 次）');

    _reconnectTimer = Timer(delay, () {
      _reconnectTimer = null;
      unawaited(connect(deviceId, isRetry: true));
    });
  }

  void _setStatus(ConnectionStatus next) {
    if (_status == next) return;
    _status = next;
    if (!_statusController.isClosed) _statusController.add(next);
  }

  @override
  String toString() => 'BleConnectionManager($_status, device: $_deviceId, '
      'bf: $_bfConfigured, frames: $_framesWritten, skipped: $_skippedWrites)';

  AppLogger? get logger => _logger;

  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    _manualDisconnect = true;
    _scanTimer?.cancel();
    _reconnectTimer?.cancel();
    _safety.removeEmergencyListener(_onEmergencyStop);

    await _teardownSession(disposeOnly: true);

    _ticker.stop();
    await _statusController.close();
    await _strengthController.close();
    await _batteryController.close();
  }
}
