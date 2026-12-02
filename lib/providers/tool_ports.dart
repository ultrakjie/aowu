import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../core/ble/ble_constants.dart';
import '../core/ble/safety_guard.dart';
import '../core/llm/tool_registry.dart';
import '../core/logging/log_entry.dart';
import '../core/protocol/waveform_models.dart';
import '../features/device/providers/device_providers.dart';
import '../features/device/providers/manual_control_controller.dart';
import '../features/waveform/data/builtin_waveforms.dart';
import '../features/waveform/domain/output_plan.dart';
import '../features/waveform/domain/wave_spec.dart';
import '../features/waveform/domain/waveform_synthesizer.dart';
import '../features/waveform/providers/waveform_providers.dart';
import 'ai_waveforms.dart';
import 'app_providers.dart';
import 'device_link_providers.dart';
import 'output_plan.dart';

/// 工具层的 wiring：把 [ToolContext] 的两个端口接到 Riverpod 世界。
///
/// ## 为什么端口实现在 wiring 而不是 features
///
/// 端口要同时碰设备（device feature）、波形（waveform feature）与安全层
/// （core）—— 任何单个 feature 都装不下，放 feature 里必然逼出跨 feature
/// import。wiring 层（与 feature 平级）是唯一合规的位置。
///
/// ## 所有读取都走 `ref.read`
///
/// 工具执行是**命令**而不是响应式构建：每次执行都该拿到「此刻」的快照，
/// 而不是订阅上游 —— 后者会让端口变成 10Hz 的重建源。

/// `device_get_status` 的状态来源。
///
/// 通道当前强度用 **handshake.actual**（设备 B1 回报值）而不是 desired：
/// 模型要判断的是「设备现在实际多强」，尤其在渐进爬升中途。
DeviceControlPort _devicePort(Ref ref) => _RiverpodDevicePort(ref);

WaveformControlPort _wavePort(Ref ref) => _RiverpodWavePort(ref);

PlanControlPort _planPort(Ref ref) => _RiverpodPlanPort(ref);

final toolContextProvider = Provider<ToolContext>((ref) {
  return ToolContext(
    device: _devicePort(ref),
    wave: _wavePort(ref),
    plan: _planPort(ref),
  );
});

final toolRegistryProvider = Provider<ToolRegistry>((ref) {
  return ToolRegistry.defaultRegistry();
});

// ==================================================================
// 设备端口
// ==================================================================

final class _RiverpodDevicePort implements DeviceControlPort {
  _RiverpodDevicePort(this._ref);

  final Ref _ref;

  @override
  ToolResult status() {
    final link = _ref.read(deviceLinkProvider);
    final manual = _ref.read(manualControlProvider);
    final safety = _ref.read(safetyConfigProvider);
    final playback = _ref.read(wavePlaybackProvider);
    final guard = _ref.read(bleConnectionManagerProvider).safety;
    final isPlaying = playback.hasPattern && !playback.isFinished;

    return ToolResult.ok(<String, dynamic>{
      'connected': link.isConnected,
      'battery': link.batteryLevel,
      'strengthA': manual.actualA,
      'strengthB': manual.actualB,
      'softLimitA': link.softLimitA,
      'softLimitB': link.softLimitB,
      'playingWaveform': isPlaying ? playback.name : null,
      // 模型的天花板 = 用户设定上限（设备软上限已由连接序列与之对齐）。
      // 两者都给出来，让模型理解「为什么被夹紧」。
      'maxAllowedStrengthA': safety.hardMaxStrengthA,
      'maxAllowedStrengthB': safety.hardMaxStrengthB,
      // 长时输出的授权余量：模型据此判断要不要先 renew_playback，
      // 而不是等输出被截断后才发现「刚才应该续期」。
      if (isPlaying) ...<String, dynamic>{
        'session_remaining_ms': guard.sessionRemaining.inMilliseconds,
        'session_total_limit_ms': guard.sessionTotalLimit.inMilliseconds,
      },
      if (!link.isConnected) 'note': '设备未连接，强度与波形相关操作将失败',
    });
  }

