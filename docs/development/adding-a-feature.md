# 新增校园功能接线指南

本文供新增独立校园功能域或接入新上游协议时参考，列出从 Rust Core 到 Flutter、诊断、遥测、助手与桌面 CLI 的最小触点地图。小幅扩展已有功能时，优先复用原功能域的 `Feature`、`DiagnosticOperation`、通用脱敏与既有数据通道，不必为此新建枚举或跨端改写。

- **随主功能一并确认**：协议与认证边界、诊断与脱敏、遥测与合同（仅新功能域）、缓存与账号隔离。
- **按需求独立排期**（未纳入本次需求时默认不顺手改动）：校园助手（Agent）、桌面 CLI / MCP、`docs/site/` 用户文档、`tools/core_live/src/` 探针。

## 1. Core 模型、协议与诊断

- **权威模型与路由**：在 `crates/ubaa_core/src/domain/` 定义业务结构体与枚举，在 `crates/ubaa_core/src/features/<领域>/` 实现请求、解析与校验，通过 `crates/ubaa_core/src/facade/` 暴露。新增上游域名时在 `crates/ubaa_core/src/routing/domains.rs` 的 `DOMAIN_POLICIES` 与 `domains_for` 登记；优先复用 `features/http.rs` 等已有软路由与鉴权 helper，不在 Bridge、CLI 或 Dart 中重复定义业务 DTO 与校验规则。
- **协议门禁**：变更上游端点、认证、解析或缓存语义时，先按[协议门禁](../../AGENTS.md#协议门禁)在[协议依据](../protocol/README.md)记录脱敏实证并补脱敏 Fixture。
- **诊断与脱敏**：失败路径按既有模式返回结构化 `ErrorDiagnostic`（`stage`、`reason`）。完整诊断的通用脱敏已覆盖认证头、Cookie 与已核验账号资料；**仅当新上游存在通用规则未覆盖的特殊敏感字段（如私有隐藏表单或票据参数）时**，才在 `crates/ubaa_core/src/ports/diagnostics/projection/{body,redact,targets}.rs` 补特例与单测，不凭猜测遮蔽排障所需的普通业务字段。
- **缓存与写入**：按需接入 SQLite 缓存并在写后调用 `repo.invalidate`；挂在路线内存态或会话缓存上的业务凭据同步接通 `RouteFeatureState::clear_locked` / `BusinessScope` 清理。写操作使用 Core 签发的 typed 资格与目标，发后不自动重试，结果不明（`outcome_unknown`）时先只读核对。

> [!IMPORTANT]
> **软路由登记与隔离要求**
>
> - **逐域核查与分级登记**：新增或触及的每个校园业务域与资源域（含二级 API 和媒体/静态资源主机）都必须对照 `crates/ubaa_core/src/routing/domains.rs`（`DOMAIN_POLICIES` 与 `domains_for`），基于校外环境实测归类为 `DirectOnly` / `Auto` / `OffCampusWebvpn`。未登记的域名无法参与回退记忆；误分类的域名会在校外白等 `fast_connect` 超时，或被迫绕行不必要的 WebVPN。
> - **禁止隐式跨域名依赖与污染**：禁止在某功能的 `read_with_fallback!` 作用域内隐式调用另一域名的前置接口；跨域名依赖应通过其自身目标路线独立解析，并在同一已核验账号内安全复用已核实缓存。`domains_for` 仅列出该功能直接请求的域名，防止单个域名回退污染其他域名的 WebVPN 路由。

## 2. 遥测与服务端合同（仅新增独立功能域时）

扩展已有功能直接复用原 `Feature`，不为子页面或小功能拆新枚举。确需新增独立 `Feature` 时同步三处（合同见[应用服务合同](../contracts/app-service.md)）：

1. [app-service.schema.json](../contracts/app-service.schema.json)（`services/app_service/src/schema.ts` 直接复用同一份 Schema）。
2. `crates/ubaa_core/src/app_service/types.rs`（`crates/ubaa_core/src/app_service/tests/dimensions.rs` 校验与 Schema 一致）。
3. `scripts/release/app_service_dashboard.py`（`scripts/tests/release/app_service_dashboard_test.py` 校验枚举对齐）。

> [!NOTE]
> 发布顺序：新增遥测枚举时，先部署识别新枚举的 `app_service`，再发客户端。

## 3. Bridge 显式 Mirror 与 Codegen

- 在 `crates/ubaa_flutter_bridge/src/api/mirrors.rs` 对暴露给 Dart 的 Core DTO 使用 `#[frb(mirror(...))]` 显式投影（按需加入，不批量暴露内部状态）。
- **类型与安全约束**：
  - 公开 FFI DTO 禁止 `freezed` 代数枚举与 `u64` / `usize`（改用 `i64` / `u32`，避免生成公开 `BigInt`）。
  - 同类型读取共用 `BridgeReadMode` 与 `(T, BridgeReadMeta)`（离线回退返回 `Option<(T, BridgeReadMeta)>`），不为缓存态另造克隆结构体。
  - Panic 经 `SanitizingHandler` 统一脱敏，不把原始错误正文或凭据跨 FFI 传给 Dart。
- 修改 `crates/ubaa_flutter_bridge/src/api/` 后运行一次 `just flutter-codegen`（自动清理孤立生成文件并格式化 `frb_generated.rs`），禁止手改生成文件，提交前用 `just flutter-codegen-check` 确认零漂移。

## 4. Flutter App 接线（单一 `packages/ubaa_app`）

- **遥测映射与埋点**：新增 `Feature` 时补 `lib/src/bridge/app_service.dart` 中的 `telemetryFeatureWireName`（首页功能同步 `telemetryFeatureFromId`）。已接入 `ResourceStore`/Session 管道的读写会自动上报，**不重复手动埋点**；新独立页面按需补 `lib/src/host/coordinators/telemetry_recorder.dart` 的 `opened`。
- **本地诊断**：按需在 `lib/diagnostic_operation.dart` 复用或新增 `DiagnosticOperation`（不为细碎内部步骤滥拆枚举）；UI 错误态复用共享错误模板与“错误详情”入口。
- **状态、错误与账号隔离**：按业务形态走现成统一管道，避免在页面手写 `try/catch` 绕开诊断与遥测：
  - 通用槽位读取走 `lib/src/store/` 的 `ResourceStore`（自动接通 `resourceFailure`、遥测与代次隔离）；
  - 专用服务读写走 `lib/src/session/session_services.dart` 的 `SessionServices.run` / `write`；
  - 标准写入走 `lib/src/controller/diagnostic_calls.dart` 的 `LocalDiagnostics.observeWrite`；
  - 新增账号级偏好存储实现 `AccountScopedStore` 并登记到 `lib/src/host/local_data.dart` 的 `HostLocalDataStores._accountStores`，保证换号/退出清理与迁移不漏项；
  - 涉及相机、相册、文件、定位等原生能力时经 `lib/src/platform/defaults.dart`（`PlatformCapabilities`）由 `apps/ubaa_flutter` 与 `apps/ubaa_ohos` 双宿主注入，不把无 OHOS 适配的插件直接加入 `packages/ubaa_app/pubspec.yaml`。
- **UI 与写入**：在 `lib/src/ui/` 直接消费 mirrored 类型，展示格式化使用 Dart `extension`；页面走标准嵌套 `Navigator`、`IndexedStack` 和 `ShellUtility`（新校园服务在 `ShellUtilityEntry` 声明元数据，校园页、首页快捷入口与学段受众自动复用），**禁止**新增 `Shell*Inputs`、`*DetailAccess`、`FeatureDetail` 等透传袋；页面级错误用 `FriendlyErrorCard` / `ResourcePageScaffold` / `StatePanel`，操作反馈用 `UbaaFeedback.showError` / `showActionResult`（自动挂载“错误详情”且不把异常原文拼给用户）；写入按钮配合共享确认弹窗和局部防重入直调 Core `CommandExecutor`。

## 5. 多端入口与文档（按需接入）

未纳入本次任务时默认不顺手改动；需求明确包含时按下列路径接入：

- **校园助手（Agent）**：优先评估并入现有聚合工具（如 `campus_info`、`get_academic_info`、`get_spaces`）再考虑单开 → `crates/ubaa_tools/src/backend/` 共享后端 → `crates/ubaa_ai/src/agent/tools/mod.rs`（`register_scoped` 门控、`model_view`/`ui_cards`/`local_refs` 拆分、写入确认与 `WriteLog`）→ 需要跳页时同步 `packages/ubaa_app/lib/src/services/agent/ui_host.dart` 与 `run_app_action` → 更新[内置助手架构](../architecture/assistant.md)。
- **桌面 CLI 与 MCP** 共用 `crates/ubaa_cli/src/ops/`。用 `define_op!` 注册操作 ID、命令路径、操作类型、破坏性标记、恢复目标和执行函数。核对 `ubaa-cli schema [op_id]` 与对应的 `ubaa_*` 工具，覆盖写入不重试和结果未知的情况。变更 CLI JSON 合同时运行 `scripts/check/contract-versions.sh`。
- **文档与探针**：新增功能域按需更新[本地诊断手册](../runbooks/local-diagnostics.md)定位表、[项目现状](../project/status.md)、`docs/site/` 用户文档与 `tools/core_live/src/` 只读探针。

## 6. 高价值测试与提交流程自查

| 该写 | 不该写 |
|---|---|
| 上游请求/解析与脱敏 Fixture（覆盖真实可达的失败与部分读取分支） | 逐字段拷贝的 DTO 镜像测试或针对臆想不可达状态的防御测试 |
| 写前资格拦截、发后不自动重试、`outcome_unknown` 核对与写后缓存失效 | 绑定内部私有实现或靠正则/文本扫描源码的断言 |
| 账号隔离、退出清理、迟到异步结果丢弃与新增的 `projection/` 脱敏特例 | 重复造替身后端（复用 `FakeBridgeAdapter`、`DelegatingBridgeSessionClient` 和标准 `navigation.dart`） |
| 关键用户可见交互与枚举对齐（`dimensions.rs`、`feature_alignment_test.dart`、看板测试） | 大规模合成多页脚本或验证静态文案缺席的脆弱断言 |

提交流程自查：

1. 运行受影响层的聚焦测试（例如 `cargo test --locked -p ubaa-core --lib <模块>`、`just flutter-test ubaa_app test/<路径>`）。
2. 若改了 Bridge API，确认 `just flutter-codegen-check` 通过。
3. 提交前运行 `just check-fast`，推送前运行 `just check-fast push`；全量单测、多端构建与完整验收由远端 CI 承担。
