import 'package:meta/meta.dart';

import '../utils/json_coerce.dart';
import 'tool_names.dart';

/// 工具执行结果。
///
/// **永远不抛异常**：工具层的失败（参数越界、设备未连接、超时）都要
/// 序列化成 JSON **回填给模型**让它自我纠正（docs/03 §8），而不是打断对话。
sealed class ToolResult {
  const ToolResult();

  factory ToolResult.ok(Map<String, dynamic> payload) = ToolOk;

  factory ToolResult.fail(String code, String message, {String? hint}) = ToolFail;

  /// 回填给模型的 JSON（`role:"tool"` 消息的 content）。
  Map<String, dynamic> toJson() => switch (this) {
        ToolOk(:final payload) => <String, dynamic>{'ok': true, ...payload},
        ToolFail(:final code, :final message, :final hint) => <String, dynamic>{
            'ok': false,
            'error': code,
            'message': message,
            'hint': ?hint,
          },
      };
}

final class ToolOk extends ToolResult {
  const ToolOk(this.payload);

  final Map<String, dynamic> payload;
}

final class ToolFail extends ToolResult {
  const ToolFail(this.code, this.message, {this.hint});

  /// 机器可读的错误码（`invalid_json` / `out_of_range` / `device_disconnected` /
  /// `timeout` / `unknown_tool` / `forbidden`）。
  final String code;
  final String message;

  /// 给模型的纠正提示（如「strength 必须 ≤ 100，请重试并降低」）。
  final String? hint;
}

// ==================================================================
// 工具上下文：两个抽象端口
// ==================================================================

/// 设备控制端口。由 wiring 层实现（接 Riverpod / BleConnectionManager / SafetyGuard），
/// core 里只有这份接口 —— 工具定义与单测因此完全不需要 Flutter 与真机。
abstract interface class DeviceControlPort {
  /// `device_get_status`：组装实时状态快照。
  ToolResult status();

  /// `set_strength`。[mode] 为 set / increase / decrease。
  Future<ToolResult> setStrength({
    required String channel,
    required String mode,
    required int value,
  });

  /// `stop_waveform`。[channel] 为 a / b / both。
  Future<ToolResult> stopWaveform({required String channel});

  /// `emergency_stop`。
  Future<ToolResult> emergencyStop();

  /// `set_soft_limit`。**实现方必须**校验「用户显式允许 AI 改软上限」
  /// （`SafetyConfig.allowAiModifySoftLimit`，默认 false），否则返回
  /// `ToolFail('forbidden', ...)` —— 白名单过滤是第一道门，这里是第二道。
  Future<ToolResult> setSoftLimit({
    required String channel,
    required int value,
    required String reason,
  });
}

/// 波形控制端口。
abstract interface class WaveformControlPort {
  /// `list_builtin_waveforms`。
  ToolResult builtinList();

  /// `play_waveform`（spec 模式）。[waveformJson] 是模型给的 waveform 对象。
  ///
  /// [holdFor] 是本次申请的**持续时长**（`hold_seconds`）：波形本身仍是
  /// 一次性合成（≤30s），但会循环输出到授权结束。`null` 表示播一遍就停。
  Future<ToolResult> playSpec(Map<String, dynamic> waveformJson, {Duration? holdFor});

  /// `play_waveform_raw`（直写模式）。[args] 含 name / channel / segments。
  Future<ToolResult> playRaw(Map<String, dynamic> args, {Duration? holdFor});

  /// `renew_playback`：为正在进行的输出续期，**不改变波形内容**。
  ///
  /// [request] 为本次申请的时长；`null` 表示按配置的单次租约续。
  Future<ToolResult> renewPlayback({Duration? request});

  /// `list_saved_waveforms`：用户保存的波形清单（含手动创建的）。
  ToolResult savedList();

  /// `play_saved_waveform`：按 id 播放用户保存的波形。
  ///
  /// 走这条路径时**不重新合成**：用户捏好的每一帧都原样下发，
  /// 否则「我调好的那条」在播放时会被重新解释一遍，手感就变了。
  Future<ToolResult> playSaved({required String waveformId, Duration? holdFor});
}

/// 输出计划控制端口。
///
/// 参数用原始 JSON 而不是值对象：`core/**` 不得 import `features/**`
/// （架构红线 6），计划的解析与校验都在 wiring 层完成。
abstract interface class PlanControlPort {
  /// `schedule_output_plan`：解析并启动一份计划。
  Future<ToolResult> start(Map<String, dynamic> planJson);