  @override
  Future<ToolResult> setStrength({
    required String channel,
    required String mode,
    required int value,
  }) async {
    final link = _ref.read(deviceLinkProvider);
    if (!link.isConnected) {
      return ToolResult.fail('device_disconnected', '设备未连接');
    }
    if (link.emergencyStopped) {
      return ToolResult.fail(
        'emergency_stopped',
        '设备处于急停状态',
        hint: '急停须由用户在界面上手动解除，请告知用户',
      );
    }
    if (value < ChannelStrengthRange.min || value > ChannelStrengthRange.max) {
      return ToolResult.fail(
        'out_of_range',
        'strength 超出 0-200：$value',
        hint: 'strength 必须 ≤ 200，请重试并调整',
      );
    }

    final manual = _ref.read(manualControlProvider.notifier);
    final before = _ref.read(manualControlProvider);

    int apply(int current) => switch (mode) {
          'increase' => current + value,
          'decrease' => current - value,
          _ => value,
        };

    switch (channel) {
      case 'a':
        if (mode == 'set') {
          manual.setTarget(ChannelId.a, value);
        } else {
          manual.setTarget(ChannelId.a, apply(before.desiredA).clamp(0, ChannelStrengthRange.max));
        }
      case 'b':
        if (mode == 'set') {
          manual.setTarget(ChannelId.b, value);
        } else {
          manual.setTarget(ChannelId.b, apply(before.desiredB).clamp(0, ChannelStrengthRange.max));
        }
      default:
        if (mode == 'set') {
          manual.setTarget(ChannelId.a, value);
          manual.setTarget(ChannelId.b, value);
        } else {
          manual.setTarget(ChannelId.a, apply(before.desiredA).clamp(0, ChannelStrengthRange.max));
          manual.setTarget(ChannelId.b, apply(before.desiredB).clamp(0, ChannelStrengthRange.max));
        }
    }

    final after = _ref.read(manualControlProvider);
    final safety = _ref.read(safetyConfigProvider);
    return ToolResult.ok(<String, dynamic>{
      'applied': true,
      'strengthA': after.desiredA,
      'strengthB': after.desiredB,
      'clamped': after.desiredA >= safety.hardMaxStrengthA || after.desiredB >= safety.hardMaxStrengthB,
      'note': '已按每秒 10 单位以内的速率渐进下发',
    });
  }

  @override
  Future<ToolResult> stopWaveform({required String channel}) async {
    final playback = _ref.read(wavePlaybackProvider.notifier);
    switch (channel) {
      case 'a':
        playback.stopChannel(ChannelId.a);
      case 'b':
        playback.stopChannel(ChannelId.b);
      default:
        playback.stop(reason: 'AI 请求停止');
    }
    return ToolResult.ok(<String, dynamic>{'stopped': true});
  }

  @override
  Future<ToolResult> emergencyStop() async {
    // 先停波形再急停：波形播放持有会话计时，急停会让安全层把强度压到 0，
    // 播放器若还挂着会继续贡献意图 —— 两处都要收干净。
    _ref.read(wavePlaybackProvider.notifier).stop(reason: '紧急停止');
    await _ref.read(manualControlProvider.notifier).emergencyStop(reason: 'AI 紧急停止');
    _ref.read(appLoggerProvider).warn(LogTags.safety, 'AI 触发紧急停止');
    return ToolResult.ok(<String, dynamic>{'stopped': true, 'strengthA': 0, 'strengthB': 0});
  }

  @override
  Future<ToolResult> setSoftLimit({
    required String channel,
    required int value,
    required String reason,
  }) async {
    final safety = _ref.read(safetyConfigProvider);
    if (!safety.allowAiModifySoftLimit) {
      return ToolResult.fail(
        'forbidden',
        '用户未授权 AI 修改设备软上限',
        hint: '请告知用户：软上限请在设备页手动调整',
      );
    }
    if (value < ChannelStrengthRange.min || value > ChannelStrengthRange.max) {
      return ToolResult.fail('out_of_range', '软上限超出 0-200：$value');
    }

    final bf = _ref.read(bfConfigProvider.notifier);
    if (channel == 'a' || channel == 'both') bf.setSoftLimit(ChannelId.a, value);
    if (channel == 'b' || channel == 'both') bf.setSoftLimit(ChannelId.b, value);

    // 写入设备（连接序列会把 BF 帧发下去）并落盘。
    final applied = await _ref.read(deviceRuntimeProvider.notifier).applyBfConfig();
    final persisted = await _ref.read(bfConfigProvider.notifier).persist();
    return applied.fold(
      (failure) => ToolResult.fail('bf_write_failed', failure.message),
      (_) => persisted.fold(
        (failure) => ToolResult.fail('persist_failed', failure.message),
        (_) => ToolResult.ok(<String, dynamic>{
          'applied': true,
          'softLimitA': _ref.read(bfConfigProvider).softLimitA,
          'softLimitB': _ref.read(bfConfigProvider).softLimitB,
          'note': reason,
        }),
      ),
    );
  }
}

