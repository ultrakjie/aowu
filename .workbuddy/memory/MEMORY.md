# DGLAB 项目长期约定

> **本文件只放「结论 + 指针」。** 本机环境（PowerShell/Flutter/编码/注册表）见 `~/.workbuddy/MEMORY.md`；
> 专题细节见 skill：`flutter-widget-test-traps`（组件/Widget 测试陷阱）、
> `flutter-dio-sse-llm-client`（Dio+SSE LLM 客户端）、`flutter-ble-gatt-port-resolution`（GATT 端口定位）、
> `flutter-android-toolchain`（安卓工具链）。架构与规格细节见 `docs/01`–`docs/05`。

## 执行环境（2026-10-09 定案，救急必读）
- **WorkBuddy 沙箱钩子会破坏 dart:io 的命名管道创建**（dart 子进程 stdio）→ dart 的任何
  `Process.start` 都返回 231「所有管道范例都在使用中」；cmd/bash 链路不受影响。长会话中逐渐
  恶化直至全灭（连用户自己的终端都受影响——钩子是机器级的）。
- **解法（已验证）**：WorkBuddy 安全中心关闭沙箱 → 重启 WorkBuddy → 恢复正常。
- 稳定执行链：bash `cmd //c start "" _task.vbs`（隐藏窗口）→ `_task.bat`（taskkill dart + 清输出）
  → **pwsh 7.6.6**（WindowsApps 商店版）跑 `_task.ps1`（分块 flutter test/build，`*>>` 追加 UTF-8）。
  PowerShell 工具的 explorer.exe 启动 vbs 时灵时不灵，bash 的 cmd start 更稳。
- flutter test 大全量（46 文件单次）可能被杀：**按目录分块**（core / providers+settings+device /
  chat+golden+e2e / waveform）。编译被杀后 `.dart_tool/flutter_build` 缓存污染 → 后续必挂：
  清该目录即恢复。VM 退出挂起 = 工作已完成，先看产物再杀进程。
- 分析器对编辑过的文件可能报陈旧错误：对文件做任意 touch（追加再删一行）即可刷新。

## 项目定位
Flutter 应用：大模型在对话中通过 Function Calling 自主生成波形与强度，经 BLE 下发给郊狼脉冲主机 V3（设备名 `47L121000`）。

## 技术选型（已定）
Riverpod 3.4.3 + GoRouter 18.0.1 + flutter_blue_plus 2.3.13 + Dio 5.11.1 +
flutter_secure_storage 11.2.0 + shared_preferences + mocktail。完整版本见 `docs/依赖清单.lock.md`。
**不用 freezed**：100ms 热路径上的模型必须能 `const` 构造。一律手写 `@immutable` + `const` + `==`/`hashCode`。

### Riverpod 3.x 四个行为陷阱（与 2.x 教程不兼容，写 provider 前必读 docs/01 §2.1）
1. **所有 provider 用 `==` 过滤通知** → 值对象必须实现值相等。
2. **provider 会被暂停**（所有监听者暂停时它自身也暂停）→ 100ms 帧循环的持有者必须是根级
   keepAlive provider，不能被某个页面独占监听。
3. **失败的 provider 默认自动重试**（200ms 起指数退避）→ BLE 写入/安全归零相关 provider
   必须 `retry: (_, _) => null`。
4. ⚠️ **禁止在 `ref.onDispose`/`ref.listen`/`select` 回调里 `ref.read`**：直接抛
   `Cannot use Ref or modify other providers inside life-cycles/selectors`。而 dispose 常需要别的
   provider → **引用必须在 `build()` 里缓存到字段**，注销逻辑只读字段。该断言**只在容器 dispose
   （测试收尾）时才炸**，症状是「用例断言全过了却判失败」，极具迷惑性。
5. ⚠️ 3.4 起 **`AsyncValue.valueOrNull` 已删除** → 用 `.value`（可空）。

