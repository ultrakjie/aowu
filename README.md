# DGLAB —— 大模型驱动的蓝牙脉冲设备控制 App（Flutter）

> 一个 Flutter 跨平台应用：在**对话**中让大模型理解用户指令，自主生成波形与强度参数，
> 通过 BLE 实时下发给郊狼脉冲主机 V3（`47L121000`），并对全过程做安全约束。

## 规划文档索引

| 文档 | 内容 | 读者 |
| --- | --- | --- |
| [docs/01-架构规划.md](docs/01-架构规划.md) | 需求范围、技术选型、分层架构、目录结构、关键设计决策 | 全体 |
| [docs/02-蓝牙协议与波形引擎规格.md](docs/02-蓝牙协议与波形引擎规格.md) | B0/BF/B1 字节布局、频率压缩、强度解读、波形模型、合成器、调度合成、安全规则 | 协议/核心开发 |
| [docs/03-大模型接入与工具调用规格.md](docs/03-大模型接入与工具调用规格.md) | Provider/Model/Role 三层配置、密钥存储、LLM 客户端、8 个 Function Calling 工具、多轮 tool loop、System Prompt | AI/后端接入 |
| [docs/04-模块复用矩阵.md](docs/04-模块复用矩阵.md) | **使用 ≥2 次的模块全部封装**的清单与 Dart 接口契约 | 架构/评审 |
| [docs/05-实施路线图与测试策略.md](docs/05-实施路线图与测试策略.md) | 6 阶段交付物与验收命令、测试金字塔、风险清单、环境坑位 | 项目管理 |
| [docs/依赖清单.lock.md](docs/依赖清单.lock.md) | 实际解析出的依赖版本、未采用项及原因、升级注意 | 全体 |

## 当前进度

| 阶段 | 状态 |
| --- | --- |
| P0 需求与环境确认 | ✅ Flutter 3.47.3 / Dart 3.13.3 |
| **P1 工程骨架 + 核心纯逻辑** | ✅ **`flutter analyze` 0 issue；`flutter test` 280 用例全绿** |
| **P1+ LLM 配置层** | ✅ **24 家预置服务商（含小米 MiMo），端点写进回归测试** |
| **P2 蓝牙核心层 + 平台配置** | ✅ **`flutter analyze` 0 issue；`flutter test` 410 用例全绿** |
| **P2 设备页（扫描 / 状态 / 手动强度 / BF / 日志）** | ✅ **`flutter analyze` 0 issue；`flutter test` 491 用例全绿**（70 个页面层用例） |
| 真机联调（郊狼 V3 + Android） | 🔄 进行中：已修「服务 UUID 对不上导致连不上」（改为按特征反查服务），全量 **511 用例全绿**；清单见 [docs/05](docs/05-实施路线图与测试策略.md) P2 验收节 |
| P3–P6 | 未开始 |

页面层已落地（`lib/features/device/**` + `lib/shared/widgets/**` + `lib/routes/**`）：

```
lib/
├── providers/app_providers.dart   组合根：把跨 feature 的单例接线到一处（只依赖 core，不违反红线 1）
├── routes/                        GoRouter + 路径常量
├── app.dart / main.dart           MaterialApp.router + ProviderScope
├── shared/widgets/                13 个可复用组件（签名见 docs/04 §2）
├── shared/diagnostics/            协议层自检页（真机联调时随手验帧）
└── features/device/
    ├── domain/      device_scan_state / device_runtime_state / manual_control_state（打包快照值对象）
    ├── data/        device_repository（上次设备 · BF 配置 · 自动重连开关）
    ├── providers/   device_providers / manual_control_controller
    └── presentation/ device_page · device_scan_page · device_log_page + 5 个面板
```