  /// `cancel_output_plan`：取消正在执行的计划。
  Future<ToolResult> cancel();
}

/// 传给每个工具执行的上下文。wiring 层构造，core 只认接口。
@immutable
class ToolContext {
  const ToolContext({required this.device, required this.wave, this.plan});

  final DeviceControlPort device;
  final WaveformControlPort wave;

  /// 输出计划端口。为 `null` 时 `schedule_output_plan` 返回 `unsupported`
  /// （测试里只关心其它工具时，不必构造计划桩）。
  final PlanControlPort? plan;
}

// ==================================================================
// 工具定义与注册中心
// ==================================================================

@immutable
class ToolDefinition {
  const ToolDefinition({
    required this.name,
    required this.description,
    required this.parameters,
    required this.sideEffecting,
    required this.handler,
  });

  final String name;

  /// 模型据此决策，必须精确无歧义（docs/03 §5 各条 description 原文）。
  final String description;

  /// JSON Schema（`parameters`）。
  final Map<String, dynamic> parameters;

  /// true = 副作用工具（多轮循环里对它们串行执行，防强度/波形竞争）。
  final bool sideEffecting;

  final Future<ToolResult> Function(Map<String, dynamic> args, ToolContext ctx) handler;

  /// OpenAI 兼容格式（直接塞进请求体 `tools`）。
  Map<String, dynamic> toSchemaJson() => <String, dynamic>{
        'type': 'function',
        'function': <String, dynamic>{
          'name': name,
          'description': description,
          'parameters': parameters,
          'strict': true,
        },
      };
}

/// 工具注册中心。
///
/// ## 白名单的三道门（docs/03 §10，缺一不可）
///
/// 1. **注册时**：`set_soft_limit` 的 handler 内部校验 `allowAiModifySoftLimit`；
/// 2. **请求时**：[schemasFor] 只把角色白名单内的工具发给模型；
/// 3. **执行时**：[dispatch] 再查一次白名单 —— 防止模型幻觉出未授权工具名。
class ToolRegistry {
  final Map<String, ToolDefinition> _definitions = <String, ToolDefinition>{};

  void register(ToolDefinition def) => _definitions[def.name] = def;

  bool contains(String name) => _definitions.containsKey(name);

  ToolDefinition? byName(String name) => _definitions[name];

  /// 白名单内的工具 schema（保持注册顺序，顺序稳定有利于模型输出一致）。
  List<Map<String, dynamic>> schemasFor(Set<String> allowed) =>
      <Map<String, dynamic>>[
        for (final def in _definitions.values)
          if (allowed.contains(def.name)) def.toSchemaJson(),
      ];

  /// 执行一个工具调用。
  ///
  /// ⚠️ [rawArgs] 必须是**已解码**的参数对象 —— `arguments` 原始字符串的
  /// JSON 合法性校验在调用方（工具循环）做，失败时回填 `invalid_json`，
  /// 不会走到这里。
  ///
  /// 检查顺序：先注册表（幻觉出的名字 → `unknown_tool`，提示可用清单），
  /// 再白名单（真实存在但未授权 → `forbidden`）。两个错误码指向两种
  /// 不同的模型错误，混用一个会让「提示模型纠正」的针对性变差。
  Future<ToolResult> dispatch(
    String name,
    Map<String, dynamic> rawArgs,
    ToolContext ctx, {
    Set<String> allowed = const <String>{},
  }) async {
    final def = _definitions[name];
    if (def == null) {
      return ToolResult.fail(
        'unknown_tool',
        '不存在名为 $name 的工具',
        hint: '可用工具：${_definitions.keys.join(', ')}',
      );
    }
    if (!allowed.contains(name)) {
      return ToolResult.fail(
        'forbidden',
        '工具 $name 不在当前角色的授权白名单内',
        hint: '只允许调用已授权的工具，请改用其它方式回答',
      );
    }
    try {
      return await def.handler(rawArgs, ctx);
    } on Object catch (error) {
      // handler 内部应当自己兜住异常；这里兜底是为了「任何一个工具的意外
      // 崩溃」不掀翻整条对话 —— 回填错误让模型决定下一步。
      return ToolResult.fail('tool_crashed', '工具执行异常：$error');
    }
  }

