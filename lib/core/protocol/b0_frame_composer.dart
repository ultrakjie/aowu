import 'package:meta/meta.dart';

import 'coyote_frame_codec.dart';
import 'strength_parse_mode.dart';
import 'waveform_models.dart';

/// 意图优先级。rank 越小越优先。
enum B0IntentPriority {
  /// 安全归零 / 紧急停止。独占整帧。
  safetyOverride(0),

  /// 波形数据（AI 生成或波形库回放）。
  wave(1),

  /// 通道强度修改（手动滑条或 AI 的 set_strength）。
  strength(2),

  /// 心跳保活。由合成器内部实现，不对外注册。
  keepAlive(3);

  const B0IntentPriority(this.rank);

  final int rank;
}

/// 一帧内要下发的强度指令。
///
/// 因为协议的 seq / mode 是**两通道共用**的一组 4bit + 一个序列号，
/// A、B 在一个 tick 内只能使用同一种 mode。
@immutable
class StrengthDirective {
  const StrengthDirective({
    this.sequence = 0,
    this.modeA = StrengthParseMode.none,
    this.modeB = StrengthParseMode.none,
    this.settingA = 0,
    this.settingB = 0,
  });

  /// 什么都不做：序列号 0，两通道 mode 均为 none。
  static const StrengthDirective none = StrengthDirective();

  /// 序列号 0–15。为 0 时设备不回报 B1；非 0 时须等到同序列号的 B1 才能再次改强度。
  final int sequence;

  final StrengthParseMode modeA;
  final StrengthParseMode modeB;
  final int settingA;
  final int settingB;

  bool get isNoop => modeA == StrengthParseMode.none && modeB == StrengthParseMode.none;

  @override
  String toString() => 'StrengthDirective(seq: $sequence, ${modeA.name}/${modeB.name}, $settingA/$settingB)';
}

/// 某个意图源在本 tick 想贡献的内容。
@immutable
class B0Intent {
  const B0Intent({this.wave, this.strength, this.override});

  /// 若提供，占用本帧的波形字段（A/B 各 4 组频率与强度）。
  final WaveFrame? wave;

  /// 若提供，占用本帧的 seq / mode / 两通道强度设定值。
  final StrengthDirective? strength;

  /// 完全接管整帧，忽略其余所有意图。仅用于安全归零。
  final B0Payload? override;

  /// 该意图是否值得写出一帧。
  ///
  /// 「no-op 强度指令 + 无波形」不算：它既不改强度也没有波形内容，
  /// 让合成器退化成心跳逻辑即可，避免空闲时每 100ms 白发一帧。
  bool get isMeaningful => override != null || wave != null || (strength != null && !strength!.isNoop);
}

/// 可向 [B0FrameComposer] 注册的意图源。
abstract interface class B0IntentSource {
  B0IntentPriority get priority;

  /// 产出本 tick 的意图。返回 null 表示本 tick 不参与。
  B0Intent? contribute(int tickIndex, DateTime at);

  /// 仅当该源的意图**真的被写进帧**之后回调。
  ///
  /// 用于推进波形播放位置、释放强度握手的门控。被更高优先级抢占时不会触发，
  /// 这一点很关键 —— 否则被安全归零打断时，波形位置会错误地前进。
  void onFrameSent(int tickIndex);
}

/// B0 帧合成器。
///
/// ## 为什么必须存在
///
/// 协议要求「两通道强度 + 两通道波形数据」压在同一条 20 字节 B0 里，每 100ms 写一次。
/// 而系统里同时存在多个 B0 生产者：安全归零、波形播放、手动/AI 强度修改。
///
/// 如果各自独立发送，同一个 tick 会写出多条 B0，后写的那条 `mode = 0b00`
/// 会把前一条的强度修改**静默抹掉**（设备不会报错，只是没生效）。
///
/// 因此所有生产者都必须把意图交给本类，由它按优先级合成**唯一一帧**。
class B0FrameComposer {
  B0FrameComposer({this.keepAliveAfter = const Duration(seconds: 3)});

  /// 空闲多久之后开始发静默保活帧。
  final Duration keepAliveAfter;

  final List<B0IntentSource> _sources = <B0IntentSource>[];

  DateTime? _lastWriteAt;
  int _framesSent = 0;

  B0Payload? _pendingOverride;
  int _pendingOverrideTicks = 0;

