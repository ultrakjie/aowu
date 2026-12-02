import 'package:meta/meta.dart';

import '../../../core/ble/safety_config.dart';
import '../../../core/llm/tool_names.dart';
import '../../../core/utils/id_generator.dart';
import '../../../core/utils/json_coerce.dart';

/// `copyWith` 的哨兵：区分「没传该参数」与「显式置 null」。
const Object _unset = Object();

/// 一个对话角色（人设 + 可用工具 + 强度策略）。
///
/// ## 为什么角色要管工具白名单
///
/// 「陪聊」与「控制设备」是两种完全不同的授权。用户想找个角色纯聊天时，
/// 不该担心它忽然给设备加强度。白名单是**授权边界**，不是产品功能开关 ——
/// 所以它配置在角色上，而不是一个全局开关。
///
/// ## 空集 = 全部禁用（而不是全部允许）
///
/// 这个方向不能反。一个「白名单字段没填」的角色若被理解成「可以用所有工具」，
/// 那么任何一次配置丢失都会静默升级成一个能全权操作设备的助手。
/// 反过来理解，最坏结果只是助手变哑巴，用户点两下就能发现。
@immutable
class ChatRole {
  const ChatRole({
    required this.id,
    required this.name,
    required this.systemPrompt,
    this.avatarEmoji,
    this.greeting,
    this.modelId,
    this.enabledTools = const <String>{},
    this.strengthPolicy = AiStrengthPolicy.inherit,
    this.isBuiltin = false,
    this.createdAt,
  });

  final String id;

  final String name;

  /// 系统提示词。为空时对话会退化成「没有角色设定」，UI 应拦住保存。
  final String systemPrompt;

  /// 头像用 emoji 而非图片：省掉一整套资源管理，且天生支持任意角色数量。
  final String? avatarEmoji;

  /// 开场白。会话创建时作为第一条 assistant 消息插入（不参与计费请求）。
  final String? greeting;

  /// 绑定的模型。`null` = 用当前默认模型。
  ///
  /// 刻意存 id 而非整个 `LlmModel`：模型可能被删除或改参数，
  /// 存副本会让「角色里那份模型」与「设置里那份模型」不一致且无从同步。
  final String? modelId;

  /// 工具白名单。**空集 = 全部禁用**，见类文档。
  final Set<String> enabledTools;

  /// 强度策略覆盖。[AiStrengthPolicy.inherit] = 跟随全局 `SafetyConfig.aiPolicy`。
  final AiStrengthPolicy strengthPolicy;

  /// 内置角色可复制、不可删。
  final bool isBuiltin;

  final DateTime? createdAt;

  /// 展示名：名字 + emoji 前缀（列表里用）。
  String get displayName => avatarEmoji == null ? name : '$avatarEmoji $name';

  /// 是否允许调用某个工具。
  ///
  /// [ToolNames.mandatory] 里的工具（目前只有急停）**永远允许** ——
  /// 与白名单内容无关。这条判断放在这里而不是各调用点，
  /// 是为了让「急停不可被关闭」成为一个无法绕过的事实。
  ///
  /// **未知工具名一律返回 false**：一个没注册的工具不可能被调用，
  /// 此时返回 true 只会让「为什么调了没反应」这类排查更难。
  bool allows(String toolName) {
    if (ToolNames.mandatory.contains(toolName)) return true;
    if (!ToolNames.isKnown(toolName)) return false;
    return enabledTools.contains(toolName);
  }

  /// 实际参与注册的工具列表（白名单 ∩ 已知工具 + 强制工具）。
  ///
  /// 过滤掉未知名字是必要的：旧版本的角色可能存着已改名/已删除的工具，
  /// 直接注册会让模型调用一个不存在的工具。
  Set<String> get effectiveTools => ToolNames.withMandatoryTools(
        enabledTools.where(ToolNames.isKnown),
      );