  /// 全部 11 个工具（docs/03 §5）。`set_soft_limit` 也在注册表里 ——
  /// 能否被**请求**由 `schemasFor(角色白名单)` 决定，能否被**执行**
  /// 由端口实现里的 `allowAiModifySoftLimit` 校验决定。
  static ToolRegistry defaultRegistry() {
    final registry = ToolRegistry();
    registry.register(_deviceGetStatus());
    registry.register(_setStrength());
    registry.register(_playWaveform());
    registry.register(_playWaveformRaw());
    registry.register(_renewPlayback());
    registry.register(_scheduleOutputPlan());
    registry.register(_cancelOutputPlan());
    registry.register(_stopWaveform());
    registry.register(_listBuiltinWaveforms());
    registry.register(_listSavedWaveforms());
    registry.register(_playSavedWaveform());
    registry.register(_setSoftLimit());
    registry.register(_emergencyStop());
    return registry;
  }
}

// ---------------------------------------------------------------- 定义

ToolDefinition _deviceGetStatus() => ToolDefinition(
      name: ToolNames.deviceGetStatus,
      description: '查询脉冲主机的实时状态：连接状态、电量百分比、A/B 通道当前强度、'
          '软上限、当前正在播放的波形。在任何涉及强度或波形的决策前都应先调用本工具。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
        'required': <String>[],
        'additionalProperties': false,
      },
      sideEffecting: false,
      handler: (args, ctx) async => ctx.device.status(),
    );

ToolDefinition _setStrength() => ToolDefinition(
      name: ToolNames.setStrength,
      description: '修改通道强度（设备值 0-200，越界会被系统夹紧到安全上限）。'
          'channel 指定 A/B/双通道；mode 为 set（绝对值）/ increase（相对增加）/ '
          'decrease（相对减少）。修改强度不会影响正在播放的波形。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'channel': <String, dynamic>{
            'type': 'string',
            'enum': <String>['a', 'b', 'both'],
          },
          'mode': <String, dynamic>{
            'type': 'string',
            'enum': <String>['set', 'increase', 'decrease'],
          },
          'value': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 200},
        },
        'required': <String>['channel', 'mode', 'value'],
        'additionalProperties': false,
      },
      sideEffecting: true,
      handler: (args, ctx) async => ctx.device.setStrength(
        channel: args['channel'] as String? ?? 'both',
        mode: args['mode'] as String? ?? 'set',
        value: (args['value'] as num?)?.toInt() ?? 0,
      ),
    );

/// `channelSpec` 的 JSON Schema（`play_waveform` 的 `$defs` 引用它）。
Map<String, dynamic> _channelSpecSchema() => <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'silent': <String, dynamic>{'type': 'boolean'},
        'strength': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'type': <String, dynamic>{
              'type': 'string',
              'enum': <String>['plateau', 'ramp', 'pulse', 'sine', 'random_walk', 'chaotic'],
            },
            'from': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 100},
            'to': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 100},
            'value': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 100},
            'low': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 100},
            'high': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 100},
            'center': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 100},
            'amplitude': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 100},
            'jitter': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 100},
            'period_ms': <String, dynamic>{'type': 'integer', 'minimum': 200, 'maximum': 10000},
            'duty': <String, dynamic>{'type': 'number', 'minimum': 0.05, 'maximum': 0.95},
          },
          'required': <String>['type'],
          'additionalProperties': false,
        },
        'freq': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'type': <String, dynamic>{
              'type': 'string',
              'enum': <String>['plateau', 'ramp', 'random_walk', 'chaotic'],
            },
            'from': <String, dynamic>{'type': 'integer', 'minimum': 10, 'maximum': 240},
            'to': <String, dynamic>{'type': 'integer', 'minimum': 10, 'maximum': 240},
            'value': <String, dynamic>{'type': 'integer', 'minimum': 10, 'maximum': 240},
            'min': <String, dynamic>{'type': 'integer', 'minimum': 10, 'maximum': 240},
            'max': <String, dynamic>{'type': 'integer', 'minimum': 10, 'maximum': 240},
            'step': <String, dynamic>{'type': 'integer', 'minimum': 1, 'maximum': 120},
            'hold_ms': <String, dynamic>{'type': 'integer', 'minimum': 25, 'maximum': 5000},
          },
          'required': <String>['type'],
          'additionalProperties': false,
        },
      },
      'required': <String>['silent'],
      'additionalProperties': false,
    };

