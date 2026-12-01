import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:meta/meta.dart';

import '../core/ble/safety_guard.dart';
import '../core/llm/tool_registry.dart';
import '../core/logging/app_logger.dart';
import '../core/logging/log_entry.dart';
import '../features/waveform/domain/output_plan.dart';
import 'app_providers.dart';
import 'device_link_providers.dart';
import 'tool_ports.dart';

/// 输出计划的运行状态（供 UI 展示「第几步 / 还剩多久 / 下一步何时」）。
///
/// 更新频率刻意压到**每秒最多一次**（见 [OutputPlanController._publish]）：
/// 计划执行本身是 200ms 一次检查，但 UI 只需要秒级时间轴；按 tick 发布
/// 会让整页每秒重建 5 次，与 100ms 热路径抢帧。
@immutable
class OutputPlanState {
  const OutputPlanState({
    this.name,
    this.totalMs = 0,
    this.elapsedMs = 0,
    this.executedSteps = 0,
    this.totalSteps = 0,
    this.nextStepAtMs,
    this.nextStepSummary,
    this.isRunning = false,
    this.lastNote,
    this.revision = 0,
  });

  static const OutputPlanState idle = OutputPlanState();

  final String? name;
  final int totalMs;
  final int elapsedMs;
  final int executedSteps;
  final int totalSteps;

  /// 下一步的相对时刻（毫秒）；null 表示没有待执行步骤。
  final int? nextStepAtMs;

  /// 下一步要做什么（展示用，如「A 通道强度 增加 5」）。
  final String? nextStepSummary;

  final bool isRunning;

  /// 最近一次结束/中止的原因（「计划已执行完毕」「急停已触发」等）。
  final String? lastNote;

  /// 每次状态变化自增，供 `select` 做粗粒度订阅。
  final int revision;

  bool get hasPlan => name != null;

  double get progress => totalMs == 0 ? 0 : (elapsedMs / totalMs).clamp(0.0, 1.0);

  Duration get remaining => Duration(milliseconds: (totalMs - elapsedMs).clamp(0, totalMs));

  /// 下一步还有多久（毫秒）；没有下一步返回 null。
  int? get untilNextStepMs {
    final next = nextStepAtMs;
    if (next == null) return null;
    final left = next - elapsedMs;
    return left < 0 ? 0 : left;
  }

  @override
  bool operator ==(Object other) =>
      other is OutputPlanState &&
      other.name == name &&
      other.totalMs == totalMs &&
      other.elapsedMs == elapsedMs &&
      other.executedSteps == executedSteps &&
      other.totalSteps == totalSteps &&
      other.nextStepAtMs == nextStepAtMs &&
      other.nextStepSummary == nextStepSummary &&
      other.isRunning == isRunning &&
      other.lastNote == lastNote &&
      other.revision == revision;

  @override
  int get hashCode => Object.hash(
        name,
        totalMs,
        elapsedMs,
        executedSteps,
        totalSteps,
        nextStepAtMs,
        nextStepSummary,
        isRunning,
        lastNote,
        revision,
      );

  @override
  String toString() =>
      'OutputPlanState($name, $executedSteps/$totalSteps, ${elapsedMs}ms/$totalMs, running: $isRunning)';
}

/// 计划启动结果。失败时 [error] 是可直接展示给用户的中文原因。
@immutable
class OutputPlanStart {
  const OutputPlanStart.ok(this.grant) : error = null;

  const OutputPlanStart.failed(this.error) : grant = null;

  final SessionGrant? grant;
  final String? error;

  bool get isOk => error == null;
}

/// 输出计划的执行器。
///
/// ## 它解决什么
///
/// 模型一次调用只能表达「现在做什么」。用户说「接下来十分钟，每 30 秒
/// 加强一点」时，旧机制只能靠用户反复说话来触发 —— 也就是「模型无法在
/// 无人说话时持续下发指令」。本控制器把这种时序意图变成**客户端计划**：
/// 模型规划一次，客户端按时间轴执行。
///
/// ## 三条安全约束（一条都不能少）
///
/// 1. **每一步都走既有端口**：`set_strength` → `StrengthHandshake` → 限速与
///    上限夹紧；`play_waveform` → `B0FrameComposer` → `SafetyGuard.guardFrame`。
///    计划**没有**任何直写设备的通道。
/// 2. **租约覆盖整个计划**：启动时 `beginSession(holdFor: total)`，计划再长也
///    受「单次最长输出」天花板约束；急停/断线立刻中止。
/// 3. **连续失败即中止**：某一步参数写错不该让后面全废（跳过），但连续三步
///    失败说明环境已经不对（典型是设备掉线），继续空转只会让用户困惑。
class OutputPlanController extends Notifier<OutputPlanState> {
  Timer? _timer;
  OutputPlan? _plan;
  int _cursor = 0;
  DateTime? _startedAt;
  int _lastPublishedSecond = -1;
  int _consecutiveFailures = 0;

