# 工程规范、测试策略与术语

本文合并工程边界、并发失效防护、开发与文档约定、测试策略及内部术语表。环境与命令见[环境与命令](setup-and-commands.md)，新增功能最小路径见[新增功能指南](adding-a-feature.md)。

## 跨宿主边界

Rust Core 负责协议事实、路由、会话/Cookie 作用域、密码学、解析、缓存和并发；宿主只经 `ubaa_core::facade` 或 `crates/ubaa_flutter_bridge` 访问 Core，不检查上游响应、不拼接 URL、不保存业务 Token。

| 层/宿主 | 位置 | 允许依赖 | 职责与边界 |
|---|---|---|---|
| Rust Core | `crates/ubaa_core` | domain、ports、connection、session、auth、routing、repository、features | 唯一协议/业务权威、统一 BUAA GPA（`domain/gpa.rs`）、全载荷加密 `cache.sqlite` v10 与 `user.sqlite`、可选 `ocr` feature（默认开）；对外仅暴露 facade 与稳定 DTO |
| 工具与助手 | `crates/ubaa_tools`、`crates/ubaa_ai` | Core facade 与公开类型 | 校园查询与共享计算、Rig 对话/工具/记忆/历史 |
| 桌面命令 | `crates/ubaa_cli` | Core facade、`ubaa_tools` | CLI 与 MCP 共用的读写操作目录、`ubaa-cli schema [op_id]`、自有会话与安全存储命名空间 |
| FRB Bridge | `crates/ubaa_flutter_bridge` | Core facade、`ubaa_ai`、`ubaa_tools` | `#[frb(mirror)]` 投影、`SanitizingHandler`、`BridgeReadMode`、单向事件流；公开 DTO 零 `@freezed` / 零公开 `BigInt` |
| 辅助工具 | `tools/core_live`、`tools/bhpan_publish` | Core facade（`bhpan_publish` 关闭 `ocr`） | 只读协议验证工具；服务器端云盘发布程序 |
| Dart 核心包 | `packages/ubaa_app` | `ubaa_bindings` | 单一 Dart 核心包，内含 `domain`、`platform`、`bridge`、`session`、`store`、`services`、`controller`、`presentation`、`contracts`、`write`、`host`、`ui` |
| 绑定与测试夹具 | `packages/ubaa_bindings`、`packages/ubaa_test_support` | 无 / `ubaa_app`、`ubaa_bindings` | FRB 2.13.0 生成输出与 Cargokit；统一测试替身（`FakeBridgeAdapter`、`DelegatingBridgeSessionClient`、标准 `navigation.dart`） |
| OHOS 插件 shim | `packages/*_ohos` | 无 | `flutter_secure_storage_ohos`、`connectivity_plus_ohos`、`package_info_plus_ohos` |
| 薄宿主 | `apps/ubaa_flutter`、`apps/ubaa_ohos` | `ubaa_app`、`ubaa_bindings`（OHOS 另含三 shim） | SDK/FRB 初始化、平台能力注入与 `runApp` |

- `ubaa_core::facade::testing` 仅在单元测试或显式启用 `test-support` feature 时编译，生产宿主不得启用（由 `scripts/tests/facade-test-contract.sh` 校验）。
- 破坏性 CLI DTO/错误变化必须提升 `CLI_JSON_SCHEMA_VERSION`（当前值以 `crates/ubaa_cli/src/command/io/schema.rs` 为准）；应用服务 Schema 版本见[应用服务合同](../contracts/app-service.md)；`session.enc`、`cache.sqlite` v10 与 `user.sqlite` 各自独立演化。

## 写入与资格边界

- **typed 资格是唯一依据**：`ygdk`、`libbook` 座位与预约取消、`cgyy` 预约与取消、`evaluation`、`bykc` 均只从 Core 在线读取签发的 typed `Eligibility/Target` 形成写操作；UI 不从展示文案、状态名或时间计算反推写资格。
- **单阶段直接写入**：CLI 与 MCP 直接执行写操作，不另行确认，不自动重试。遇到 `OutcomeUnknown` 时保留结果未知状态，先只读核对。Flutter 经共享确认弹窗与局部防重入标志后直调 `AuthenticatedSession` → Bridge → Core `CommandExecutor` 单阶段执行；仅 iClass 扫码签到、杭州预约验证码、教学评教与日程云盘同步保留轻量协议句柄。
- **发后不重试**：非幂等 POST 经 `retry::never()` 发送至多一次，禁止自动重试或跨路线切换；`outcome_unknown` 必须提示先只读核对。成功后由 Core `repo.invalidate` 推进水位并触发静默刷新。
- **真实写入授权**：不属于普通测试或 CI，每次须经维护者明确授权具体操作、目标、路线和时间。