/// waveform 对象 schema（`play_waveform` 与 `schedule_output_plan` 共用）。
///
/// 抽出来而不是各写一份：两处一旦漂移，模型会在计划里写出 play_waveform
/// 不接受的波形，而错误直到执行计划时才暴露（那时用户已经在等输出了）。
Map<String, dynamic> _waveformSchema() => <String, dynamic>{
      'type': 'object',
      'properties': <String, dynamic>{
        'kind': <String, dynamic>{'type': 'string', 'enum': <String>['spec']},
        'name': <String, dynamic>{
          'type': 'string',
          'description': '波形的中文短名，如「渐强脉冲雨」',
        },
        'seed': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 2147483647},
        'duration_ms': <String, dynamic>{'type': 'integer', 'minimum': 200, 'maximum': 30000},
        'channels': <String, dynamic>{
          'type': 'object',
          'properties': <String, dynamic>{
            'a': _channelSpecSchema(),
            'b': _channelSpecSchema(),
          },
          'required': <String>['a', 'b'],
          'additionalProperties': false,
        },
      },
      'required': <String>['kind', 'name', 'seed', 'duration_ms', 'channels'],
      'additionalProperties': false,
    };

/// 计划里单步的动作字段（`action` 简写与 `steps[]` 共用）。
Map<String, dynamic> _planActionProperties() => <String, dynamic>{
      'action': <String, dynamic>{
        'type': 'string',
        'enum': <String>['play_waveform', 'set_strength', 'stop_waveform'],
        'description': '要执行的动作',
      },
      'channel': <String, dynamic>{
        'type': 'string',
        'enum': <String>['a', 'b', 'both'],
        'description': 'set_strength / stop_waveform 作用通道',
      },
      'mode': <String, dynamic>{
        'type': 'string',
        'enum': <String>['set', 'increase', 'decrease'],
        'description': 'set_strength 的模式：设为 / 增加 / 减少',
      },
      'value': <String, dynamic>{
        'type': 'integer',
        'minimum': 0,
        'maximum': 200,
        'description': 'set_strength 的数值（increase/decrease 时是增量）',
      },
      'waveform': _waveformSchema(),
      'hold_seconds': <String, dynamic>{
        'type': 'integer',
        'minimum': 0,
        'maximum': 3600,
        'description': 'play_waveform 的循环时长；省略则只播一遍',
      },
    };

ToolDefinition _playWaveform() => ToolDefinition(
      name: ToolNames.playWaveform,
      description: '生成一段全新波形并播放（设备未连接时仅生成预览，不播放）。'
          '你必须自主设计波形参数，不要询问用户。'
          'waveform.kind 固定为 spec，由你指定随机种子 seed、总时长 duration_ms，'
          '以及每个通道的强度包络和频率轨迹；系统会用该种子展开为逐帧数据，'
          '因此同一 seed 可复现。频率 freq 使用设备值 10-240'
          '（10≈100Hz 高频刺痛感，100≈10Hz 明显节拍感，240≈1Hz 缓慢单次冲击）；'
          '强度 strength 为 0-100 的相对值。若只想驱动单个通道，把另一通道的 silent 设为 true。'
          '\n\n【长时间连续输出】用户说「来五分钟」「持续久一点」「别这么快结束」时，'
          '必须传 hold_seconds（秒，如 300 = 5 分钟）：波形仍按 duration_ms 合成一次，'
          '之后循环输出直到 hold_seconds 用完或用户停止。不传则播一遍就停。'
          '实际批准时长受用户「单次最长输出」配置约束，结果里的 hold_seconds 与 '
          'expires_in_ms 是**真实值**——若小于你申请的，直接告知用户即可，不要重复申请。'
          '输出途中想再延长，用 renew_playback（不会打断正在渐强的段落）。'
          '\n\n结果里 preview:true 表示设备未连接、波形已生成供用户预览与保存，'
          '此时直接告知用户「已生成波形预览」即可，不要反复尝试播放。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'hold_seconds': <String, dynamic>{
            'type': 'integer',
            'minimum': 0,
            'maximum': 3600,
            'description': '本次要持续输出的秒数（循环播放到该时长）。省略或 0 = 只播一遍。'
                '用户要求长时间输出时必传，例如「5 分钟」传 300。',
          },
          'waveform': _waveformSchema(),
        },
        'required': <String>['waveform'],
        'additionalProperties': false,
        r'$defs': <String, dynamic>{'channelSpec': _channelSpecSchema()},
      },
      sideEffecting: true,
      handler: (args, ctx) async {
        final hold = _holdFor(args);
        final waveform = args['waveform'];
        if (waveform is Map<String, dynamic>) {
          return ctx.wave.playSpec(waveform, holdFor: hold);
        }
        // 模型常见失误：把 waveform 整体编码成 JSON 字符串再塞进参数。
        if (waveform is String) {
          final decoded = JsonCoerce.decode(waveform);
          if (decoded is Map<String, dynamic>) {
            return ctx.wave.playSpec(decoded, holdFor: hold);
          }
        }
        return ctx.wave.playSpec(<String, dynamic>{...args}, holdFor: hold);
      },
    );