// ==================================================================
// 波形端口
// ==================================================================

final class _RiverpodWavePort implements WaveformControlPort {
  _RiverpodWavePort(this._ref);

  final Ref _ref;

  @override
  ToolResult builtinList() => ToolResult.ok(<String, dynamic>{
        'items': <Map<String, dynamic>>[
          for (final waveform in BuiltinWaveform.values)
            <String, dynamic>{
              'name': waveform.displayName,
              'duration_ms': waveform.durationMs,
              'style': waveform.description,
            },
        ],
      });

  @override
  ToolResult savedList() {
    final saved = _ref.read(waveformLibraryProvider);
    return ToolResult.ok(<String, dynamic>{
      'count': saved.length,
      'items': <Map<String, dynamic>>[
        for (final pattern in saved)
          <String, dynamic>{
            'id': pattern.id,
            'name': pattern.name,
            'frames': pattern.frames.length,
            'duration_ms': pattern.duration.inMilliseconds,
            'peakStrengthA': pattern.peakStrength(ChannelId.a),
            'peakStrengthB': pattern.peakStrength(ChannelId.b),
            'source': pattern.source.name,
          },
      ],
      if (saved.isEmpty) 'note': '用户还没有保存任何波形；可以先用 play_waveform 生成一条',
    });
  }

  @override
  Future<ToolResult> playSaved({required String waveformId, Duration? holdFor}) async {
    final id = waveformId.trim();
    WavePattern? pattern;
    for (final candidate in _ref.read(waveformLibraryProvider)) {
      if (candidate.id == id) pattern = candidate;
    }

    if (pattern == null) {
      return ToolResult.fail(
        'waveform_not_found',
        '没有 id 为「$id」的已保存波形',
        hint: '先调用 list_saved_waveforms 拿到真实 id；不要凭空编造 id',
      );
    }
    if (pattern.frames.isEmpty) {
      return ToolResult.fail('waveform_empty', '这条波形没有帧数据，无法播放');
    }

    if (!_ref.read(deviceLinkProvider).isConnected) {
      return ToolResult.ok(<String, dynamic>{
        'waveformId': pattern.id,
        'name': pattern.name,
        'preview': true,
        'note': '设备未连接：已确认这条波形存在，连接后可直接播放',
      });
    }

    final started = _ref.read(wavePlaybackProvider.notifier).play(pattern, holdFor: holdFor);
    if (!started.isOk) {
      return ToolResult.fail(
        'session_exhausted',
        started.reason ?? '已达单次最长输出上限，未开始播放',
        hint: '请告知用户需要先停止当前输出再重新开始；不要立即重试同一调用',
      );
    }

    return ToolResult.ok(<String, dynamic>{
      'waveformId': pattern.id,
      'name': pattern.name,
      'frames': pattern.frames.length,
      'duration_ms': pattern.duration.inMilliseconds,
      'looping': holdFor != null,
      if (holdFor != null) 'hold_seconds': started.granted.inSeconds,
      'note': '正在播放用户保存的波形（逐帧原样下发，未重新合成）',
    });
  }

  @override
  Future<ToolResult> playSpec(Map<String, dynamic> waveformJson, {Duration? holdFor}) =>
      _play(waveformJson, holdFor: holdFor);

  @override
  Future<ToolResult> playRaw(Map<String, dynamic> args, {Duration? holdFor}) async {
    // raw 模式：把顶层 name/channel/segments 包装成 spec.parse 认识的形状。
    final wrapped = <String, dynamic>{
      'kind': 'raw',
      'name': args['name'],
      'channels': <String, dynamic>{
        args['channel'] ?? 'a': <String, dynamic>{'silent': false, 'segments': args['segments']},
      },
    };
    return _play(wrapped, holdFor: holdFor);
  }