  /// 冻结时已走的时间（毫秒）。恢复时用它把起点往前挪，时间轴才接得上。
  int _pausedElapsedMs = 0;
  bool _ticking = false;
  bool _disposed = false;

  /// ⚠️ 在 `build()` 里缓存：Riverpod 3.x 禁止在 `onDispose` 里 `ref.read`。
  SafetyGuard? _safety;
  AppLogger? _logger;

  /// 时钟注入点。生产是 [DateTime.now]，测试里换成 `fake_async` 的虚拟时间 ——
  /// 否则 `elapse(30s)` 只推进了定时器，计划里的「已过多久」还是 0，测不出时序。
  DateTime Function() _clock = DateTime.now;

  @override
  OutputPlanState build() {
    _safety = ref.read(bleConnectionManagerProvider).safety;
    _logger = ref.read(appLoggerProvider);
    _clock = ref.read(planClockProvider);

    ref.onDispose(() {
      _disposed = true;
      _timer?.cancel();
      _timer = null;
    });

    return OutputPlanState.idle;
  }

  /// 启动一份计划。**后启动者顶替前者**（同一时刻只跑一份）。
  Future<OutputPlanStart> start(OutputPlan plan) async {
    if (plan.steps.isEmpty) {
      return const OutputPlanStart.failed('计划里没有可执行的步骤');
    }

    final safety = _safety;
    if (safety == null) {
      return const OutputPlanStart.failed('安全层尚未就绪，请稍后重试');
    }
    if (!ref.read(deviceLinkProvider).isConnected) {
      return const OutputPlanStart.failed('设备未连接，计划无法开始');
    }
    if (safety.isEmergencyStopped) {
      return const OutputPlanStart.failed('设备处于急停状态，请先在界面上解除急停');
    }

    _stopTimer();

    // 租约覆盖整个计划：计划总时长本来就被「单次最长输出」约束过，
    // 这里再走一次 beginSession 是为了把到期时刻交给安全层 ——
    // 客户端计时器可能因为各种原因延迟，安全层的 tick 才是最后兜底。
    final grant = safety.beginSession(holdFor: plan.total);
    if (!grant.isOk) {
      return const OutputPlanStart.failed('已达单次最长输出上限，请先停止当前输出再开始新计划');
    }

    _plan = plan;
    _cursor = 0;
    _startedAt = _clock();
    _lastPublishedSecond = -1;
    _consecutiveFailures = 0;
    _pausedElapsedMs = 0;
    _publish(force: true);

    _logger?.info(
      LogTags.plan,
      '输出计划「${plan.name}」开始：${plan.steps.length} 步 / ${plan.totalMs ~/ 1000}s'
      '${grant.capped ? '（受单次最长输出限制）' : ''}',
    );

    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) => unawaited(_tick()));
    await _tick();
    return OutputPlanStart.ok(grant);
  }

  /// 取消计划（用户操作 / 模型调用 `cancel_plan`）。**不改变强度**，只停波形。
  Future<void> cancel({String reason = '用户取消计划'}) async {
    if (_plan == null) return;
    await _finish(reason, stopWaveform: true);
  }

  /// 冻结计划（对话页「暂停」）。
  ///
  /// 为什么不是 `cancel`：暂停后用户会点「继续」，而计划的时间轴只要
  /// 停过一次就与真实时间错位了 —— 直接取消会让「继续」变成「什么都不发生」，
  /// 用户会以为计划自己挂了。冻结保留已走的时间，恢复时按已过时长重新对齐。
  void pause() {
    if (_plan == null || _timer == null) return;
    final started = _startedAt;
    if (started != null) {
      _pausedElapsedMs = _clock().difference(started).inMilliseconds;
    }
    _stopTimer();
    _logger?.info('PLAN', '计划已暂停（已走 ${_pausedElapsedMs ~/ 1000}s）');
    _publish(force: true);
  }

  /// 恢复冻结的计划：把起点往前挪「已走时长」，时间轴接着走。
  void resume() {
    final plan = _plan;
    if (plan == null || _timer != null) return;
    if (_pausedElapsedMs >= plan.totalMs) return;

    _startedAt = _clock().subtract(Duration(milliseconds: _pausedElapsedMs));
    _logger?.info('PLAN', '计划已恢复（从 ${_pausedElapsedMs ~/ 1000}s 继续）');
    _timer = Timer.periodic(const Duration(milliseconds: 200), (_) => unawaited(_tick()));
    _publish(force: true);
  }

  /// 是否处于冻结态（有计划但没有定时器）。
  bool get isPaused => _plan != null && _timer == null;

  Future<void> _tick() async {
    if (_disposed || _ticking) return;
    final plan = _plan;
    final started = _startedAt;
    if (plan == null || started == null) return;

    _ticking = true;
    try {
      // 每次 tick 重新取一次：连接管理器可能被整体替换（演示模式等）。
      final safety = ref.read(bleConnectionManagerProvider).safety;
      _safety = safety;

      if (safety.isEmergencyStopped) {
        await _finish('急停已触发，计划中止', stopWaveform: false);
        return;
      }
      if (!ref.read(deviceLinkProvider).isConnected) {
        await _finish('连接已断开，计划中止', stopWaveform: false);
        return;
      }

      final elapsed = _clock().difference(started).inMilliseconds;

      while (_cursor < plan.steps.length && plan.steps[_cursor].atMs <= elapsed) {
        final step = plan.steps[_cursor];
        _cursor++;
        final ok = await _execute(step);
        if (ok) {
          _consecutiveFailures = 0;
        } else {
          _consecutiveFailures++;
        }
        _logger?.debug(
          LogTags.plan,
          '第 $_cursor/${plan.steps.length} 步 @${step.atMs ~/ 1000}s：${step.summary} → ${ok ? '成功' : '失败'}',
        );
        if (_consecutiveFailures >= 3) {
          await _finish('连续 3 步执行失败，计划中止', stopWaveform: true);
          return;
        }
      }

      if (elapsed >= plan.totalMs) {
        await _finish('计划已执行完毕', stopWaveform: true);
        return;
      }

      _publish(elapsedMs: elapsed);
    } finally {
      _ticking = false;
    }
  }

  /// 执行一步，返回是否成功。**失败不抛异常**：单步错误由计划继续承担。
  Future<bool> _execute(PlanStep step) async {
    final ctx = ref.read(toolContextProvider);
    try {
      final ToolResult result = switch (step.kind) {
        PlanActionKind.playWaveform => await ctx.wave.playSpec(
            step.waveform ?? const <String, dynamic>{},
            holdFor: step.holdMs == null ? null : Duration(milliseconds: step.holdMs!),
          ),
        PlanActionKind.setStrength => await ctx.device.setStrength(
            channel: step.channel ?? 'a',
            mode: step.mode ?? 'set',
            value: step.value ?? 0,
          ),
        PlanActionKind.stopWaveform => await ctx.device.stopWaveform(
            channel: step.channel ?? 'both',
          ),
      };
      return result is ToolOk;
    } on Object catch (error) {
      _logger?.warn(LogTags.plan, '第 $_cursor 步执行异常：$error');
      return false;
    }
  }

  Future<void> _finish(String note, {required bool stopWaveform}) async {
    _stopTimer();

    if (stopWaveform) {
      try {
        // 用 stopWaveform 而不是急停：计划结束只是「不再按计划输出」，
        // 不该把用户置于急停态（那需要用户手动解除才能继续用）。
        await ref.read(toolContextProvider).device.stopWaveform(channel: 'both');
      } on Object catch (error) {
        _logger?.warn(LogTags.plan, '计划结束时停止波形失败：$error');
      }
    }

    _safety?.endSession();
    _plan = null;
    _cursor = 0;
    _startedAt = null;
    _logger?.info(LogTags.plan, note);

    if (_disposed) return;
    state = OutputPlanState(
      lastNote: note,
      revision: state.revision + 1,
    );
  }

  void _stopTimer() {
    _timer?.cancel();
    _timer = null;
  }

  /// 发布状态。默认**每秒最多一次**，`force` 用于开始/结束这类必须立即生效的转折。
  void _publish({int? elapsedMs, bool force = false, String? note}) {
    if (_disposed) return;

    final plan = _plan;
    final started = _startedAt;
    if (plan == null || started == null) {
      state = OutputPlanState(lastNote: note ?? state.lastNote, revision: state.revision + 1);
      return;
    }

    final elapsed = elapsedMs ?? DateTime.now().difference(started).inMilliseconds;
    final second = elapsed ~/ 1000;
    if (!force && second == _lastPublishedSecond) return;
    _lastPublishedSecond = second;

    state = OutputPlanState(
      name: plan.name,
      totalMs: plan.totalMs,
      elapsedMs: elapsed,
      executedSteps: _cursor,
      totalSteps: plan.steps.length,
      nextStepAtMs: _cursor < plan.steps.length ? plan.steps[_cursor].atMs : null,
      nextStepSummary: _cursor < plan.steps.length ? plan.steps[_cursor].summary : null,
      isRunning: true,
      lastNote: note ?? state.lastNote,
      revision: state.revision + 1,
    );
  }
}

/// 输出计划使用的时间源。生产环境就是系统时钟；测试里覆盖成虚拟时钟。
final planClockProvider = Provider<DateTime Function()>((ref) => DateTime.now);

/// 输出计划（app 级 keepAlive：切页面不中断计划执行）。
final outputPlanProvider = NotifierProvider<OutputPlanController, OutputPlanState>(
  OutputPlanController.new,
  retry: (_, _) => null,
);

/// 是否正在执行计划（UI 用这个，避免订阅 1Hz 的完整状态）。
final isPlanRunningProvider = Provider<bool>((ref) {
  return ref.watch(outputPlanProvider.select((s) => s.isRunning));
});