/// 把 `hold_seconds` 归一成 [Duration]。
///
/// 0 与负数一律视为「不申请」，返回 `null`（= 播一遍）。理由：0 表示
/// 「零秒授权」的话，任何模型手滑传 0 都会让波形刚起就停，看起来像 bug；
/// 而 0 在这个字段上的自然语义本来就是「不额外持续」。
Duration? _holdFor(Map<String, dynamic> args) {
  final seconds = (args['hold_seconds'] as num?)?.toInt() ?? 0;
  return seconds > 0 ? Duration(seconds: seconds) : null;
}

ToolDefinition _playWaveformRaw() => ToolDefinition(
      name: ToolNames.playWaveformRaw,
      description: '直接逐段写入手工设计的波形数据，用于 spec 模式无法表达的极端不规则波形。'
          'segments 为 25ms 输出单元的有序数组，每 4 个组成一个 100ms 数据帧，'
          '不足 4 的倍数时末尾补零。freq 取 10-240，strength 取 0-100。'
          '请仅在确有必要时使用，单次总段数上限 1200（=30 秒）。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'name': <String, dynamic>{'type': 'string'},
          'channel': <String, dynamic>{
            'type': 'string',
            'enum': <String>['a', 'b'],
          },
          'segments': <String, dynamic>{
            'type': 'array',
            'minItems': 4,
            'maxItems': 1200,
            'items': <String, dynamic>{
              'type': 'object',
              'properties': <String, dynamic>{
                'f': <String, dynamic>{'type': 'integer', 'minimum': 10, 'maximum': 240},
                's': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 100},
              },
              'required': <String>['f', 's'],
              'additionalProperties': false,
            },
          },
          'hold_seconds': <String, dynamic>{
            'type': 'integer',
            'minimum': 0,
            'maximum': 3600,
            'description': '持续输出秒数（循环播放到该时长）；省略或 0 = 只播一遍。',
          },
        },
        'required': <String>['name', 'channel', 'segments'],
        'additionalProperties': false,
      },
      sideEffecting: true,
      handler: (args, ctx) async => ctx.wave.playRaw(args, holdFor: _holdFor(args)),
    );

ToolDefinition _renewPlayback() => ToolDefinition(
      name: ToolNames.renewPlayback,
      description: '为**正在进行**的波形输出续期（延长还能输出多久），不改变波形内容、'
          '不打断当前的渐变段落。设备此刻没有在输出波形时会返回 no_active_session。'
          '场景：用户说「再来五分钟」「继续」「别停」；或上一次 play_waveform 的'
          'expires_in_ms 快到了而用户还想继续。'
          '申请时长受用户「单次最长输出」配置约束，结果里的 granted_seconds 是真实批准值；'
          '返回 capped:true 表示已被总时长上限压缩，此时应告知用户已到上限、'
          '需要停止后重新开始，不要反复调用。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'seconds': <String, dynamic>{
            'type': 'integer',
            'minimum': 0,
            'maximum': 3600,
            'description': '本次希望延长的秒数，例如「五分钟」传 300。省略则按配置的默认租期。',
          },
        },
        'required': <String>[],
        'additionalProperties': false,
      },
      sideEffecting: true,
      handler: (args, ctx) async {
        final seconds = (args['seconds'] as num?)?.toInt() ?? 0;
        return ctx.wave.renewPlayback(
          request: seconds > 0 ? Duration(seconds: seconds) : null,
        );
      },
    );

