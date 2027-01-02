# 架构概览

本页是新贡献者的架构导读：用一张图说明 UBAA2（网络架构 v2）由哪些层组成、各层负责什么、一次读取和写入如何流转，以及读代码从哪里开始。陌生术语见[术语表](../development/engineering-and-testing.md#术语表)，目录与模块细节见[代码与目录组织](code-organization.md)，Core 内部模块见 [Core 边界](core-boundaries.md)，演进决策见 [ADR 0011](../adr/0011-network-architecture-v2.md)。

## 全局图

```mermaid
flowchart TD
  GUI[Flutter / OHOS 界面<br/>apps/*] --> Host[宿主接线<br/>HostPhaseHome · ubaa_app/host]
  Host --> UI[零路线领域界面<br/>ubaa_app/ui · ValueListenableBuilder]
  UI --> Session[AuthenticatedSession & ResourceStore<br/>ComputedListenable · ubaa_app]
  CMD[桌面命令入口<br/>ubaa_cli]
  CliSession[独立 CLI 会话与安全存储<br/>ubaa_cli::session / vault]
  CliSession --> Facade
  Host --> Session
  Host --> Platform[平台能力<br/>LocalAccountStore · ubaa_app/platform]
  Session --> Platform
  Session --> Adapter[LiveBridgeAdapter<br/>BootstrapSnapshot + StreamSink]
  Adapter --> Bindings[FRB 2.13.0 生成绑定<br/>ubaa_bindings]
  Bindings --> Bridge[单槽 BridgeClient<br/>ubaa_flutter_bridge]
  CMD --> Commands[公共命令与 CLI JSON<br/>ubaa_cli::command]
  Bridge --> AI[内置助手与工具协议<br/>ubaa_ai]
  Bridge --> Tools[共享查询与计算<br/>ubaa_tools]
  AI --> Tools
  Tools --> Facade
  AI -->|Rig · HTTPS| Model[用户选择的模型服务]
  AI --> Facade
  CMD -->|mcp serve| MCP[桌面 MCP · stdio]
  MCP --> Ops[统一读写操作目录<br/>ubaa_cli::ops]
  Commands --> Ops
  Ops --> CliSession
  Bridge --> Facade[Core facade &UbaaClient]
  Ops --> Facade
  Live[Core-live 只读验证<br/>tools/core_live] --> Facade
  Facade --> Repo[Repository & 自驱动扫描<br/>SQLite v10 + user.sqlite + ReadFence + QuerySingleflight]
  Facade --> CmdExec[CommandExecutor<br/>直写 + 发后 retry::never]
  Repo --> Auth[AuthTree L0a/L0b/L1/L2]
  CmdExec --> Auth
  Auth --> Hub[TransportHub & RequestContext<br/>纯 Auto 15m 内存路由 + 隔离 CookieJar]
  Hub --> School[学校服务]
```

图中的规则：

- 所有学校业务调用都经过 `&self` 并发安全的 Core facade。Dart 和平台宿主不读取 Core 内部状态，不拼接学校 URL，不维护路线策略，也不处理原始响应。
- GUI 经 [Bridge](../contracts/flutter-bridge.md) 调用 Core，六平台统一通过 `packages/ubaa_app` 内的 `platform/`（`LocalAccountStore` 与 `flutter_secure_storage`）管理多账号本机材料（`ubaa.material.v3.*`）、每账号隔离目录 `accounts/<id>/` 及进程内 `AccountFence` 代次。移动端通过 `NotificationCoordinator`、`NotificationGrantStore` 与 Core `BackgroundPollRunner` 提供本地定时提醒与隔离后台轮询。独立桌面 CLI / MCP 在 `ubaa_cli` 内部维护隔离的数据目录与系统安全存储命名空间，不与 GUI 共享账号文件或进程间锁。
- [内置助手](assistant.md)通过 Rig 直连用户选定的模型服务。业务操作复用原有 App 和 Core 服务。桌面 MCP 不建立模型连接，与 CLI 共用[全部读写操作](../design/app-command-mode.md#桌面-mcp-方案-a)。
- 应用服务（遥测、更新、公告）由独立的 Node.js 服务提供，未在图中列出，它与学校服务无关，见[应用服务合同](../contracts/app-service.md)。

## 各层职责

| 层 | 位置 | 负责 | 不负责 |
|---|---|---|---|
| Core | `crates/ubaa_core` | `&self` `TransportHub` 与栈上 `RequestContext`、纯 `Auto` 软路由（15m 内存 `DomainRoutes`）、`AuthTree`（L0a/L0b/L1/L2）、账号代次核对与只读恢复、v3 账号目录（全载荷 AEAD `cache.sqlite` v10 + `user.sqlite` + `session.enc` + 隔离加密 `notifications.sqlite`）、`ReadFence` / `scope_watermarks` / `QuerySingleflight`、自驱动扫描器、`CommandExecutor` 直接写入（`retry::never()`）、本地提醒投影与 `BackgroundPollRunner` | 进程输出、界面状态 |
| 查询与计算 | `crates/ubaa_tools` | 复用 Core 公开类型，计算时间区间、筛选候选、汇总成绩 | GUI 内存状态、模型调用、业务写入 |
| 助手 | `crates/ubaa_ai` | 对话上下文、工具参数、候选引用、确认与回执、本机历史和加密记忆 | 平台凭据、学校协议、系统授权 |
| 桌面命令宿主 | `crates/ubaa_cli` | 终端与管道、取消和期限、独立 CLI/MCP 账号、会话与系统安全存储 | Flutter 初始化、学校协议 |
| 桌面操作目录 | `crates/ubaa_cli/src/ops` | 定义操作类型、参数、结果和执行函数，供 CLI、MCP 与 JSON Schema v30 共用 | 协议细节 |
| Bridge | `crates/ubaa_flutter_bridge`、`packages/ubaa_bindings` | 单槽 `BridgeClient`（`#[frb(mirror)]`、`SanitizingHandler`、`BridgeReadMode`，见[Bridge 合同](../contracts/flutter-bridge.md)）、`open_account` 同步返回 `BridgeBootstrapSnapshot`、`subscribe_events(StreamSink<BridgeEvent>)` 单向推流、正向 L0b FFI 与直接写投影 | 重定向、Cookie、加密、重试 |
| Dart 核心包（`packages/ubaa_app`） | `lib/src/{domain,platform,bridge,session,store,services,host,ui}/` | `AppSession`（账号生命周期、L0b 响应、`needsInteraction`）、`ResourceStore`（常驻核心槽 + 60s 动态槽位回收 + SWR `staleTime`）、`LocalNetworkMonitor`（0ms 断网收敛、800ms 防抖）、`HostPhaseHome` 与零路线 Material 3 界面（标准嵌套 `Navigator` + `IndexedStack` + `ShellUtility`） | 路线选择、两阶段写协调、上游字段推断 |
| 薄宿主 | `apps/ubaa_flutter`、`apps/ubaa_ohos` | SDK/FRB 初始化、平台能力注入与 `runApp` | 业务状态机、全树业务重建 |

Core 的基础选型见 [Serde 与传输接口](../adr/0002-serde-and-injectable-transport.md)、[URL、加密与会话](../adr/0003-url-crypto-cookie-session.md)、[HTTP 与 HTML 解析](../adr/0004-verified-http-and-html-parser.md) 与 [网络架构 v2](../adr/0011-network-architecture-v2.md)；六平台选型见 [Flutter + FRB](../adr/0005-flutter-frb-six-platforms.md)。

## 一次读取如何流转

以冷启动或打开成绩页为例：

1. **冷启动 0 帧预填**：已登录账号启动时，`AppSession` 调用 `BridgeClient.open_account`，Core 在单次读取中加载 `cache.sqlite`（v10）与 `user.sqlite` 的 `BootstrapSnapshot`（今日/本周课表、待办预览、个人资料、账号偏好 `initialPrefs`、`mutation_seq`），同步灌入 `ResourceStore` 后才切入 `AppPhase.home`，首帧直接展示本地数据；同时 `HostGradeScoreWatch` 消费后台发现的待合并成绩事件。`AuthenticatedHost` 按 `sessionId` 挂载，后台重验不切换页面。清除业务缓存时，`clearBusinessSlots()` 使清理前的在途请求失效。单槽请求序号仍负责防止乱序覆盖，`LocalSlotHydrator` 负责进程内本地 SQLite 槽位回填与写后核对。
2. **局部订阅与 SWR 调度**：`packages/ubaa_app/lib/src/ui/` 页面通过 `ValueListenableBuilder` 局部订阅 `ResourceStore` 的核心常驻槽位或引用计数动态槽位（最后监听者移除 60 秒后自动取消在途请求并回收）。前台恢复或切 Tab 时仅对超出 `staleTime` 的可见槽位触发 `silentRevalidating`（`UiSyncStatus` 不转圈）。
3. **Core `Repository` 与 `QuerySingleflight`**：请求经 `LiveBridgeAdapter` 进入 Core `UbaaClient`。读取前采集轻量 `ReadFence`；同 `(account, query_key)` 经 `QuerySingleflight` 合并；如遇 401，由 `AuthTree`（L0a iBUAA 票据 → L0b 5s 单向事件回填 → L1 双路线单飞 `auth_gen` → L2 子系统锁）无感恢复；如果遇到非 `DIRECT_ONLY` 的零字节建连失败或 69 字节校园网拦截页，软路由引擎切换至 WebVPN 并记入 15 分钟纯内存 `DomainRoutes`。
4. **原子提交与推流**：结果校验 `ReadFence.started_seq >= scope_watermarks[key]` 后落盘（多子项聚合资源如希冀采用子作用域合并并记录 `failed_subscopes`），并通过 `StreamSink<BridgeEvent>` 推送 `ResourceUpdated` 到 `ResourceStore` 更新局部界面。

## 一次写入如何流转

写入资格与目标由 Core 在新鲜读取中签发，界面只依据 typed [操作资格](../development/engineering-and-testing.md#术语表)开放入口：

1. **确认与防重入**：业务页面按操作后果请求确认，按钮防止重复提交。助手入口[核实目标并请求写入确认](assistant.md#本人委托与实际执行)。两者都复用 `AuthenticatedSession` 写方法，不能凭模型输出构造学校业务目标。
2. **命令级入口与写前恢复**：请求进入 Core `CommandExecutor`。若写前预检遇 401/SSO 跳转，走 `AuthTree` 单飞重放 1 次；若非 `DIRECT_ONLY` 写操作在发送前遇零字节建连失败或 69 字节拦截页，则在**命令入口级**切换至 WebVPN 重建整条命令（含重新获取会话绑定 Token，严禁裸 HTTP 层改写 URL）。
3. **发后 `retry::never()` 与水位失效**：非幂等 POST 经专属 `retry::never()` 发送池至多发送一次，发后超时直接返回普通超时错误。写入成功后立即调用 `repo.invalidate` 推进 `control.mutation_seq` 与 `scope_watermarks`、取消陈旧 `QuerySingleflight` 并触发关联槽位静默重验。

少数真实协议握手（iClass 扫码准备句柄、杭州场馆滑块验证码、评教问卷核提交、日程云盘对账）保留各自独立轻量句柄，不阻塞全局读。

## 安全材料与平台插件

- 系统安全存储与加密缓存出错时返回明确错误，不降级为明文；Rust 以 `Zeroizing<String>` 接收 L0b 密码，使用后清零，不写入业务缓存、助手历史或日志。
- 业务协议归 Core；本地平台插件分别治理，本地 fork 的来源和退出条件见[平台适配清单](platform-adapters.md)。
- 平台目标与工具链见 [Flutter 平台矩阵](flutter-platforms.md)。

## 从哪里开始读代码

| 想了解 | 先读 |
|---|---|
| App 如何启动与阶段隔离 | `apps/ubaa_flutter/lib/main.dart`、`packages/ubaa_app/lib/src/host/ubaa_app_host.dart`、`phase_home.dart` |
| 助手的对话、工具与回执 | `crates/ubaa_ai/src/lib.rs`、`crates/ubaa_flutter_bridge/src/api/ai.rs`、`packages/ubaa_app/lib/src/services/assistant.dart` |
| 桌面命令模式 | `crates/ubaa_cli` |
| 会话协调与资源槽位 | `packages/ubaa_app/lib/src/session/app_session.dart`、`store/resource_store.dart`、`store/computed_listenable.dart` |
| 断网 0ms 收敛与防抖 | `packages/ubaa_app/lib/src/platform/infrastructure/network_monitor.dart` |
| Dart 如何调用 Bridge | `packages/ubaa_app/lib/src/bridge/live_bridge_adapter.dart`、`crates/ubaa_flutter_bridge/src/api/client.rs` |
| Core 传输、软路由与认证树 | `crates/ubaa_core/src/transport/`、`routing/`、`auth/tree.rs` |
| Core 统一仓储、v3 存储与通知轮询 | `crates/ubaa_core/src/repository/`、`cache/store/`、`sync/store/`、`notifications/` |
| Core 直写执行器与 facade | `crates/ubaa_core/src/facade/command_executor.rs`、`facade/client.rs` |
| 某个业务的协议与界面实现 | `crates/ubaa_core/src/features/<领域>/`、`packages/ubaa_app/lib/src/ui/features/<领域>/` |

改动前先读对应领域的[合同](../contracts/)；认证、读取或写入改动还要遵守[协议依据目录](../protocol/README.md)。

## 证据的独立性

实现、确定性测试、原生合成测试、Core-live、真实 App、设备和正式发布是相互独立的证据，一种通过不能代替另一种。当前结果见[项目现状](../project/status.md)。