  /// `renew_playback`：只为正在进行的输出续期，**不重放波形**。
  ///
  /// 关键区别就在这里：用户说「再来五分钟」时，如果走 `play_waveform`，
  /// 波形会从头开始（正在渐强的段落被打断，听感是「突然掉回起点」）；
  /// 续期只把授权往后推，输出内容一点不动。
  @override
  Future<ToolResult> renewPlayback({Duration? request}) async {
    final safety = _ref.read(bleConnectionManagerProvider).safety;
    if (!safety.isSessionActive) {
      return ToolResult.fail(
        'no_active_session',
        '当前没有正在进行的波形输出，无法续期',
        hint: '需要先调用 play_waveform（可带 hold_seconds）开始输出',
      );
    }

    final grant = safety.renewSession(request: request);
    if (!grant.isOk) {
      return ToolResult.fail(
        'renew_denied',
        grant.reason ?? '续期被拒绝',
        hint: '请告知用户已到单次最长输出上限；用户需先停止输出才能重新开始计时',
      );
    }

    return ToolResult.ok(<String, dynamic>{
      'granted_seconds': grant.granted.inSeconds,
      'expires_in_ms': safety.sessionRemaining.inMilliseconds,
      'capped': grant.capped,
      'note': grant.capped
          ? '申请时长超过单次最长输出上限的剩余额度，已按剩余额度批准；到点后会强制归零'
          : '已续期，输出会继续保持到新授权结束',
    });
  }

  Future<ToolResult> _play(Map<String, dynamic> waveformJson, {Duration? holdFor}) async {
    // **生成与播放解耦（2026-10-08）**：波形合成是纯本地计算，不需要设备。
    // 未连接时照常生成（走同样的安全层削减），注册进 AI 波形注册表供
    // 气泡预览与「保存到我的波形」；已连接才真正播放。
    // 旧逻辑直接回填 device_disconnected，模型在未连接时会不敢生成 ——
    // 而用户「先聊聊想要什么波形」恰恰是不连设备时最常见的用法。
    final parsed = WaveSpec.parse(waveformJson);
    final spec = parsed.fold(
      (failure) => null,
      (value) => value,
    );
    if (spec == null) {
      // 把解析器的**具体原因**透传给模型 —— 只说「无法解析」的话，
      // 模型只会原样重试同一份参数，永远修不对。
      final reason = parsed.fold(
        (failure) => failure.message,
        (_) => '未知原因',
      );
      return ToolResult.fail(
        'invalid_args',
        '波形参数无法解析：$reason',
        hint: '请对照工具说明里的 waveform JSON 结构修正后重试；'
            '通道键名用 a/b，曲线 type 只接受 plateau/ramp/pulse/sine/random_walk/chaotic',
      );
    }

    final manager = _ref.read(bleConnectionManagerProvider);
    final outcome = WaveformSynthesizer.synthesize(spec, guard: manager.safety);

    // 注册进会话级注册表：气泡预览卡按 waveformId 找回 pattern。
    _ref.read(aiWaveformsProvider.notifier).register(outcome.pattern);

    final pattern = outcome.pattern;
    final link = _ref.read(deviceLinkProvider);
    final connected = link.isConnected;

    // 已连接 → 走播放（后启动者抢占前者，WavePlaybackController 既定语义）。
    // [holdFor] 非 null 时长时输出：波形循环播放到授权结束。
    SessionGrant? grant;
    if (connected) {
      final started = _ref.read(wavePlaybackProvider.notifier).play(outcome.pattern, holdFor: holdFor);
      // 额度已用尽：控制器没有开始播放。此时要如实告诉模型「没放成」，
      // 否则它会以为在播而继续描述感受，用户面对的是静默设备。
      if (!started.isOk) {
        return ToolResult.fail(
          'session_exhausted',
          started.reason ?? '已达单次最长输出上限，未开始播放',
          hint: '请告知用户需要先停止当前输出再重新开始；不要立即重试同一调用',
        );
      }
      grant = started;
    }

    return ToolResult.ok(<String, dynamic>{
      'waveformId': pattern.id,
      'name': pattern.name,
      'frames': pattern.frames.length,
      'duration_ms': pattern.frames.length * 100,
      'peakStrengthA': outcome.appliedPeak[ChannelId.a] ?? 0,
      'peakStrengthB': outcome.appliedPeak[ChannelId.b] ?? 0,
      'clamped': outcome.clamped,
      if (outcome.clamped)
        'clampNote': outcome.notes.isEmpty ? '强度峰值已被安全上限削减' : outcome.notes.join('；'),
      // 长时输出的真实授权（只有申请了 hold 且真的在播才回填）。
      if (grant != null && holdFor != null) ...<String, dynamic>{
        'hold_seconds': grant.granted.inSeconds,
        'expires_in_ms': _ref.read(bleConnectionManagerProvider).safety.sessionRemaining.inMilliseconds,
        'looping': true,
        if (grant.capped)
          'holdNote': '申请 ${holdFor.inSeconds}s，受单次最长输出上限限制，实际批准 ${grant.granted.inSeconds}s',
      },
      if (!connected)
        'preview': true,
      if (!connected)
        'note': '设备未连接：波形已生成并展示预览，未播放。'
            '用户可在气泡中保存它，连接设备后可再次请求播放',
    });
  }
}