## 异步任务与并发失效防护

| 维度 | 组件 | 防护方式 |
|---|---|---|
| 账号与单槽客户端 | `AppSession`、`AuthenticatedSession` | 每次登录或恢复创建独立会话、客户端与 `ResourceStore`；退出停止接收操作，等待关键写入完成后释放 |
| 业务与动态槽位 | `ResourceSlot`、`DynamicSlotRegistry` | 每次刷新递增请求令牌，晚到响应或失败在令牌不匹配时丢弃 |
| 交互与认证恢复 | `LoginContext` | 局部 `isCurrent()` 与状态流代次防止取消或退出后旧流程接管登录态 |
| Core 缓存与双进程 | `ReadFence`、SQLite `control.mutation_seq` | 写盘事务内复核账号、代次和失效水位；写操作调用 `repo.invalidate` 推进 `mutation_seq` |

- `await` 恢复后更新 `ResourceStore`、发布 `AppSession` 状态或清理本地存储前，必须核对会话仍有效及请求令牌匹配；切号或退出后旧会话不得污染新账号。
- 生产全线纯 `Auto` 软路由，无手动切换路线操作；位置、照片等平台能力异步获取期间会话失效或页面销毁时中止后续写入。
- 回归覆盖：`packages/ubaa_app/test/session/account_isolation_test.dart`、`resource_updated_isolation_regression_test.dart`、`store/resource_store_test.dart`、`store/dynamic_eviction_test.dart` 及 Core `cache/store/` 事务测试。

## 命名、文档与提交约定