  List<B0IntentSource> get sources => List.unmodifiable(_sources);

  /// 上一次真正写出的时刻。null 表示从未写过。
  DateTime? get lastWriteAt => _lastWriteAt;

  int get framesSent => _framesSent;

  void register(B0IntentSource source) {
    if (_sources.contains(source)) return;
    _sources.add(source);
  }

  void unregister(B0IntentSource source) => _sources.remove(source);

  void unregisterAll() => _sources.clear();

  /// 请求在接下来的 [ticks] 个 tick 内独占整帧。用于紧急停止与安全归零。
  ///
  /// 用多个 tick 而不是一帧，是因为 BLE 写入可能丢包，而这是安全动作，值得冗余。
  void requestOverride(B0Payload payload, {int ticks = 3}) {
    _pendingOverride = payload;
    _pendingOverrideTicks = ticks < 1 ? 1 : ticks;
  }

  void cancelOverride() {
    _pendingOverride = null;
    _pendingOverrideTicks = 0;
  }

  /// 合成本 tick 应写出的帧。返回 null 表示本 tick 无需写入。
  ///
  /// [consume] 为 false 时不推进任何状态（供 UI 的「下一帧预览」使用）。
  B0Payload? compose(int tickIndex, DateTime at, {bool consume = true}) {
    // 1) 安全覆盖优先级最高，且独占。
    final pending = _pendingOverride;
    if (pending != null && _pendingOverrideTicks > 0) {
      if (consume) {
        _pendingOverrideTicks -= 1;
        if (_pendingOverrideTicks <= 0) {
          _pendingOverride = null;
        }
        _recordWrite(at);
      }
      return pending;
    }

    // 2) 收集并按时序优先级排序。
    final collected = <(B0IntentSource source, B0Intent intent)>[];
    for (final source in _sources) {
      final intent = source.contribute(tickIndex, at);
      if (intent == null || !intent.isMeaningful) continue;
      collected.add((source, intent));
    }

    final immediateOverride = collected.where((e) => e.$2.override != null).toList();
    if (immediateOverride.isNotEmpty) {
      final source = immediateOverride.first.$1;
      final payload = immediateOverride.first.$2.override!;
      if (consume) {
        source.onFrameSent(tickIndex);
        _recordWrite(at);
      }
      return payload;
    }

    if (collected.isEmpty) {
      // 3) 无任何意图 → 视空闲时长决定是否发保活帧。
      final last = _lastWriteAt;
      final idle = last == null ? null : at.difference(last);
      final needKeepAlive = last == null || (idle != null && idle >= keepAliveAfter);
      if (!needKeepAlive) return null;
      if (consume) _recordWrite(at);
      return const B0Payload();
    }

    collected.sort((x, y) => x.$1.priority.rank.compareTo(y.$1.priority.rank));

    WaveFrame? wave;
    StrengthDirective? strength;
    final usedSources = <B0IntentSource>[];

    for (final (source, intent) in collected) {
      var contributed = false;
      if (wave == null && intent.wave != null) {
        wave = intent.wave;
        contributed = true;
      }
      if (strength == null && intent.strength != null) {
        strength = intent.strength;
        contributed = true;
      }
      if (contributed) usedSources.add(source);
    }

    final payload = B0Payload(
      sequence: strength?.sequence ?? 0,
      modeA: strength?.modeA ?? StrengthParseMode.none,
      modeB: strength?.modeB ?? StrengthParseMode.none,
      strengthSettingA: strength?.settingA ?? 0,
      strengthSettingB: strength?.settingB ?? 0,
      wave: wave ?? WaveFrame.muted,
    );

    if (consume) {
      for (final source in usedSources) {
        source.onFrameSent(tickIndex);
      }
      _recordWrite(at);
    }
    return payload;
  }

  /// 只预览不消耗状态 —— 用于设备页展示「下一个 100ms 会发出什么」。
  B0Payload? previewCompose(int tickIndex, DateTime at) => compose(tickIndex, at, consume: false);

  void _recordWrite(DateTime at) {
    _lastWriteAt = at;
    _framesSent += 1;
  }

  /// 复位统计与覆盖状态。断线重连时调用。
  void reset() {
    _lastWriteAt = null;
    _framesSent = 0;
    cancelOverride();
  }
}