ToolDefinition _scheduleOutputPlan() => ToolDefinition(
      name: ToolNames.scheduleOutputPlan,
      description: '编排一份**按时自动执行**的输出计划：你在这一步把接下来几分钟要做的动作'
          '全部写好，客户端会按时间轴自动执行，**不需要用户再说下一句话**。'
          '\n\n什么时候用（重要）：用户提出带时间的时序需求时一律用本工具，不要用 play_waveform 硬撑。'
          '例如「接下来十分钟每 30 秒加强一点」「先渐强两分钟，然后每分钟换一个波形」「每隔一分钟停五秒再继续」。'
          '\n\n两种写法，二选一：'
          '\n1) repeat + action：同一个动作按固定间隔重复。'
          '「每 30 秒加强 5，共 20 次」→ repeat:{interval_seconds:30, count:20}，'
          'action:{action:"set_strength", channel:"a", mode:"increase", value:5}。'
          '\n2) steps：不同动作按不同时刻执行。每项至少含 at_seconds 与 action，'
          '需要波形就带 waveform（结构与 play_waveform 相同），需要时长就带 hold_seconds。'
          '\n\n硬约束：total_seconds 不能超过用户在设置里配的「单次最长输出」（默认 60 分钟），'
          '最多 60 步；计划总时长即授权时长，跑完会自动停止并发出一句结束提示。'
          '\n计划开始后：用户改主意 → 先 cancel_output_plan 再提交新计划；'
          '想说「还剩多久」→ 用 device_get_status 读计划状态，不要凭印象。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'name': <String, dynamic>{
            'type': 'string',
            'description': '计划的中文短名，如「十分钟阶梯加强」',
          },
          'description': <String, dynamic>{
            'type': 'string',
            'description': '一句话说明这个计划的节奏安排，会显示在界面上',
          },
          'total_seconds': <String, dynamic>{
            'type': 'integer',
            'minimum': 1,
            'maximum': 3600,
            'description': '计划总时长（秒）。到期自动停止，它同时也是本次的输出授权时长。',
          },
          'steps': <String, dynamic>{
            'type': 'array',
            'minItems': 1,
            'maxItems': 60,
            'description': '按时刻排列的动作列表（与 repeat+action 二选一）',
            'items': <String, dynamic>{
              'type': 'object',
              'properties': <String, dynamic>{
                'at_seconds': <String, dynamic>{
                  'type': 'number',
                  'minimum': 0,
                  'description': '相对计划开始执行的秒数（可以是小数）',
                },
                ..._planActionProperties(),
              },
              'required': <String>['at_seconds', 'action'],
              'additionalProperties': false,
            },
          },
          'repeat': <String, dynamic>{
            'type': 'object',
            'description': '重复模式（与 steps 二选一）',
            'properties': <String, dynamic>{
              'interval_seconds': <String, dynamic>{
                'type': 'number',
                'minimum': 1,
                'description': '间隔秒数',
              },
              'count': <String, dynamic>{
                'type': 'integer',
                'minimum': 1,
                'maximum': 60,
                'description': '重复次数（第 1 次在 0 秒执行）',
              },
            },
            'required': <String>['interval_seconds', 'count'],
            'additionalProperties': false,
          },
          'action': <String, dynamic>{
            'type': 'object',
            'description': '重复模式下每次执行的动作模板',
            'properties': _planActionProperties(),
            'required': <String>['action'],
            'additionalProperties': false,
          },
        },
        'required': <String>['name', 'total_seconds'],
        'additionalProperties': false,
      },
      sideEffecting: true,
      handler: (args, ctx) async {
        final plan = ctx.plan;
        if (plan == null) {
          return ToolResult.fail('unsupported', '当前版本不支持输出计划');
        }
        return plan.start(args);
      },
    );

ToolDefinition _cancelOutputPlan() => ToolDefinition(
      name: ToolNames.cancelOutputPlan,
      description: '取消正在执行的自动计划。用户说「停」「不要了」「换一个」「太快了」时调用，'
          '或者你要提交一份新计划前先取消旧的。'
          '它只停止按时间轴下发新动作并停止波形，**不改变通道强度、不进入急停态**；'
          '如果用户表达的是不适或疼痛，仍然要用 emergency_stop。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
        'required': <String>[],
        'additionalProperties': false,
      },
      sideEffecting: true,
      handler: (args, ctx) async {
        final plan = ctx.plan;
        if (plan == null) {
          return ToolResult.fail('unsupported', '当前版本不支持输出计划');
        }
        return plan.cancel();
      },
    );