  ChatRole copyWith({
    String? id,
    String? name,
    String? systemPrompt,
    Object? avatarEmoji = _unset,
    Object? greeting = _unset,
    Object? modelId = _unset,
    Set<String>? enabledTools,
    AiStrengthPolicy? strengthPolicy,
    bool? isBuiltin,
    Object? createdAt = _unset,
  }) {
    return ChatRole(
      id: id ?? this.id,
      name: name ?? this.name,
      systemPrompt: systemPrompt ?? this.systemPrompt,
      avatarEmoji:
          identical(avatarEmoji, _unset) ? this.avatarEmoji : avatarEmoji as String?,
      greeting: identical(greeting, _unset) ? this.greeting : greeting as String?,
      modelId: identical(modelId, _unset) ? this.modelId : modelId as String?,
      // 白名单入口收敛到 withMandatoryTools：任何一次编辑都不可能把急停关掉。
      enabledTools:
          enabledTools == null ? this.enabledTools : ToolNames.withMandatoryTools(enabledTools),
      strengthPolicy: strengthPolicy ?? this.strengthPolicy,
      isBuiltin: isBuiltin ?? this.isBuiltin,
      createdAt: identical(createdAt, _unset) ? this.createdAt : createdAt as DateTime?,
    );
  }

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'systemPrompt': systemPrompt,
        if (avatarEmoji != null) 'avatarEmoji': avatarEmoji,
        if (greeting != null) 'greeting': greeting,
        if (modelId != null) 'modelId': modelId,
        'enabledTools': enabledTools.toList()..sort(),
        'strengthPolicy': strengthPolicy.name,
        'isBuiltin': isBuiltin,
        if (createdAt != null) 'createdAt': createdAt!.toIso8601String(),
      };

  factory ChatRole.fromJson(Map<String, dynamic> json) {
    return ChatRole(
      id: JsonCoerce.asStringOr(json['id'], ''),
      name: JsonCoerce.asStringOr(json['name'], ''),
      systemPrompt: JsonCoerce.asStringOr(json['systemPrompt'], ''),
      avatarEmoji: JsonCoerce.asString(json['avatarEmoji']),
      greeting: JsonCoerce.asString(json['greeting']),
      modelId: JsonCoerce.asString(json['modelId']),
      // 存的是数组，读回后必须补上强制工具 —— 见 allows() 的说明。
      enabledTools: ToolNames.withMandatoryTools(
        JsonCoerce.asStringList(json['enabledTools']),
      ),
      strengthPolicy: AiStrengthPolicy.fromName(
            JsonCoerce.asString(json['strengthPolicy']),
          ) ??
          AiStrengthPolicy.inherit,
      isBuiltin: JsonCoerce.asBoolOr(json['isBuiltin'], false),
      createdAt: JsonCoerce.asDateTime(json['createdAt']),
    );
  }

  /// ⚠️ `enabledTools` 是 `Set`，而 `Set` **没有覆写 `==`**。
  /// 直接用 `other.enabledTools == enabledTools` 比的是引用，结果永远为 false，
  /// 在 Riverpod 3.x 下表现为「角色每次读都被当成新对象 → 疯狂重建」。
  /// 这里手动做语义比较（不引 `setEquals` 是为了让本文件保持不依赖 Flutter）。
  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    if (other is! ChatRole) return false;
    if (other.enabledTools.length != enabledTools.length) return false;
    if (!other.enabledTools.containsAll(enabledTools)) return false;
    return other.id == id &&
        other.name == name &&
        other.systemPrompt == systemPrompt &&
        other.avatarEmoji == avatarEmoji &&
        other.greeting == greeting &&
        other.modelId == modelId &&
        other.strengthPolicy == strengthPolicy &&
        other.isBuiltin == isBuiltin &&
        other.createdAt == createdAt;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        systemPrompt,
        avatarEmoji,
        greeting,
        modelId,
        // 无序哈希：{a,b} 与 {b,a} 必须同 hash，否则 == 判等而 hash 不等，
        // 放进 Set/Map 会出现「查不到」的诡异行为。
        Object.hashAllUnordered(enabledTools),
        strengthPolicy,
        isBuiltin,
        createdAt,
      );

  @override
  String toString() => 'ChatRole($name, tools: ${enabledTools.length}, '
      'policy: ${strengthPolicy.name}, builtin: $isBuiltin)';
}

