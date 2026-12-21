# 术语表

本页供第一次阅读 UBAA2 工程文档的贡献者查阅，统一解释仓库里反复出现的内部术语。用户网站不使用这些术语，写用户文档时请换成普通说法（例如用“连接方式”代替“路线”）。

## 架构与分层

### Core

`crates/ubaa_core` 中的 Rust 库，负责学校协议、认证、路线、会话与 Cookie、加密、解析、缓存和业务规则。宿主不能直接使用它的内部模块，只能经过 [facade](#facade)。分层见[架构导读](../architecture/overview.md)。

### facade

Core 对外的唯一入口 `ubaa_core::facade`。日常使用聚合客户端 `UbaaClient`，它在内部处理 Direct/WebVPN 两条[路线](#路线directwebvpnauto)；`RouteClient` 固定一条路线，只用于诊断和测试。facade 只返回稳定 DTO 和结构化错误，不暴露上游原始响应、Cookie 或业务 Token。

### Bridge / FRB

FRB 是 [flutter_rust_bridge](https://pub.dev/packages/flutter_rust_bridge)，用来生成 Dart 与 Rust 之间的 FFI 代码，版本锁定为 2.13.0。Bridge 指 `crates/ubaa_flutter_bridge`：它把 facade 转换成 Flutter 可调用的 API，生成的 Dart 代码位于 `packages/ubaa_bindings`，生成文件不能手改。接口规则见 [Flutter Bridge 合同](../contracts/flutter-bridge.md)。

### 宿主（Host）

运行 UI 或命令的应用外壳。`apps/ubaa_flutter`（官方五平台）和 `apps/ubaa_ohos`（HarmonyOS）是“薄宿主”：只负责 SDK 初始化、平台能力注入和启动；共享接线在 `packages/ubaa_host`。宿主不拼接学校 URL，也不处理协议。

### typed

用具名的类型（结构体、枚举）表达数据或错误，而不是字符串、任意 JSON 或 `dynamic`。例如“typed 错误”指带稳定 `code`、`kind` 的错误枚举，“typed 资格”指 Core 返回的结构化[操作资格](#操作资格与目标)对象。

### 投影

把一层的数据转换成另一层或某个视图需要的稳定形状，并且只保留必要字段。常见用法有两种：

- Bridge 把 facade 的 DTO 投影成 Dart 类型，不让 URL、Cookie 等材料越过边界。
- 日程和首页把课表、作业、考试等学校数据投影成统一的待办或日程条目。

### 代次

账号、认证或槽位刷新每次变化时递增的标识。异步结果返回时会核对代次或槽位请求令牌，已失效的迟到结果直接丢弃，避免把旧账号或旧刷新周期的数据覆盖到当前页面。

### 应用服务

UBAA 在自有服务器上运行的 Node.js 服务，使用 PostgreSQL，提供启动配置、更新提示、公告和经用户同意的产品改进统计。它不接触学校账号。规则见[应用服务合同](../contracts/app-service.md)，部署见[应用服务部署手册](../runbooks/app-service.md)。

## 协议与网络

### 路线（Direct/WebVPN/Auto）

App 访问学校服务的方式，用户界面称为“连接方式”：

| 路线 | 含义 |
|---|---|
| Direct | 直接访问学校站点，通常在校园网内可用 |
| WebVPN | 经学校 WebVPN 网关访问，校外也可用；需要单独认证 |
| Auto | 生产 GUI 与桌面命令模式的唯一策略。Core 按域名矩阵与网络探测自动选路，遇到特定网络失败时按需在纯内存中保持 15 分钟 WebVPN 偏好 |

生产界面不提供手动切换连接模式的入口；固定路线仅用于 `core_live`、`bhpan_publish` 及日程本机缓存的来源参数。`RoutePolicy` 为内部/专用策略枚举，`ConnectionMode` 是 Core 实际解析出的路线。写入发后严禁因路线回退而重放。详见[路由策略合同](../contracts/route-policy.md)。

### 上游

学校的实际服务（SSO、教务、SPOC 等）。“上游字段”“上游响应”指这些服务返回的内容。

### 合同

`docs/contracts/` 中对外稳定行为的定义，包括 CLI JSON 输出、Flutter Bridge API、离线缓存、日程、云盘和应用服务载荷。合同带版本号，破坏性变化必须升版并同步 Schema、测试和消费者。合同版本只在对应合同和[状态页](../project/status.md)中声明，其他文档链接合同。

### envelope

CLI JSON 输出的外层结构，包含 `schemaVersion`、数据或错误及路线元数据。版本见[认证与用户合同](../contracts/auth-and-user.md)。

### 操作资格与目标

Core 在一次新鲜的在线读取中签发的 typed 字段，例如 `cancelEligibility` 和 `cancelTarget`。资格表示能否执行某个写操作，目标标识要操作的对象。界面只依据资格开放写入口，不从中文文案、状态名或时间自行推断。

### 命令执行器（CommandExecutor）

Core facade 中的统一写入执行入口（`CommandExecutor`）。现行架构已废除旧版 Dart 侧两阶段 `WriteCoordinator` / `WriteReadback`：不可逆写操作在 UI 弹窗确认与局部防重入后，经 `AppSession` 和 Bridge 直接调用 `CommandExecutor` 单阶段执行；非幂等 POST 固定走 `retry::never()`，成功后调用 `repo.invalidate` 推进水位并触发静默刷新。仅有少数真实协议特例保留轻量协议句柄。

### outcome_unknown

写请求可能已经到达上游、但无法确认结果时的稳定错误。收到后禁止自动重发，只能用读取核对实际状态。

## 来源与验证

### 来源记录

来源对照记录保存在[协议依据目录](../protocol/README.md)及各功能逐操作文件中，包含来源提交、文件定位和结论。新增认证、读取或写入行为前，必须先补齐对应的来源证据。

### 来源对照

修改认证、读取或写入功能前，逐个操作核对 URL、重定向、Cookie 作用域、参数、加密、DTO 和错误处理，并把结果记录下来。没有证据的字段或 URL 不能凭推断补齐。规则见[协议依据目录](../protocol/README.md)，记录见[来源对照索引](../protocol/README.md)。

### Fixture / Mock

Fixture 是脱敏的协议样本（`fixtures/auth`、`fixtures/readonly`），Mock 是不访问网络的替身 transport（`ubaa_core::facade::testing`）。它们让请求、解析和并发测试可重复运行，但不能证明真实学校协议可用。

### golden

Flutter 截图对比测试。基准图使用 macOS 渲染，允许不超过 0.2% 的像素差异；改动基准必须审阅实际差异。

### 真实验证

用真实学校账号向上游发送请求的验证，入口是 `just verify-live mode=direct` 和 `mode=webvpn`，两条路线分别执行，不能用 Auto 代替。每次都需要用户在当前会话中授权；真实写入还需要逐次授权具体操作、目标、路线和时间。见[来源对照与真实验证](commands.md#来源对照与真实验证)。

### Core-live

`tools/core_live` 中的独立只读验证程序，`just verify-live` 通过它执行真实只读请求，只输出安全摘要。操作见[真实只读验证手册](../runbooks/live-readonly-verification.md)。

## 检查与交付

### 门禁

提交、推送、合并或发布前必须通过的自动检查，例如敏感扫描、断链检查、Rust/Flutter 测试和 FRB 生成零漂移。完整清单见[开发命令](commands.md)。

### 按改动检查与完整验收

`just check-changed` 根据改动路径自动选择 L1 或 L1+；`mode=full` 用于完整确定性验收。安全、协议、并发、存储和跨语言边界的改动由选择脚本追加高风险检查，无法判断时进入完整验收。见[检查选择与完成条件](commands.md#检查选择与完成条件)。

### 候选

被固定下来接受验收或发布的一个源码提交。验收结果只对这个提交有效；源码、测试、生成文件、锁文件或构建配置变化后，需要对新候选重新验收。

### 生成零漂移

用锁定版本的 FRB 重新生成绑定后，结果与仓库中已提交的生成文件完全一致。入口是 `just flutter-codegen-check`。

### `.ubaa_local/`

仓库内被 Git 忽略的本地工作目录，存放调试脚本、截图、日志和其他临时或敏感材料，按任务使用子目录，不提交。