## 架构红线
1. features/* 之间禁止互相 import。判据是**依赖方向**：`lib/providers/*`（wiring 层）可以 import
   `features/*/data|domain`（上层组装下层），但 `features/A` 永远不能 import `features/B`。
2. presentation 层禁止直接引用 flutter_blue_plus / Dio。
3. **任何设备强度/波形写入必须经 SafetyGuard**。
4. **任何 B0 帧发送必须经 B0FrameComposer**，禁止直接 session.write()。
5. AI 输出的 freq/strength 一律先夹紧再编码。
6. core/** 不得 import features/**（`shared/**` 同理，它是纯展示组件，不读 feature 的 provider）。
7. **帧级值对象必须实现值相等**。
8. 组合根**只许接线**：不得 import `features/*/presentation/**`，不得放状态机/夹紧/握手等业务逻辑。
9. **页面与控制器禁止自己 `new` 单例**（BleConnectionManager / SafetyGuard / B0FrameComposer…），
   一律从组合根取 —— 否则「切走页面后 100ms 循环存活」这条高危约束会静默失效。

## 组合根与归属（已定，勿再摇摆）
- `lib/providers/app_providers.dart`：跨 feature 单例（AppLogger / SafetyConfig / SafetyGuard /
  BleTransport / BleConnectionManager / BFConfig / PrefsStore / SecureStore / LlmClient / 三个设置仓储）。
  `bleConnectionManagerProvider` 的生命周期就是「页面销毁不带走 100ms 循环」的答案。
- `lib/providers/llm_providers.dart`：LLM 配置层的 app 级状态（列表 + 当前选中 + 派生）。
  **不放 `features/settings/providers/`** —— 对话页要读角色/模型，放进去就会逼出跨 feature import。
- `SafetyGuard`/`SafetyConfig`/`StrengthHandshake` 在 **`core/ble/`**；
  `coyote_frame_codec.dart` 在 **`core/protocol/`**；`features/settings/` 只负责**编辑与持久化** SafetyConfig。
- 通用逻辑进 `lib/core/`（**必须带测试文件**，无测试的高复用模块视为负资产）；
  通用组件进 `lib/shared/widgets/`，新增前先查 `docs/04-模块复用矩阵.md`。
  **改了共享组件签名必须同步 docs/04 的 W 表。**

## 存储与仓储层（P4 已落地）
- 三种存储各司其职，**接口隔离以便单测**（否则 `flutter test` 里 MethodChannel 一调用就抛
  `MissingPluginException`，那些路径只能靠真机手测）：
  `PrefsStore`（非敏感配置）/ `SecureStore`（密钥，`SecureKeyValueStore` 接口）/
  `JsonFileStore`（一会话一文件，原子写 + 路径穿越防护）。
  **两者刻意分开**，混用最典型的后果是「导出配置时把密钥一起导出去了」。
- `CrudLocalRepository<T>`：基类管 JSON 往返、id 去重、脏数据逐条容错、`updateById`（找不到返回 Err
  而不是凭空新建）、**落盘成功才更新缓存**。
- ⚠️ **给 Riverpod 喂值必须用 `repo.onChanged`（同步回调），不要用 `repo.watch()` 流**：
  流的事件投递要过若干微任务，「改完 `await` 返回后立刻读 state」拿到的还是旧值
  （测试里是「断言已执行、事件随后才到」）。三个控制器必须用同一种机制，混用会让
  「有的操作立刻刷新、有的慢一帧」，最难归因。`onChanged` 只允许一个订阅者，`onDispose` 里置空。
- ⚠️ **同步派生 provider + 异步上游 = 语义歧义**：`activeModelProvider` 等读上游 `.value`，
  而首次 `read` 时上游是 `AsyncLoading`（`.value == null`）→「还没加载完」被表达成「没有可用模型」。
  所以有 `llmConfigBootstrapProvider`：**入口必须在首帧前 await 它**（连同 `appBootstrapProvider`），
  之后 `null` 就只可能是「真的没配」。测试里读派生 provider 前也要先 await。
- 手写 `fromJson` 一律用 `JsonCoerce`（`core/utils/json_coerce.dart`），别让单个坏字段拖垮整份配置。
  注意它**刻意宽容**：`asBoolOr('yes')` 是 `true`。

## 协议要点（速查，GATT 细节见 skill）
- UUID：服务 `0000180c`、写 `0000150a`、通知 `0000150b`（后缀 `-0000-1000-8000-00805f9b34fb`）。
- ⚠️ **端口定位按「特征」而非写死的服务 UUID**（`core/ble/coyote_gatt_resolver.dart`）：比较前必须
  **归一 UUID**（去空白/小写/剥 `0x` 与连字符），`0000xxxx-...-00805f9b34fb` 一族折叠成 16 位短形态，
  **非标准 128 位不折叠**（否则会把 Nordic UART 误认成脉冲主机）。规则 ①标准服务内齐全 →
  ②任意服务内齐全 → ③写/通知分居两服务。**绝不退让给「随便一个可写特征」**；失败回传**单行 GATT 表摘要**。
- B0 20B / BF 7B / B1 4B；帧长不能错，错一位设备整组作废。
- 值域：波形频率 **10–240**，波形强度 **0–100**，通道强度 **0–200**。
- 波形数据任一项越界 → 该通道 4 组全部丢弃（这是实现「单通道静音」和「安全停机」的手段）。
- **每次重连必须重写 BF 软上限**（写入即生效且无返回，设备不记忆到 App 侧）。
- ⚠️ **静音通道的强度峰值必须按 0 计，不是字节里的哨兵值 101**：101 只是「让设备丢弃整组」的手段，
  真实输出为零。若如实返回 101，安全层会把安全的静音帧误判为超限而拒绝下发。

## LLM 配置层
- 预置服务商在 **`core/llm/provider_presets.dart`**（24 家）。**预置的主体是服务商而不是模型** ——
  `baseUrl` 逐条进回归测试；模型名只作 `seedModels` 种子（可一键拉 `/models` 刷新），因为必然过期。
- **`LlmProvider`/`LlmModel` 内不得出现密钥明文**：只存 `apiKeyRef`（SecureStore 的键名），
  这两个对象必须能安全落 prefs / 导出 / 打进日志。
- **地址陷阱（改预置前必查）**：智谱 **v4**、火山方舟 **v3**、百度 **v2**、通义须带 `/compatible-mode`、
  MiniMax 国内是 **minimaxi**（多一个 `i`）、Groq 多一段 `/openai`、讯飞是 **spark-api-open**、
  Gemini 带 `/v1beta/openai`。**不能一律补 `/v1`。** 入库前必须过 `LlmEndpoints.normalizeBaseUrl`。
- Anthropic / Mistral 的 OpenAI 兼容层**只覆盖基础对话**，而本项目强依赖 Function Calling →
  遇到「模型不调用工具」优先换原生 OpenAI 协议的服务商。
- **连通性探活的语义**：需要密钥但没配 → `LlmAuthInterceptor` 在本机就挡下（`missingApiKey`，
  不发请求），否则用户会收到「密钥无效」而他手里根本没有密钥。`requiresApiKey == false` 的服务商
  （Ollama / LM Studio / vLLM）无密钥可直接探活 —— 「ping 一下地址」这个需求由它们承载。

## LLM 客户端层（改前读 docs/03 §3 + skill `flutter-dio-sse-llm-client`）
分层：`chat_completion.dart`（框架无关传输模型）+ `sse_stream.dart` + `llm_client.dart`
+ `llm_interceptors.dart`（4 个拦截器**单独成文件**，各有独立失败语义）。
顺序 **Auth → Log → Retry → ErrorMap** 不可调换。`LlmFailures.fromDio(error, {bodyText})`
是 Dio 异常 → `LlmFailure` 的**唯一**映射点。其余非显然结论见 skill（流式只能看 content-type、
重试必须用无拦截器内部 Dio、SSE 必须流式 UTF-8 解码、取消静默结束而断网保留草稿、密钥安全三道、
`SecureStore.getApiKey` 返回 `Result<String?>` 所以 `Ok(null)` 与 `Err` 的 `valueOrNull` 都是 null）。

## 波形层（改前读 docs/02 §7 + docs/05 §P3）
- **合成结果 id 由内容推导**（FNV-1a over 帧字节 + name + seed），不用随机 id，否则同 seed 两次合成
  只在帧数据层相同、对象层不同 → 波形库堆重复项。
- ⚠️ **`fromSegments` 补齐语义**：某通道一帧内不足 4 段 → 补 `WaveSegment.padding`（freq 0），
  padding 会让**该帧整组作废**。「只有 2 段的通道」是**每帧都不出力**，不是「前 2 段出力、后面静音」。
- **安全削减是等比例缩放**（不是逐值截断 —— 截断会把 `0→85` 的渐变变成「升到 50 卡住」）。
- `inferSpec` 的**兜底是 `keyframes` 而不是妥协**；选中的原语误差须 ≤ `fitTolerance`（强度 5 / 频率 4）。
- **播放器位置只在 `onFrameSent` 里推进**（被安全覆盖抢占时帧并未使用波形意图）。
- **播放状态是 app 级 keepAlive**：切到聊天页波形必须继续；**断线即停且不自动续播**
  （与「急停不随重连自动解除」同一条原则）。

## 蓝牙核心层（改前读 docs/02 §8/§10/§11）
- **`BleConnectionManager` 不暴露 `write()`**：全应用只有 `_handleTick() → _writeFrame()` 一条路径
  能碰 `0x150A`（红线 4 的执行点，靠「不给入口」而非约定）。
- **BF 写失败 = 连接失败**（重试后中止并重连），绝不「带着未知软上限开工」；归零帧失败只记 warn。
- **`rampStep` 上限优先于限速**：设备实际值已高于上限时**一帧收到上限**，不逐帧下坡。
- **急停必须清空握手目标**，否则解除急停会把按停前的强度恢复出来。
- **`StrengthHandshake` 只用绝对模式**（相对模式依赖设备端累计值，B1 丢一帧就永久偏移）；
  **序号只在 `onFrameSent` 里推进**；超时重发**同一个绝对值**，连续失败进入停摆而非降级。
- `flutter_blue_plus` 2.x 把使用许可做成必填 API 参数（`License`，商业分发需授权）→
  `BleLicenseMode` 由 `FbpBleTransport`（**唯一** import 插件的文件）映射。**发布前必须确认档位。**
- 平台侧：Android 权限按 API 分段（31+ 用 `BLUETOOTH_SCAN`(neverForLocation)/`BLUETOOTH_CONNECT`）；
  iOS 两个蓝牙用途说明都要写。刻意**不**声明 iOS 后台模式 —— 改由生命周期 paused 时主动归零
  （**尚未接入，P6 前必须补**）。

## Flutter 组件层（全是真机才暴露的坑；细节见 skill `flutter-widget-test-traps`）
- ⚠️ **卡片容器自己必须是 `Material`**：`Container(decoration:)` 会盖住子项 `ListTile`/`InkWell`
  的水波纹，debug 抛断言，**真机表现是「点开关没反应」**。
- ⚠️ **`Set`/`List` 类参数传不可变快照**且组件侧用 `setEquals`/`listEquals` 比较 —— `Set` 未覆写 `==`，
  比引用会导致**过滤永久失效**（两头都得做）。
- ⚠️ 富文本用 `Text.rich` 而非裸 `RichText`（`find.text*` 测不到裸 RichText）。
- ⚠️ 外部清空日志缓冲后**必须给 `LogConsole` 换 `key`**；长列表页 widget 测试**必须先拉高视口**。
- ⚠️ 「不写设备」类断言**必须收敛到 BF 帧**，不能统计 `writtenFrames.length`
  （100ms 帧循环每 tick 都写一条 B0 保活帧）。
- 页面高频读数字段用值对象打包 + `select((s) => s.revision)`，不要 10Hz 重建整页。

## 文档
规划文档在 `docs/`（`01` 架构、`02` 蓝牙协议与波形、`03` LLM 与工具调用、`04` 复用矩阵、`05` 路线图）。
**改动架构必须先更新对应文档**；改了共享组件/仓储签名要同步 docs/04。

## UI 与配置（2026-11 定案）
- **只有一套黑金主题** `AppTheme.dark`（`AppColors` 字段名永久保持不变：换配色只改色值，不要重命名）。改配色必须 `flutter test --update-goldens test/golden` 重生成 4 张基准图（黑底、A 金 B 青绿）。
- 动效统一从 `core/theme/app_motion.dart` 取时长；入场动画 `RevealOnMount`（W16）需调用方给稳定 key，否则列表滚动会重播。测试可用 `AppMotion.enabled=false` 关装饰动画。
- **新手配置唯一入口是 `/setup` 向导**（设置页首卡 / 对话页横幅 / 服务商空态）；老的四层设置流程保留给高级用户。向导只复用 `llm_providers` 的既有动作，不绕过 SecureStore / normalizeBaseUrl / 工具调用筛选。

## 长时输出与自动计划（2026-11-28 定案）
- **会话是「租约」不是「上限」**：`maxSessionDuration`（默认 30s）是单次授权，到期未续期即归零；
  `maxSessionTotalDuration`（默认 10 分钟，设置页 1 分钟–1 小时）是单次连续输出的绝对天花板。
  `SafetyGuard` 用 `_sessionExpiresAt`（到期时刻）判超时，续期只需重设它，不要改「已累积时长」。
- ⚠️ **`beginSession` 已有会话时不重置 `_sessionStartedAt`**：否则 AI 每播一条新波形就重新计时，
  天花板可被无限绕过。只有 `stop()`（→ `endSession`）才重新计时。
- 工具面：`play_waveform`/`play_waveform_raw` 的 `hold_seconds`（循环到该时长）、`renew_playback`（只续授权）、
  `schedule_output_plan`（时间轴计划）、`cancel_output_plan`。**工具总数 11**。
- 计划执行器在 `providers/output_plan.dart`（200ms 检查、1Hz 发布状态）：每步都走既有端口
  （set_strength→握手/夹紧，play→合成器→guardFrame），**没有直写设备的旁路**；急停/断线/连续 3 步失败即中止；
  时间源用 `planClockProvider` 注入，测试靠 `fake_async` 推进虚拟时间。
- ⚠️ `SafetyConfig` 总时长下限 **1 分钟**：测试里传 10s 会被 `sanitized()` 回落成默认 10 分钟，
  秒级场景必须用 `maxSessionDuration`（租约，下限 1s）而不是总时长。
- 内置角色白名单：设计师/陪练已加三个新工具（陪练 = 除 set_soft_limit 外 10 个），设备管家仍只读+急停。

## 急停与 UI 刷新（2026-11-28 修复的真机 bug）
- ⚠️ **置位与解除是两种语义**：`SafetyGuard.addEmergencyListener` 只通知「急停**发生**」
  （驱动设备侧归零，只应跑一次）；UI 刷新必须订阅 `addStateListener`（置位 + 解除**都**通知）。
  只订阅前者 → 解除急停后设备页仍显示「已急停」，用户报「解除按钮不生效」。
- `DeviceRuntimeController` 与 `ManualControlController` 都要订阅 stateListener；
  后者还要在 `emergencyStop` / `resumeFromEmergencyStop` 用 `try/finally` 刷新 ——
  写帧失败时安全层状态其实已经变了，界面不能停在旧态。
- `BleConnectionManager.resumeFromEmergencyStop` 的 `cancelOverride()` 必须在 `finally`：
  残留 zero 覆盖 = 「已解除但设备一直输出 0」，是同一个 bug 的另一副面孔。
- 解除后目标强度是 **0**（刻意不恢复），文案已写明「从 0 重新开始」；
  「解除就该回到原强度」是误解，不是缺陷。

## 对话页暂停与实时输出条（2026-11-28）
- `WavePlayer.pause()` 只停止贡献意图、**保留位置**（`contribute` 返回 null 且不推进）；`restart()` 才归零。不要用 stop+play 实现暂停，那是「从头开始」。
- ⚠️ 暂停必须**释放会话租约**（`safety.endSession()`）：否则暂停期间租约继续倒计时，用户回来点「继续」立刻被会话超时急停。
- 暂停要**连带冻结自动计划**（`OutputPlanController.pause()` 停 timer + 记 `_pausedElapsedMs`，resume 时 `_startedAt = now - 已走`），否则下一个 step 会把强度加回去，表现为「暂停只生效两秒」。
- 恢复顺序：波形（拿租约）→ 强度 → 计划。反过来会让强度在无授权瞬间被 tick 归零。
- 对话页数据走 `providers/device_link_providers.dart` 的 `chatOutputProvider` / `chatWavePatternProvider` 窄快照；**快照里不能含播放位置**（10Hz），位置单独用 `chatPlaybackProgressProvider`。
- ⚠️ 所有 `ensureLoaded()` 类异步初始化都要 `if (!ref.mounted) return;`：容器/页面先释放时会在异步回调里抛「Ref after disposed」，症状是「另一个无关用例莫名失败」。

## 单次最长输出默认 60 分钟（2026-11-28）
- `SafetyConfig.defaultMaxSessionTotalDuration` 从 10 分钟改为 **60 分钟**，`maxSessionTotalDurationLimit` 同为 60 分钟（只能往下调）。
  原因：AI 申请一小时也只批到十分钟，长时输出在实际使用中等于不可用。
- ⚠️ **改默认值必须配迁移**：老用户 prefs 里存着 `maxSessionTotalDurationMs=600000`，只改代码默认对他无效。
  做法：`toJson` 写入 `schemaVersion`，`SafetyConfigController.ensureLoaded` 识别「无 schemaVersion + 恰好等于旧默认 10 分钟」→ 抬到 60 并回写；
  用户主动选过的 5/30 分钟不动，已带 schemaVersion 的 10 分钟也不动。测试见 `test/providers/safety_config_migration_test.dart`。
- ⚠️ `sanitizeSessionTotalDuration(value, lease: ...)` 有「天花板低于租约时抬到租约」的向上修正 —— 新增/修改档位时注意别让两者互相打架。

## 内置角色「激情陪练」（2026-11-30）
- 第 4 个内置角色 `BuiltinRoles.intense`（id `builtin_intense_partner`，🔥）。
  与「陪练搭档」**权限相同**（除 set_soft_limit 外 10 个），差别是**主动性**：
  自主开 8–15 分钟长局、主动造休息段（强度降到上限 15–25%）、休息末 2–3 秒**突袭**拉回峰值。
- 它主要靠 `schedule_output_plan` 编排节奏（模型无法在用户不说话时被唤醒，按时间的事必须写进计划），
  强度按 `device_get_status` 的 `maxAllowedStrengthA/B` **比例**折算，不写死绝对值。
- prompt 里必须写死两条边界：①「激情」指强度与节奏张力，**不是性暗示**，禁止色情内容；
  ②用户表达不适或说停 → 紧急停止且该轮不再安排突袭。
- ⚠️ 新增内置角色**不需要迁移**：`RoleRepository.ensureBuiltins` 按 id 补缺失项
  （`app_providers.dart` bootstrap 里调用），老用户升级后自动出现。
- 增加角色后要同步的断言：`chat_role_test`（4 个）、`settings_repositories_test`（ensureBuiltins 返回 4、all/builtins 长度）、
  `settings_pages_test`（'4 个'）、`llm_providers_test`（chatRoles/builtinRoles 长度）。

## 设置页放宽上限的二次确认（2026-11-30）
- `_CapSlider` 加可选 `confirm`：拖动只预览，抬手后若是**放宽**方向先弹 `ConfirmDialog`，取消则回退到原值。
- **只在放宽方向确认**（A/B 强度上限、单帧变化量 maxRamp）；调低不弹 —— 收紧是安全方向，多一步只会让人放弃收紧。
- 与项目既有的确认原则一致：只对「不可逆或影响设备物理输出」的操作弹；急停与 AI 逐次下发仍然不弹。
- ⚠️ 改这类「抬手提交」逻辑时，原有 widget 测试（拖动后直接断言值变化）必须同步改成「拖动 → 断言弹窗 → 点确认 → 断言值」，否则会漏掉「确认前不应生效」这条关键保证。

## 演示模式必须自动连接（2026-12-01 修复）
- ⚠️ 切演示模式会换 `bleTransportProvider` → `bleConnectionManagerProvider` **重建** → 新管理器是**未连接**态。
  若不自动连，`deviceLinkProvider.isConnected` 永远 false，对话页每个工具都回「设备未连接」，
  用户看到的就是「演示模式没法用」。
- 修法：`bleConnectionManagerProvider` 创建时若 `demoModeProvider` 为 true，`unawaited(_connectDemoDevice(...))`
  自动连 `FakeBleTransport.defaultDevices.first`（连接前先 `bfConfigProvider.ensureLoaded()`，
  否则会用默认 50 写软上限，与用户配置不符）。
- **只在 provider 创建时连一次**：用户主动断开不会被偷偷连回去。关闭演示模式不自动连真机（真机必须显式选设备）。
- 测试要点：`ProviderContainer.test` 里必须 `container.listen(deviceLinkProvider, ...)` 保持订阅 ——
  只 `read` 一次 provider 会被回收，transport 变化引发的重建链根本不会发生（表现为「自动连接没生效」的假失败）。

## 两个值千万别混：App 上限 vs 设备软上限（2026-12-01）
- `SafetyConfig.hardMaxStrengthA/B` = **App 侧**夹紧上限（AI 与滑条都受它约束）。
- `BFConfig.softLimitA/B` = 写进**设备**的硬件软上限（防物理滚轮越界）。
- ⚠️ 只调前者不调后者 → 「App 允许 80，强度到 50 就上不去」（设备按旧软上限截断）。
  设置页调高强度上限后会追问「同步设备软上限？」，出口是 wiring 层的 `syncSoftLimitToDeviceProvider`
  （`setSoftLimit` + `applyBfConfig`，后者内部「写设备 → 落盘」）。
- 两个确认刻意分开：第一个问「App 允许多大」，第二个问「要不要现在动设备」；合并会让
  「只想改 App、不想碰设备」的人无法表达。
- 聊天页 `LiveOutputBar` 在 **body 最顶部**（状态行之上）：它是「看」的内容，放输入框上方会和操作抢注意力，
  键盘弹起时还会被挤出视野。

## 更名 AOWU 与新包名（2026-12-01）
- 显示名 **AOWU**：`AndroidManifest` 的 `android:label`、iOS `CFBundleDisplayName`/`CFBundleName`、
  `app.dart` 的 `MaterialApp.title`、`about_page` / `settings_page`（「关于 AOWU」）/ `setup_wizard_page` 文案。
- Android 包名：`namespace` 与 `applicationId` 都是 `com.ultratrial.aowu`；
  MainActivity 移到 `kotlin/com/ultratrial/aowu/MainActivity.kt` **并改 package 声明**
  —— 目录与包名必须同时改，否则启动即 ClassNotFoundException。
- ⚠️ **Dart 包名仍是 `dglab`**（`pubspec.yaml` 的 name，几百处 `package:dglab/` import 依赖它）。
  它不影响 APK 的显示名/包名；要改得全量替换 import，属独立任务。
- 图标：`mipmap-*/ic_launcher.png`（legacy 48–192）+ `ic_launcher_foreground.png`
  （108dp 画布、内容占 72/108，留安全边距）+ `mipmap-anydpi-v26/ic_launcher.xml`
  + `values/ic_launcher_background.xml`（#000000）。**必须同时给 adaptive**，
  否则 Android 8+ 会给 legacy 图标套一个白底遮罩，很难看。
- `json_file_store` 的数据目录仍叫 `dglab/`：改包名后应用私有目录整体换了，旧数据本来就不会迁移，
  目录名不必跟着改（改了只会让「同包名升级」的用户也找不到数据）。
- 验证：`aapt dump badging app-release.apk` 看 `package: name=`、`application-label:`；
  `application-icon-*` 指向 `res/*.xml` 即说明 adaptive 生效。