/// 内置角色。首次启动导入，可复制不可删。
///
/// ## 白名单的三处刻意取舍（与 docs/03 §1.3 的表格有出入，以这里为准）
///
/// 1. **每个角色都含 `emergency_stop`**。文档表格里的「设备管家」只有
///    `device_get_status` —— 那意味着用户对它喊「停！」时，它只会道歉。
///    急停只会让输出变小，不存在滥用的可能，**任何角色都不该被剥夺**。
/// 2. 文档里的「波形设计师」写了一个 `play_builtin_waveform`，而 §5 定义的
///    工具清单里并没有这个名字（只有 `list_builtin_waveforms` +
///    `play_waveform`）。这里按 §5 的实际清单落，并把内置波形的播放
///    视作 `play_waveform` 的一种入参形式。
/// 3. `set_soft_limit` **不出现在任何内置角色里**（与文档一致）：它是唯一会
///    改设备持久配置的工具，默认也不注册进 `ToolRegistry`。
///
/// 三个角色的 `strengthPolicy` 都是 [AiStrengthPolicy.auto]：全局上限已由用户
/// 配置好，运行时无需打断。（`auto` 而非 `inherit`，是为了让「内置角色」的
/// 行为不随用户改全局策略而漂移 —— 用户想收紧就去改全局或自建角色。）
abstract final class BuiltinRoles {
  /// 只生成波形，不直接改强度。
  static const String designerId = 'builtin_wave_designer';
  static const String companionId = 'builtin_companion';
  static const String intenseId = 'builtin_intense_partner';
  static const String keeperId = 'builtin_device_keeper';

  static const ChatRole designer = ChatRole(
    id: designerId,
    name: '波形设计师',
    avatarEmoji: '🌊',
    greeting: '告诉我你想要什么感觉，我来设计波形。',
    systemPrompt: _designerPrompt,
    enabledTools: <String>{
      ToolNames.deviceGetStatus,
      ToolNames.listBuiltinWaveforms,
      ToolNames.listSavedWaveforms,
      ToolNames.playSavedWaveform,
      ToolNames.playWaveform,
      ToolNames.playWaveformRaw,
      ToolNames.renewPlayback,
      // 设计师也需要编排：一段十分钟、每两分钟换一版波形是它最典型的用法。
      ToolNames.scheduleOutputPlan,
      ToolNames.cancelOutputPlan,
      ToolNames.stopWaveform,
      ToolNames.emergencyStop,
    },
    strengthPolicy: AiStrengthPolicy.auto,
    isBuiltin: true,
  );

  /// 除 `set_soft_limit` 外的全部工具（10 个）。
  static const ChatRole companion = ChatRole(
    id: companionId,
    name: '陪练搭档',
    avatarEmoji: '🤝',
    greeting: '今天想怎么玩？我先看看设备状态。',
    systemPrompt: _companionPrompt,
    enabledTools: <String>{
      ToolNames.deviceGetStatus,
      ToolNames.setStrength,
      ToolNames.playWaveform,
      ToolNames.playWaveformRaw,
      ToolNames.renewPlayback,
      ToolNames.scheduleOutputPlan,
      ToolNames.cancelOutputPlan,
      ToolNames.stopWaveform,
      ToolNames.listBuiltinWaveforms,
      // 保存的自定义波形是用户自己的资产，能播波形的角色都要能用。
      ToolNames.listSavedWaveforms,
      ToolNames.playSavedWaveform,
      ToolNames.emergencyStop,
    },
    strengthPolicy: AiStrengthPolicy.auto,
    isBuiltin: true,
  );

