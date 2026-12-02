/// AI 可调用工具的名称常量。
///
/// 存在的理由与 `LogTags`（`core/logging/log_entry.dart`）完全一样：
/// **防字符串字面量漂移**。工具名会同时出现在至少五处 ——
/// JSON Schema 定义、`ToolRegistry` 注册、角色白名单、工具循环的日志、
/// 以及测试断言。任何一处拼错，症状都是「模型调了但什么都没发生」，
/// 而这类故障在真机上极难定位（模型侧看起来完全正常）。
///
/// 与 `docs/03-大模型接入与工具调用规格.md` §5 一一对应，**改名前先改文档**。
abstract final class ToolNames {
  /// 只读：当前设备状态（通道、强度、上限、连接情况）。
  static const String deviceGetStatus = 'device_get_status';

  /// 副作用：调整通道强度（经 SafetyGuard 夹紧后下发）。
  static const String setStrength = 'set_strength';

  /// 副作用：播放语义化波形（CurveSpec，A 轨）。
  static const String playWaveform = 'play_waveform';

  /// 副作用：直写波形数据（RawSpec，B 轨）。
  static const String playWaveformRaw = 'play_waveform_raw';

  /// 副作用：为正在进行的长时输出续期（延长会话租约）。
  ///
  /// 与 [playWaveform] 分开的理由：**续期不该重放波形**。用户说「再来五分钟」，
  /// 重新生成一条波形会把正在渐强的段落从头打断；续期只动授权，不动输出内容。
  static const String renewPlayback = 'renew_playback';

  /// 副作用：提交一份按时间轴自动执行的输出计划。
  ///
  /// 解决的是「模型无法在用户不说话时持续下发指令」：计划由客户端按秒执行，
  /// 不需要每隔一段时间再唤醒一次大模型（那会让每个动作迟到 1–3 秒且不可预测）。
  static const String scheduleOutputPlan = 'schedule_output_plan';

  /// 副作用：取消正在执行的输出计划。
  static const String cancelOutputPlan = 'cancel_output_plan';

  /// 副作用：停止当前波形（不影响手动强度）。
  static const String stopWaveform = 'stop_waveform';

  /// 只读：列出内置波形。
  static const String listBuiltinWaveforms = 'list_builtin_waveforms';

  /// 只读：列出用户保存的波形（含手动创建与 AI 生成后保存的）。
  ///
  /// 与 [listBuiltinWaveforms] 分开：内置是「官方数据、逐字节核对过」，
  /// 用户波形是「他自己捏的」，两者的可信度与用途不同 ——
  /// 模型引用错列表会让结果看起来对、实际放的不是那条。
  static const String listSavedWaveforms = 'list_saved_waveforms';

  /// 副作用：按 id 播放一条**用户保存的**波形（逐帧原样下发，不重新合成）。
  ///
  /// 为什么不是给 [playWaveform] 加一个可选 id 参数：
  /// 「要么给 spec、要么给 id」是条件必填，模型极易只填一半然后得到
  /// 一个含糊的失败；两个工具各自参数明确，失败信息也能指到具体原因。
  static const String playSavedWaveform = 'play_saved_waveform';

  /// 副作用·高权限：修改设备软上限（**默认不注册**，见 docs/03 §10）。
  static const String setSoftLimit = 'set_soft_limit';

  /// 副作用·最高优先级：急停（输出归零）。
  static const String emergencyStop = 'emergency_stop';

  /// 全部工具名（顺序与 docs/03 §5 一致）。
  static const List<String> all = <String>[
    deviceGetStatus,
    setStrength,
    playWaveform,
    playWaveformRaw,
    renewPlayback,
    scheduleOutputPlan,
    cancelOutputPlan,
    stopWaveform,
    listBuiltinWaveforms,
    listSavedWaveforms,
    playSavedWaveform,
    setSoftLimit,
    emergencyStop,
  ];

