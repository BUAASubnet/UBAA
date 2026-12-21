# 新增校园功能最小改动路径规范

本文供新增或扩展校园功能的贡献者使用，规定从 Rust Core 到 Flutter 界面的最小改动路径。目标是在不增加重型检查脚本的前提下，避免重复 DTO、手写适配袋和冗余测试。

## 5 步最小路径

### 1. Core 唯一权威模型与校验

- 在 `crates/ubaa_core/src/domain/` 定义业务结构体与枚举，在 `crates/ubaa_core/src/features/<领域>/` 实现协议请求、解析、写前资格判断与校验，通过 `crates/ubaa_core/src/facade/` 暴露。
- **不重复定义**：不在 Bridge、CLI 或 Dart 中复制第二份校验规则或业务 DTO。
- 若涉及上游协议变更，先按[协议门禁](../../AGENTS.md#协议门禁)在 `docs/protocol/` 记录脱敏实证并补脱敏 Fixture。
- 若新增应用服务遥测功能枚举，同步更新 `docs/contracts/app-service.schema.json`、`crates/ubaa_core/src/app_service/types.rs`（由 `tests/dimensions.rs` 校验 `Feature::ALL` 与 `ErrorKind::ALL`）以及 `packages/ubaa_app/lib/src/bridge/app_service.dart` 中的穷尽 `switch`。

### 2. Bridge 显式 Mirror（避免 FFI 膨胀）

- 在 `crates/ubaa_flutter_bridge/src/api/mirrors.rs` 对需要暴露给 Dart 的 Core DTO 使用 `#[frb(mirror(...))]` 显式投影（按需加入，不批量暴露内部状态）。
- **类型红线**：
  - 公开 FFI DTO 禁止使用 `freezed` 代数枚举，禁止使用 `u64` / `usize`（统一改为 `i64` / `u32`，防止生成公开 `BigInt`）。
  - 同类型读取共用 `BridgeReadMode` 参数与 `(T, BridgeReadMeta)`（支持离线回退时返回 `Option<(T, BridgeReadMeta)>`）记录返回，不为缓存态另造克隆结构体。
  - Panic 经 `SanitizingHandler` 统一脱敏，不把原始错误正文或凭据跨 FFI 传给 Dart。

### 3. 运行一次 `just flutter-codegen`

- 修改 `crates/ubaa_flutter_bridge/src/api/` 后只运行一次：

```bash
just flutter-codegen
```

- 该脚本会先清空 `packages/ubaa_bindings/lib/src/rust/` 再用锁定的 FRB 2.13.0 重新生成并格式化 `frb_generated.rs`，自动清理孤立生成文件。
- 禁止手改生成文件；提交前或 CI 中用 `just flutter-codegen-check` 确认零漂移。

### 4. 在单一 `packages/ubaa_app` 内直接消费

- 全部 Dart 逻辑都在单一包 `packages/ubaa_app` 内，按现有层级接线：
  - `lib/src/bridge/`：调用 FRB 生成类型；遥测映射复用 `bridge/app_service.dart` 中的穷尽 `FeatureId -> Feature` `switch`。
  - `lib/src/store/` / `lib/src/session/`：接入 `ResourceStore` 槽位或 `AuthenticatedSession` 动作。
  - `lib/src/ui/`：直接消费 mirrored 类型，需要展示格式化时添加 Dart `extension`，不新建镜像模型类。
- **导航与接线红线**：使用标准嵌套 `Navigator`、`IndexedStack` 和 `ShellUtility` 接入页面，**禁止**新增 `Shell*Inputs`、`*DetailAccess`、`FeatureDetail` 等透传袋对象。
- 写入按钮只消费 Core 签发的 typed 资格与目标，配合共享确认弹窗和局部防重入标志直调 Core `CommandExecutor`。

### 5. 只写高价值测试

| 该写 | 不该写 |
|---|---|
| 上游请求/解析与脱敏 Fixture（含失败与部分读取分支） | 逐字段拷贝的 DTO 镜像测试 |
| 写前资格拦截、发后不自动重试、`outcome_unknown` 核对 | 绑定内部私有实现或字段数量/文案缺席的断言 |
| 账号隔离、退出清理与迟到异步结果丢弃 | 重复造替身后端（复用 `FakeBridgeAdapter`、`DelegatingBridgeSessionClient` 和标准 `navigation.dart`） |
| 关键用户可见交互流程（可点击入口、确认、空/失败/旧值状态） | 大规模合成多页脚本或脱离真实装配的桩测试 |

## 提交流程自查

1. 运行受影响层的聚焦测试（例如 `cargo test --locked -p ubaa-core --lib <模块>`、`just flutter-test ubaa_app test/<路径>`）。
2. 若改了 Bridge API，确认 `just flutter-codegen-check` 通过。
3. 提交前运行 `just check-fast`，推送前运行 `just check-fast push`；远端 CI 负责全量验收。
