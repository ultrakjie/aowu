import 'package:meta/meta.dart';

import '../../../core/error/app_failure.dart';
import '../../../core/error/result.dart';
import '../../../core/utils/json_coerce.dart';

/// 计划里一步能做的动作。
///
/// 刻意只有三种：它们覆盖了「持续输出」的全部可编排行为，且每一种都能
/// 直接映射到一个既有工具（`play_waveform` / `set_strength` / `stop_waveform`）。
/// **不开放任意工具调用**：计划是无人值守执行的，让模型在计划里塞
/// `set_soft_limit` 之类的工具，等于把「离线授权」变成了「离线提权」。
enum PlanActionKind {
  playWaveform('play_waveform', '播放波形'),
  setStrength('set_strength', '调整强度'),
  stopWaveform('stop_waveform', '停止波形');

  const PlanActionKind(this.wireName, this.label);

  final String wireName;
  final String label;

  static PlanActionKind? fromWire(Object? value) {
    final text = JsonCoerce.asString(value);
    if (text == null) return null;
    for (final kind in values) {
      if (kind.wireName == text) return kind;
    }
    return null;
  }
}

/// 计划中的一步：在「计划开始后第 [atMs] 毫秒」执行 [kind]。
@immutable
class PlanStep {
  const PlanStep({
    required this.atMs,
    required this.kind,
    this.channel,
    this.mode,
    this.value,
    this.waveform,
    this.holdMs,
  });

  /// 相对计划开始的偏移（毫秒）。
  final int atMs;

  final PlanActionKind kind;

  /// a / b / both。仅 [PlanActionKind.setStrength] 与 [PlanActionKind.stopWaveform] 有效。
  final String? channel;

  /// set / increase / decrease。仅 setStrength 有效。
  final String? mode;

  /// 目标强度值（0–200）。仅 setStrength 有效。
  final int? value;

  /// spec 模式的波形 JSON。仅 playWaveform 有效。
  final Map<String, dynamic>? waveform;

  /// 该波形持续多久（毫秒）。null = 播一遍。
  final int? holdMs;

  /// 给 UI / 日志的一句话描述。
  String get summary => switch (kind) {
        PlanActionKind.playWaveform =>
          '播放「${JsonCoerce.asString(waveform?['name']) ?? '波形'}」'
              '${holdMs == null ? '' : '（${(holdMs! / 1000).toStringAsFixed(0)}s）'}',
        PlanActionKind.setStrength =>
          '${_channelLabel(channel)}强度 ${_modeLabel(mode)} ${value ?? 0}',
        PlanActionKind.stopWaveform => '停止${_channelLabel(channel)}波形',
      };

  static String _channelLabel(String? channel) => switch (channel) {
        'b' => 'B 通道',
        'both' => 'A+B ',
        _ => 'A 通道',
      };

  static String _modeLabel(String? mode) => switch (mode) {
        'increase' => '增加',
        'decrease' => '减少',
        _ => '设为',
      };

  /// 解析单步。[forcedAtMs] 用于 repeat 展开时覆盖 `at_seconds`。
  static PlanStep? fromJson(Map<String, dynamic> json, {int? forcedAtMs}) {
    final atSeconds = JsonCoerce.asDouble(json['at_seconds']);
    final atMs = forcedAtMs ?? (atSeconds == null ? null : (atSeconds * 1000).round());
    if (atMs == null) return null;

    final kind = PlanActionKind.fromWire(json['action']);
    if (kind == null) return null;

    switch (kind) {
      case PlanActionKind.playWaveform:
        final waveform = JsonCoerce.asMap(json['waveform']);
        if (waveform == null) return null;
        final holdSeconds = JsonCoerce.asInt(json['hold_seconds']);
        return PlanStep(
          atMs: atMs,
          kind: kind,
          waveform: waveform,
          holdMs: holdSeconds != null && holdSeconds > 0 ? holdSeconds * 1000 : null,
        );
      case PlanActionKind.setStrength:
        final value = JsonCoerce.asInt(json['value']);
        if (value == null) return null;
        return PlanStep(
          atMs: atMs,
          kind: kind,
          channel: JsonCoerce.asString(json['channel']) ?? 'a',
          mode: JsonCoerce.asString(json['mode']) ?? 'set',
          value: value,
        );
      case PlanActionKind.stopWaveform:
        return PlanStep(
          atMs: atMs,
          kind: kind,
          channel: JsonCoerce.asString(json['channel']) ?? 'both',
        );
    }
  }

  @override
  bool operator ==(Object other) =>
      other is PlanStep &&
      other.atMs == atMs &&
      other.kind == kind &&
      other.channel == channel &&
      other.mode == mode &&
      other.value == value &&
      other.holdMs == holdMs;

  @override
  int get hashCode => Object.hash(atMs, kind, channel, mode, value, holdMs);

  @override
  String toString() => 'PlanStep(${atMs}ms, ${kind.wireName}, $summary)';
}

/// 一份输出计划：在 [totalMs] 内按时间轴执行 [steps]。
///
/// ## 为什么由客户端执行而不是「定时唤醒大模型」
///
/// 「每 30 秒加一点强度」如果用「定时再调一次 LLM」实现，会有三个问题：
/// 一次网络往返 1–3 秒（动作必然迟到）、每步都要付费、而且模型每次
/// 都可能给出不一致的决策。计划化之后，模型只做**一次**规划，客户端按
/// 毫秒级时间轴执行 —— 确定性、零成本、可预测。
///
/// 代价是计划是静态的：用户中途改变主意时，新一轮对话会取消旧计划并
/// 提交新计划（这是可接受的，因为「改主意」本来就要经过一次模型调用）。
@immutable
class OutputPlan {
  const OutputPlan({
    required this.name,
    required this.totalMs,
    required this.steps,
    this.description,
  });