// ==================================================================
// 输出计划端口
// ==================================================================

/// `schedule_output_plan` / `cancel_output_plan` 的 wiring。
///
/// ## 为什么解析放在这里而不是工具定义里
///
/// `core/llm` 不能 import `features/waveform`（红线 6），所以工具层只拿到
/// 原始 JSON；把「上限」这种运行期配置（`SafetyConfig.maxSessionTotalDuration`）
/// 也一并在这里注入，解析函数本身就不必知道安全配置的存在。
final class _RiverpodPlanPort implements PlanControlPort {
  _RiverpodPlanPort(this._ref);

  final Ref _ref;

  @override
  Future<ToolResult> start(Map<String, dynamic> planJson) async {
    final maxTotalMs = _ref.read(safetyConfigProvider).maxSessionTotalDuration.inMilliseconds;
    final parsed = OutputPlan.parse(planJson, maxTotalMs: maxTotalMs);
    final plan = parsed.fold((_) => null, (value) => value);

    if (plan == null) {
      final reason = parsed.fold((failure) => failure.message, (_) => '未知原因');
      return ToolResult.fail(
        'invalid_args',
        '计划无法解析：$reason',
        hint: '检查 steps 里每一步的 at_seconds 与 action；'
            'play_waveform 需要 waveform（结构与 play_waveform 工具一致），'
            'set_strength 需要 value',
      );
    }

    final started = await _ref.read(outputPlanProvider.notifier).start(plan);
    if (!started.isOk) {
      return ToolResult.fail(
        'plan_rejected',
        started.error ?? '计划启动被拒绝',
        hint: '先确保设备已连接且不在急停态；若已达单次最长输出上限，请先停止当前输出',
      );
    }

    final grant = started.grant;
    return ToolResult.ok(<String, dynamic>{
      'accepted': true,
      'name': plan.name,
      'steps': plan.steps.length,
      'total_seconds': plan.totalMs ~/ 1000,
      'first_step': plan.steps.first.summary,
      'last_step': plan.steps.last.summary,
      if (grant != null) 'granted_seconds': grant.granted.inSeconds,
      if (grant?.capped ?? false)
        'note': '计划已开始，但总时长被「单次最长输出」上限压缩到 ${grant!.granted.inSeconds}s；'
            '请如实告知用户，到期后需要用户重新发起',
      if (!(grant?.capped ?? false))
        'note': '计划已开始：客户端会按时间轴自动执行，用户不需要再说话。'
            '如需提前结束请调用 cancel_output_plan 或 emergency_stop',
    });
  }

  @override
  Future<ToolResult> cancel() async {
    final controller = _ref.read(outputPlanProvider.notifier);
    if (!_ref.read(outputPlanProvider).isRunning) {
      return ToolResult.fail(
        'no_active_plan',
        '当前没有正在执行的计划',
        hint: '如果这是用户要求「停下来」，直接用 stop_waveform 或 emergency_stop',
      );
    }

    await controller.cancel(reason: '模型请求取消计划');
    return ToolResult.ok(<String, dynamic>{
      'cancelled': true,
      'note': _ref.read(outputPlanProvider).lastNote ?? '计划已取消',
    });
  }
}