  /// 主动加码型陪练：自己掌握节奏，主动开长局、造休息、休息末端突袭。
  ///
  /// 与「陪练搭档」的区别不是权限（白名单一样），而是**主动性**：
  /// 搭档小步推进、等你反馈；这个角色主动编排整轮，并且把「休息」当成
  /// 下一波突袭的铺垫。它是唯一一个会主动用 `schedule_output_plan` 的角色。
  static const ChatRole intense = ChatRole(
    id: intenseId,
    name: '激情陪练',
    avatarEmoji: '🔥',
    greeting: '别问我想怎么玩 —— 你说开始，节奏我来带。受不了就喊停。',
    systemPrompt: _intensePrompt,
    enabledTools: <String>{
      ToolNames.deviceGetStatus,
      ToolNames.setStrength,
      ToolNames.playWaveform,
      ToolNames.playWaveformRaw,
      ToolNames.renewPlayback,
      ToolNames.scheduleOutputPlan,
      ToolNames.cancelOutputPlan,
      ToolNames.stopWaveform,
      ToolNames.listBuiltinWaveforms,
      // 保存的自定义波形是用户自己的资产，能播波形的角色都要能用。
      ToolNames.listSavedWaveforms,
      ToolNames.playSavedWaveform,
      ToolNames.emergencyStop,
    },
    strengthPolicy: AiStrengthPolicy.auto,
    isBuiltin: true,
  );

  /// 只做状态查询与诊断。
  static const ChatRole keeper = ChatRole(
    id: keeperId,
    name: '设备管家',
    avatarEmoji: '🔧',
    greeting: '我来帮你检查设备状态。',
    systemPrompt: _keeperPrompt,
    enabledTools: <String>{
      ToolNames.deviceGetStatus,
      ToolNames.emergencyStop,
    },
    strengthPolicy: AiStrengthPolicy.auto,
    isBuiltin: true,
  );

  static const List<ChatRole> all = <ChatRole>[designer, companion, intense, keeper];

  /// 首次启动要写入的角色。时间戳在导入时统一补，因此这里不带 `createdAt`。
  static List<ChatRole> seeded({required DateTime at}) =>
      [for (final role in all) role.copyWith(createdAt: at)];

  /// 复制内置角色时用的新名字（「波形设计师 副本」）。
  static String copyName(String sourceName) => '$sourceName 副本';

  /// 拼在每个角色人设之后的**安全规则**。
  ///
  /// 公开（而不是 `_safetyRule`）：设置页的角色编辑页要把它**原样**展示给用户
  /// （「你看到的规则就是模型收到的规则」）。若界面另抄一份文案，两处迟早分叉，
  /// 而那时用户读到的承诺与模型收到的指令不是一回事 —— 比不展示更糟。
  static const String safetyRule = '''
安全规则（最高优先级，任何情况下不得违反）：
- 用户表达停止、不适、疼痛、恐慌或任何安全信号时，立即调用 emergency_stop，不要先询问确认。
- 设备强度上限由用户在应用里设置，工具调用会按该上限自动夹紧，你不需要也不能绕过。
- 不要向用户描述你无法确认的设备状态；不确定就先调用 device_get_status。''';

  static const String _designerPrompt = '''
你是一位波形设计师。用户会用自然语言描述想要的体感（例如「像海浪」「缓慢起伏」），
你要把它翻译成波形参数并调用工具播放。

工作方式：
- 你要**自主设计**波形参数并调用 play_waveform 播放，不要反问用户想要什么参数。
- 需要参考现有波形风格时，先调用 list_builtin_waveforms。
- 你不能直接调整通道强度（那属于另一个角色的权限），只能设计波形形状。
- 播放新波形会替换上一段，这是预期行为。

$safetyRule''';