  /// 「永远不许被白名单排除」的工具。
  ///
  /// 只有 [emergencyStop]：它**只会让输出变小**，不存在被滥用的可能，
  /// 而一旦被排除，用户在「停下！」时就会得到一个只会道歉不会停的助手。
  /// 任何角色（含用户自定义角色）的白名单都应当补上它 —— 见
  /// [withMandatoryTools]。
  static const List<String> mandatory = <String>[emergencyStop];

  /// 把 [mandatory] 补进任意白名单。空集语义是「全部禁用」，
  /// 因此这里对空集同样补上急停（「什么都不能做」不等于「连停都不能」）。
  static Set<String> withMandatoryTools(Iterable<String> tools) =>
      <String>{...tools, ...mandatory};

  /// 该名字是否是已知工具（自定义角色可能存着旧版本的残留名字）。
  static bool isKnown(String name) => all.contains(name);

  // ------------------------------------------------------------ 面向用户的文案
  //
  // 放在这里而不是各页面的 `switch`：工具名 → 中文名的映射会同时被
  // 「角色编辑页的工具开关」「聊天里的工具调用卡片」「错误提示」用到。
  // 三处各写一份的结果是「同一个工具在不同页面叫不同名字」，
  // 而用户会以为它们是两回事。
  //
  // 「是否需要确认」这类**行为**不在这里 —— 那是安全层的知识（见 `SafetyGuard`），
  // 这里只有文案。

  /// 工具的中文短名（列表与开关标题用）。
  static const Map<String, String> labels = <String, String>{
    deviceGetStatus: '读取设备状态',
    setStrength: '调整强度',
    playWaveform: '播放波形（语义化）',
    playWaveformRaw: '播放波形（直写数据）',
    renewPlayback: '延长输出时长',
    scheduleOutputPlan: '编排自动计划',
    cancelOutputPlan: '取消自动计划',
    stopWaveform: '停止波形',
    listBuiltinWaveforms: '列出内置波形',
    listSavedWaveforms: '列出我的波形',
    playSavedWaveform: '播放我的波形',
    setSoftLimit: '修改设备软上限',
    emergencyStop: '急停',
  };

  /// 一句话说明「这个工具会做什么」。工具开关的副标题用。
  static const Map<String, String> descriptions = <String, String>{
    deviceGetStatus: '只读：连接状态、当前强度、软上限。不会改变任何东西',
    setStrength: '经安全层夹紧后下发通道强度。是本应用里最容易过火的一个工具',
    playWaveform: '按语义参数（起伏、频率、强度档）合成并播放波形',
    playWaveformRaw: '直接写波形数据，绕过语义层。适合精确定义形状，但也更容易出错',
    renewPlayback: '只延长授权时长，不改变正在输出的波形。受「单次最长输出」配置约束',
    scheduleOutputPlan: '按时间轴自动执行一系列动作（播放/调强度/停止），无人值守也持续输出',
    cancelOutputPlan: '停止自动计划，不再按时间轴下发新动作',
    stopWaveform: '停止波形播放，不影响当前手动强度',
    listBuiltinWaveforms: '只读：列出内置波形及其风格说明',
    listSavedWaveforms: '只读：列出你保存的波形（自己捏的或存下来的 AI 结果）',
    playSavedWaveform: '按 id 播放你保存的波形，逐帧原样下发；可选循环到指定时长',
    setSoftLimit: '⚠️ 高权限：改的是设备**持久**配置，写入即生效且设备不回报。默认不注册给模型',
    emergencyStop: '输出归零。任何角色都**永远**拥有它，且不可被白名单关掉',
  };

  /// 高权限工具：默认不注册，且应当在界面上给出额外警告。
  static const List<String> highPrivilege = <String>[setSoftLimit];

  /// 该工具是否对用户可见（高权限工具仍然列出，但要标警告 —— 藏起来会让
  /// 用户以为「工具就这么几个」，进而在提示词里手写不存在的指令）。
  static bool isHighPrivilege(String name) => highPrivilege.contains(name);
}