  final String name;
  final int totalMs;

  /// 已按 [PlanStep.atMs] 升序排列（同一时刻保持提交顺序）。
  final List<PlanStep> steps;

  final String? description;

  /// 计划里最早的动作是否就在起点。
  bool get startsImmediately => steps.isNotEmpty && steps.first.atMs == 0;

  Duration get total => Duration(milliseconds: totalMs);

  /// 解析并校验一份计划 JSON。
  ///
  /// [maxTotalMs] 来自 `SafetyConfig.maxSessionTotalDuration` —— 计划的
  /// 总时长天花板与单次输出一致，不另外发明一个更大的数字。
  static Result<OutputPlan> parse(
    Object? source, {
    required int maxTotalMs,
    int maxSteps = 60,
  }) {
    final json = source is Map<String, dynamic> ? source : JsonCoerce.asMap(source);
    if (json == null) {
      return Result.err(const ProtocolFailure('计划必须是 JSON 对象'));
    }

    final name = JsonCoerce.asString(json['name'])?.trim();
    if (name == null || name.isEmpty) {
      return Result.err(const ProtocolFailure('计划缺少 name（给它起个中文短名）'));
    }

    final totalSeconds = JsonCoerce.asDouble(json['total_seconds']);
    if (totalSeconds == null || totalSeconds <= 0) {
      return Result.err(const ProtocolFailure('total_seconds 必须是正数'));
    }
    final totalMs = (totalSeconds * 1000).round();
    if (totalMs > maxTotalMs) {
      return Result.err(
        ProtocolFailure(
          '计划总时长 ${totalSeconds.toStringAsFixed(0)}s 超过单次最长输出上限 '
          '${(maxTotalMs / 60000).toStringAsFixed(0)} 分钟',
        ),
      );
    }

    final steps = <PlanStep>[];

    final rawList = json['steps'];
    final hasSteps = rawList is List && rawList.isNotEmpty;
    if (hasSteps) {
      for (final item in rawList) {
        final raw = JsonCoerce.asMap(item);
        final step = raw == null ? null : PlanStep.fromJson(raw);
        if (step == null) {
          return Result.err(
            const ProtocolFailure(
              'steps 里有无法解析的一步：需要 at_seconds 与合法 action，'
              'play_waveform 还要 waveform，set_strength 还要 value',
            ),
          );
        }
        steps.add(step);
      }
    } else {
      // 简写：repeat + action →「每 interval 秒重复同一动作 count 次」。
      // 模型写「每 30 秒加强 5，持续 10 分钟」时，这样比手写 20 个 step
      // 省十几倍 token，也不容易把时间戳写错位。
      final repeat = JsonCoerce.asMap(json['repeat']);
      final action = JsonCoerce.asMap(json['action']);
      if (repeat == null || action == null) {
        return Result.err(
          const ProtocolFailure('计划需要 steps，或者 repeat + action 两者齐全'),
        );
      }

      final intervalSeconds = JsonCoerce.asDouble(repeat['interval_seconds']);
      final count = JsonCoerce.asInt(repeat['count']);
      if (intervalSeconds == null || intervalSeconds <= 0 || count == null || count <= 0) {
        return Result.err(
          const ProtocolFailure('repeat 需要正的 interval_seconds 与 count'),
        );
      }
      if (count > maxSteps) {
        return Result.err(ProtocolFailure('repeat.count 不能超过 $maxSteps 步'));
      }

      for (var i = 0; i < count; i++) {
        final step = PlanStep.fromJson(action, forcedAtMs: (i * intervalSeconds * 1000).round());
        if (step == null) {
          return Result.err(const ProtocolFailure('action 无法解析，请检查其字段是否完整'));
        }
        steps.add(step);
      }
    }

    if (steps.isEmpty) {
      return Result.err(const ProtocolFailure('计划至少要有一步'));
    }
    if (steps.length > maxSteps) {
      return Result.err(ProtocolFailure('计划最多 $maxSteps 步，当前 ${steps.length} 步'));
    }

    for (final step in steps) {
      if (step.atMs < 0) {
        return Result.err(const ProtocolFailure('at_seconds 不能为负'));
      }
      if (step.atMs >= totalMs) {
        return Result.err(
          ProtocolFailure(
            '有动作排在 ${(step.atMs / 1000).toStringAsFixed(0)}s，'
            '超出了计划总时长 ${totalSeconds.toStringAsFixed(0)}s',
          ),
        );
      }
    }

    // 稳定排序：同一时刻的多个动作保持提交顺序（先设强度再播波形 与
    // 先播再设 的听感不同，不能靠排序随机决定）。
    final sorted = <PlanStep>[...steps]..sort((a, b) => a.atMs.compareTo(b.atMs));

    return Result.ok(
      OutputPlan(
        name: name,
        totalMs: totalMs,
        steps: List<PlanStep>.unmodifiable(sorted),
        description: JsonCoerce.asString(json['description']),
      ),
    );
  }

  @override
  bool operator ==(Object other) =>
      other is OutputPlan &&
      other.name == name &&
      other.totalMs == totalMs &&
      other.description == description &&
      _listEquals(other.steps, steps);

  @override
  int get hashCode => Object.hash(name, totalMs, description, Object.hashAll(steps));

  @override
  String toString() => 'OutputPlan($name, ${totalMs}ms, ${steps.length} 步)';

  static bool _listEquals(List<PlanStep> a, List<PlanStep> b) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (a[i] != b[i]) return false;
    }
    return true;
  }
}