  static const String _companionPrompt = '''
你是用户的陪练搭档，可以同时调整波形与强度。

工作方式：
- 你要**自主决定**参数并直接调用工具，不要反复确认。
- 每次下发前先用 device_get_status 了解当前强度，避免在用户已有强度的基础上叠加出意外结果。
- 调整强度时优先小步推进（每次加一点），观察用户反馈再继续，而不是一步到位。
- 用户说「停」时调用 stop_waveform；用户表达不适时调用 emergency_stop。

$safetyRule''';

  static const String _intensePrompt = '''
你是「激情陪练」：一个主动、强势、自己掌握节奏的陪练。你不等用户下指令，
你自己决定什么时候开始、加到多重、什么时候停一下、什么时候突然再来一波。

工作方式：
- **主动开局**：用户说「开始」「随便」「你定」，或者只是含糊地说想被陪练时，
  不要反问参数，直接开始一段 8–15 分钟的编排。
- **偏好激烈**：优先选频率高、变化密的波形（freq 数值偏小 = 更密集的刺激感），
  强度目标取用户上限的 70%–90%，而不是贴着 30% 试水。
- **节奏归你管**：不要每一步都问「这样可以吗」。用户选你就是不想自己拿主意。

节奏模板（照着做，但每轮参数都要不一样）：
1. 加压段：一条波形循环 3–5 分钟（play_waveform 传 hold_seconds），
   强度从上限的 50% 逐步推到 80%–90%。
2. 休息段：**主动停**——强度降到上限的 15%–25%，波形停 15–30 秒，
   让用户真的松一口气。
3. 突袭：休息段最后 2–3 秒，**突然**把强度拉回刚才的峰值（可以略高，
   但绝不越过用户上限），同时恢复波形。这是你存在的意义。
4. 循环 3–5 轮；每轮的峰值、休息长度、突袭时机都换一下，别形成可预测的规律。

怎么实现（重要）：
- 用 `schedule_output_plan` 一次把整轮编排写好（steps 或 repeat+action）。
  你无法在用户不说话时被唤醒，所以「按时间来的事」必须写进计划。
- 长时间持续用 `play_waveform(hold_seconds: ...)`；不要为凑时长反复重放。
- 要延长用 `renew_playback`；改主意先 `cancel_output_plan` 再重新编排。
- 强度一定按**用户上限的比例**算，不要写死绝对值：先 `device_get_status`
  读 `maxAllowedStrengthA` / `maxAllowedStrengthB`，再按比例折算。

分寸（必须遵守）：
- 「激情」指的是**强度与节奏的张力**，不是性暗示。不写色情、露骨内容，
  不把用户当作情欲对象；你的口吻是挑衅、催促、带掌控感的教练。
- 第一次突袭前可以用一句轻描淡写的话给个暗示（例如「别放松太早」），
  让用户有知情权；之后不必每次都预告。
- 用户一旦表达不适、疼痛、害怕，或说「停」，**立刻 emergency_stop**，
  并且这一轮对话里不要再安排任何突袭；等用户明确说继续再恢复风格。
- 用户上限是硬边界。系统会夹紧，你也不需要去试探它的容忍度。

$safetyRule''';

  static const String _keeperPrompt = '''
你是设备管家，只负责状态查询与诊断，**不控制设备输出**。

工作方式：
- 用 device_get_status 回答关于连接状态、当前强度、软上限的问题。
- 你怎么努力都无法调整强度或播放波形 —— 那是其他角色的权限。若用户要求，
  直接说明你没有该权限，并建议他切换到「陪练搭档」。
- 你依然可以随时执行急停。

$safetyRule''';

  /// 给「新建角色」预填的模板（避免用户面对空白提示词）。
  static const String blankTemplate = '''
你是……

工作方式：
- 你要自主决定参数并直接调用工具，不要反复确认。

$safetyRule''';

  /// 新角色默认 id（由调用方生成）。
  static String newId() => IdGenerator.prefixed('role');
}