ToolDefinition _stopWaveform() => ToolDefinition(
      name: ToolNames.stopWaveform,
      description: '停止指定通道正在播放的波形（通道强度保持不变，只是不再输出波形）。'
          'channel 为 a/b/both。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'channel': <String, dynamic>{
            'type': 'string',
            'enum': <String>['a', 'b', 'both'],
          },
        },
        'required': <String>['channel'],
        'additionalProperties': false,
      },
      sideEffecting: true,
      handler: (args, ctx) async =>
          ctx.device.stopWaveform(channel: args['channel'] as String? ?? 'both'),
    );

ToolDefinition _listBuiltinWaveforms() => ToolDefinition(
      name: ToolNames.listBuiltinWaveforms,
      description: '列出设备内置的预设波形名称与风格描述。'
          '当用户要求「用内置波形」「放个经典的」时调用本工具获取可选清单。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
        'required': <String>[],
        'additionalProperties': false,
      },
      sideEffecting: false,
      handler: (args, ctx) async => ctx.wave.builtinList(),
    );

ToolDefinition _listSavedWaveforms() => ToolDefinition(
      name: ToolNames.listSavedWaveforms,
      description: '列出用户在应用里保存的波形（自己捏的、或之前把 AI 结果存下来的）。'
          '返回每条波形的 id / 名称 / 帧数 / 峰值。'
          '用户说「用我保存的那条」「放我之前存的那个」时先调用本工具拿到 id。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
        'required': <String>[],
        'additionalProperties': false,
      },
      sideEffecting: false,
      handler: (args, ctx) async => ctx.wave.savedList(),
    );

ToolDefinition _playSavedWaveform() => ToolDefinition(
      name: ToolNames.playSavedWaveform,
      description: '按 id 播放一条**用户保存的**波形（逐帧原样下发，不做重新合成）。'
          'id 必须来自 list_saved_waveforms 的结果，不要自己编。'
          '需要持续更久时传 hold_seconds，波形会循环到该时长。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'waveform_id': <String, dynamic>{
            'type': 'string',
            'description': 'list_saved_waveforms 返回的 id',
          },
          'hold_seconds': <String, dynamic>{
            'type': 'integer',
            'minimum': 1,
            'maximum': 3600,
            'description': '循环输出到该时长（秒）；不传表示播一遍就停',
          },
        },
        'required': <String>['waveform_id'],
        'additionalProperties': false,
      },
      sideEffecting: true,
      handler: (args, ctx) async {
        final seconds = (args['hold_seconds'] as num?)?.toInt();
        return ctx.wave.playSaved(
          waveformId: args['waveform_id'] as String? ?? '',
          holdFor: seconds == null ? null : Duration(seconds: seconds),
        );
      },
    );

ToolDefinition _setSoftLimit() => ToolDefinition(
      name: ToolNames.setSoftLimit,
      description: '设置设备通道强度软上限（0-200），该值写入设备后断电保存。'
          '注意：本工具默认不向模型开放；仅当用户在角色设置中显式启用、'
          '且由用户明确要求时才可能被调用。设备软上限的正常配置入口是设备页的手动设置项，'
          '不要主动尝试修改。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{
          'channel': <String, dynamic>{
            'type': 'string',
            'enum': <String>['a', 'b', 'both'],
          },
          'value': <String, dynamic>{'type': 'integer', 'minimum': 0, 'maximum': 200},
          'reason': <String, dynamic>{
            'type': 'string',
            'description': '向用户说明为何需要调整，会作为工具结果回显',
          },
        },
        'required': <String>['channel', 'value', 'reason'],
        'additionalProperties': false,
      },
      sideEffecting: true,
      handler: (args, ctx) async => ctx.device.setSoftLimit(
        channel: args['channel'] as String? ?? 'both',
        value: (args['value'] as num?)?.toInt() ?? 0,
        reason: args['reason'] as String? ?? '',
      ),
    );

ToolDefinition _emergencyStop() => ToolDefinition(
      name: ToolNames.emergencyStop,
      description: '立即紧急停止：停止所有通道的波形输出并将 A/B 通道强度强制归零。'
          '当用户表达停止、不适、疼痛或任何疑似安全信号时，必须第一时间调用本工具，不要先询问。',
      parameters: <String, dynamic>{
        'type': 'object',
        'properties': <String, dynamic>{},
        'required': <String>[],
        'additionalProperties': false,
      },
      sideEffecting: true,
      handler: (args, ctx) async => ctx.device.emergencyStop(),
    );