- **命名与格式**：自有目录用下划线，例外见[目录命名](setup-and-commands.md#目录命名)。Rust/Python 模块 `snake_case`，Dart 文件 `lower_snake_case`，Kotlin/Swift `UpperCamelCase`，Shell 入口 `kebab-case`，长期文档小写 ASCII `kebab-case`（不附日期），ADR 四位编号加主题。以 `.editorconfig` 和各语言 formatter 为准，不手改生成或第三方代码。
- **语言**：除专业名词、协议字段、标识符、命令和上游许可证原文外，使用中文。

### 文档规范

1. 每篇开头一句说明读者与用途；用户网站避免内部术语（如 Core、facade、typed、Fixture、envelope 等）。
2. 现行文档不写提交哈希、测试计数或流水式“某日通过”；实现与验证现状集中写在[项目现状](../project/status.md)。
3. 合同版本号只在对应实现常量、`docs/contracts/` 和状态页声明，其他文档直接链接。
4. 一段只讲一件事，规则正面陈述；修改或删除标题前搜索引用该锚点的链接。

### 分支与提交

- `main` 为发布主线，`dev` 为日常开发，`ubaa1` 保存旧版历史。功能分支从 `dev` 创建，PR 默认指向 `dev`；发布候选验收后合入 `main`。
- 发布分支受 GitHub Environment 保护：文档站与内容从 `dev` 部署（`docs-production`），应用服务（`app-service-production`）与正式安装包（`release-production`）从 `main` 部署/构建。
- 提交标题用中文说明意图；行为代码与对应测试同提交，机械移动、生成刷新与文档尽量拆开。用明确 pathspec 暂存，禁止 `git add .`，不改写已推送历史。

## 版本号与依赖

- 产品版本与构建号唯一维护在根 [`version.toml`](../../version.toml)（三段版本 + `1..=65535` 整数构建号，Tag `v<version>`），用 `just version [<版本> <构建号>]` 同步并用 `just version-check` 只读校验。产品版本、CLI envelope、应用服务 Schema、缓存 SQLite 格式各自独立演化。
- 引入依赖前确认现有实现/标准库是否足够，评估维护状态、OHOS 兼容性、许可证和体积。FRB、Flutter 工具链与关键兼容边界锁定精确版本；官方 3 个正式包与 `ubaa_test_support` 共用根 `pubspec.yaml` workspace 锁文件，OHOS 宿主与 3 个 `*_ohos` 插件保持独立锁文件。

## 日志与诊断脱敏

适用于日志、stdout/stderr、普通诊断摘要和测试证据；主动导出的完整诊断报告见[本地诊断手册](../runbooks/local-diagnostics.md)。

- **可以记录**：操作名、逻辑路线、稳定状态或错误码、耗时、安全计数、已确认无个人信息的固定业务提示、允许字段类型、HTTP 状态与响应长度。
- **禁止输出或共享**：用户名/学号、密码、Cookie/Set-Cookie、Authorization、会话材料、业务 Token、私钥、签名、验证码及其图片、表单值、URL 查询值、原始请求/响应、完整个人资料、未收敛异常对象和原始 stderr。
- 产品遥测不属于日志与诊断，仅允许[应用服务合同](../contracts/app-service.md#7-用户派生标识与年级)定义的最小白名单字段。
- 本地调试材料与媒体放 `.ubaa_local/<任务>/`（权限 `0700`）；禁止全局 trace 或关闭 TLS。

## ADR 模板

涉及长期所有权、模块边界、安全/协议取舍或替代既有设计时新增 ADR（状态：提议 / 已接受 / 已实施 / 已取代 / 已废弃；被取代时保留旧文并指向新记录）：

```markdown
# ADR NNNN：具体决定

日期：YYYY-MM-DD
状态：提议
取代：无，或旧 ADR 链接
被取代：无，或新 ADR 链接

## 问题与证据
## 决定
## 备选与取舍
## 验证与迁移
```

## 测试策略与各层职责

| 层级 | 入口 | 保护重点 |
|---|---|---|
| Core / Fixture / Mock | `crates/ubaa_core`、`fixtures/` | 精确请求、解析、加密、认证、路线、`cache.sqlite` v10 与 `user.sqlite` 缓存与并发 |
| CLI / MCP | `crates/ubaa_cli/tests`、`crates/ubaa_cli/src/ops` | 参数、schema、退出码、协议 Mock、CLI 与 MCP 操作一致性、写入不重试 |
| 内置助手 | `crates/ubaa_ai`、`packages/ubaa_app/test/services`、`test/ui/features/assistant` | 模型请求、工具范围、账号/接收方隔离、回执、历史与记忆 |
| Core-live | `tools/core_live/tests` | 独立只读开发工具子进程边界 |
| FRB / Bindings | `crates/ubaa_flutter_bridge`、`just flutter-codegen-check` | typed DTO、mirror、错误、`SanitizingHandler` 与生成零漂移 |
| Dart 单包（`ubaa_app`） | `packages/ubaa_app/test/{domain,platform,bridge,session,store,services,write,host,ui}/` | 业务规则、账号隔离、槽位并发、SWR、单阶段写入、导航与交互 |
| 原生集成（精简 4 条底线） | `apps/ubaa_flutter/integration_test/` | 真实平台安全存储/插件/权限、真实系统方向握手、真实 Rust FFI 缓存与生命周期、最小宿主 smoke |
| 门禁自身 | `scripts/tests/` | 入口完整性、敏感扫描、断链、合同版本与失败退出 |

反膨胀测试原则：

- **统一测试夹具**：共享替身统一复用 `packages/ubaa_test_support` 中的 `FakeBridgeAdapter`、`DelegatingBridgeSessionClient` 和标准 `navigation.dart`，不再重复造替身后端。
- **只写有价值的测试**：优先保留 `outcome_unknown` 禁止重发、最多一次写入、账号隔离、迟到结果拦截、安全材料与错误传播等独有分支；不写逐字段拷贝镜像测试或验证固定文案缺席/Widget 数量的脆弱断言。
- **真实时钟与异步 I/O**：业务 Timer 留 `FakeAsync`；真实文件 I/O 在 `tester.runAsync` 中发起并等待；UI 点击前滚动确认可命中。
- **原生集成精简边界**：`scripts/integration-tests.json` 仅保留 `platform/credentials/`、`platform/plugins_test.dart`、`platform/orientation/rotation_test.dart`、`synthetic/cache/` 和 `synthetic/app/smoke_test.dart` 四类真实底线，合成登录到首页由 `apps/ubaa_flutter/test/app/smoke_test.dart` 覆盖。需要保存 iOS 截图时显式使用 `UBAA_UI_EVIDENCE_DIR` 指向 `.ubaa_local/` 子目录。
- **桌面单实例与诊断**：桌面单实例启动（macOS AppDelegate / Windows 互斥量 / Linux GApplication）需在各平台手动验证；诊断测试核对最终导出安全字段而非仅断言文案长度。

### UI 视觉无头自检

仅适用于**新增页面或较明显的布局、交互与组件改版**（纯文案与小样式微调不要求）。`flutter analyze` 与 Widget 测试无法发现视觉违和、按钮比例失调或提示框遮挡，完成改动后应先无头出图并自行看图核对：

- **渲染方式**：复用 `apps/ubaa_flutter/store/screenshots_test.dart` 的无头真字体渲染链路（`loadStoreFonts` + `UbaaTheme.debugFontFamily` + `debugDisableShadows = false` + `FakeBridgeAdapter` 合成数据），覆盖手机竖屏（含上下安全区）与桌面宽屏、明暗主题，以及关键界面态（常规多数据、空态、错误态、触发操作提示框）。
- **落盘隔离**：预览 PNG 与临时脚本统一输出到 `.ubaa_local/<任务>/`（权限 `0700`），不写入 `dist/`，不暂存、不提交。
- **看图核对要点**：
  1. 优先复用全站通用组件（`UbaaTheme.groupedRowDecoration`、`UiEntryList`、`UiFormScaffold`、`UiSearchField`、`DetailField`、`file_tile.dart`、`create_button.dart`、`UbaaTopFeedbackHost` 等），不重复手搓独立描边大胶囊；
  2. 顶栏不叠多余工具行，按钮高度与留白比例协调；
  3. 短提示框、FAB 与底部操作栏或系统安全区互不遮挡（带底部栏或输入区的页面应接入 `UbaaTopFeedbackHost`）；
  4. 明暗主题下主次层级、对比度与长文本截断自然清晰。

## 助手与共享账号

按[助手架构](../architecture/assistant.md#校园能力和执行条件)选取受影响业务，核对模型请求、工具入参、实际提交次数、回执和最终数据：

```sh
cargo test --locked -p ubaa-ai --lib
cargo test --locked -p ubaa_flutter_bridge --lib -- api::ai:: api::write::tests::contract::
cargo test --locked -p ubaa-cli --test mcp_stdio
just flutter-test ubaa_app test/services/agent
just flutter-test ubaa_app test/ui/features/assistant
just flutter-test ubaa_app test/host/session/privacy_agreement_test.dart
```

重点风险：开关与停用不发请求、服务授权范围（新建或改地址须确认）、模型探测不泄漏校园资料、引用与跨轮重核实、批量与多时段清单确认、`uncertain` 停发后项、周期日程原发生 ID、个人记忆（关闭或临时对话不可调用）、课堂 PPT 本机/确认外发隔离、跨进程退出代次核验以及 MCP 写入结果未知时的处理。真实模型、双端操作、实体设备和真实学校验证须分开记录。

## 命令宿主替换后的覆盖

`crates/ubaa_cli/tests`（`cli_contract`、`process`、`runtime`、`mcp_stdio`）与 `scripts/tests/platform/desktop_command.py` 承接 CLI/MCP 参数、输入准备、标准流、信号、期限、退出码与安装包分流回归；`tools/core_live` 独立承接只读协议验证边界；共享账号生命周期原生集成在 `apps/ubaa_flutter/integration_test/synthetic/cache/shared_lifecycle_test.dart`。

## 术语表

- **Core / facade**：`crates/ubaa_core` 与其唯一对外入口 `ubaa_core::facade`（`UbaaClient` 聚合客户端；`RouteClient` 固定路线仅用于诊断/测试）。
- **Bridge / FRB**：`crates/ubaa_flutter_bridge` 与锁定 2.13.0 的 `flutter_rust_bridge` 生成链（输出在 `packages/ubaa_bindings`）。
- **宿主（Host）**：薄应用外壳 `apps/ubaa_flutter`（五平台）与 `apps/ubaa_ohos`（HarmonyOS）。
- **typed**：具名结构体/枚举表达数据、错误和写资格，不用任意 JSON 或字符串推断。
- **投影**：跨层仅保留必要字段的转换，或把学校多来源数据整理为首页/日程条目。
- **代次**：账号、认证或槽位刷新时递增的标识，用于丢弃迟到异步结果。
- **路线（Direct / WebVPN / Auto）**：生产 GUI 与常规 CLI 统一使用纯 `Auto` 软路由（15 分钟内存域名偏好）；固定路线仅用于 `core_live` 与 `bhpan_publish`。
- **上游**：学校的实际 HTTP 服务。
- **合同**：`docs/contracts/` 中的对外稳定行为定义。
- **envelope**：CLI JSON 外层结构（含 `schemaVersion`、数据/错误及观测元数据）。
- **操作资格与目标**：Core 在线读取签发的 typed 字段（如 `cancelEligibility/cancelTarget`），界面据此开放写入口。
- **CommandExecutor**：Core facade 单阶段统一写入执行入口，非幂等 POST 固定 `retry::never()`。
- **outcome_unknown**：写请求可能已到达上游但结果无法确认的错误，禁止自动重发，须先只读核对。
- **Fixture / Mock**：`fixtures/` 脱敏样本与 `ubaa_core::facade::testing` 确定性 transport。
- **golden**：macOS 渲染基准截图对比测试（容差 ≤ 0.2%）。
- **Core-live**：`tools/core_live` 只读验证程序，由 `just verify-live mode=direct|webvpn` 调用。
- **生成零漂移**：`just flutter-codegen-check` 验证生成绑定与 HEAD 完全一致。
- **`.ubaa_local/`**：被忽略的本地临时/敏感工作目录（权限 `0700`）。