设备页能做的：扫描并连接 `47L121000` · 一键连接上次设备 · 断线退避重连（每次重连自动重写软上限
并归零）· 双通道手动强度（± 档位 + 目标/实际双读数）· 一键急停（**不弹确认**）·
BF 软上限与平衡参数（改完 → 预览 HEX → 确认写入）· 帧级日志开关 · 页面内日志尾部 + 独立日志页
（按标签/级别筛选）· 演示模式（无设备也能走通全流程）。

已落地的纯逻辑内核（全部有测试，可在无设备、无密钥环境下完整验证）：

```
lib/core/
├── protocol/   coyote_frame_codec（B0/BF 编码 + B1 解码，6 组协议 golden）
│               waveform_models（4 段不变量、越界即作废）
│               freq_compressor（10–1000ms → 10–240 编码值）
│               strength_parse_mode / tick_scheduler（100ms 绝对对齐）
│               b0_frame_composer（多生产者合成唯一帧）
├── ble/        ble_constants / ble_transport（抽象 + BleLicenseMode）/ fake_ble_transport（测试替身）
│               coyote_gatt_resolver（**按特征反查服务**，容忍 16 位/128 位 UUID 形态差异）
│               fbp_ble_transport（flutter_blue_plus 2.x 真实现；插件只出现在这一个文件）
│               safety_config / safety_guard（夹紧 · 限速 · 波形净化 · 急停 · 会话超时）
│               strength_handshake（序列号门控 + 500ms 超时兜底 + 停摆保护）
│               ble_connection_manager（扫描 · 连接 · 退避重连 · **唯一写帧路径**）
├── logging/    app_logger / log_entry（环形缓冲 + minLevel 前置过滤 + 同步广播流 + LogTags 常量）
├── llm/        llm_endpoints（baseUrl 规范化 + 端点拼接 + 明文传输检测）
│               llm_provider / llm_model（值对象，**不含密钥明文**）
│               provider_presets（24 家服务商：端点 / 申请入口 / Key 前缀 / 种子模型）
├── error/      result / app_failure（sealed）
├── theme/      app_theme（AppColors 语义色 + 单一浅色主题）
└── utils/      hex / json_coerce / debouncer / id_generator
```

整条「协议编解码 → 帧合成 → 安全裁决 → 100ms 下发 → 握手对账 → 断线重连」链路
已能在 `FakeBleTransport` + `fake_async` 上完整跑通；真机联调（郊狼 V3 主机 + Android 手机）
清单见 [docs/05](docs/05-实施路线图与测试策略.md) 的 P2 验收节。

## 环境基线

- Flutter **3.47.3** (stable) / Dart **3.13.3**，SDK：`C:\Users\lovek\fvm\default`
- 目标平台：**Android 8.0+ / iOS 14+**（BLE 外设写+通知的稳定平台）
- 状态管理：**Riverpod 3.4.3**；路由：**GoRouter 18.0.1**；BLE：**flutter_blue_plus 2.3.13**；网络：**Dio 5.11.1**
  （完整版本清单见 [docs/依赖清单.lock.md](docs/依赖清单.lock.md)）

> ⚠️ Riverpod 是 **3.x**，与网上大量 2.x 教程不兼容。动手写 provider 前务必读
> `01-架构规划.md` §2.1 的「三个行为陷阱」——尤其是 **provider 会被暂停** 与
> **失败自动重试**，这两条直接影响 100ms 帧循环与安全停机。

> 桌面端（Windows/macOS）与 Web 端的 BLE 能力受限，不在本期范围；相关抽象层已预留，后续可扩展。

## 一句话架构

```
用户输入 ──► ChatNotifier ──► LLM(tools) ──► ToolRegistry ──► WaveformSynthesizer ──► WavePattern
                                                    │                                      │
                                                    ▼                                      ▼
                                              SafetyGuard ◄────────────────────── B0FrameComposer
                                                                                       │
                                                                          TickScheduler(100ms)
                                                                                       │
                                                                            BleConnectionManager
                                                                                       │
                                                                                  脉冲主机 V3
```
