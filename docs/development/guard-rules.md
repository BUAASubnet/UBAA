# 结构与合同规则登记

本页供贡献者和评审者查找规则的执行入口、存量额度和失败夹具。阻断规则在所列入口失败时阻止验收。评审规则由 [PR 评审清单](../../.github/pull_request_template.md)核对。兼有两种模式的规则，其合同测试锁定当前已覆盖的行为，新增入口和规则适用范围由评审确认。

基线文件位于 [脚本的 baseline 目录](../../scripts/check/structure/baseline/)。结构棘轮登记允许保留的存量违例，P3 登记公开合同的当前形状。各检查的运行方式见[开发命令](commands.md)。

## 已接入的结构守卫

| 编号 | 防止什么 | 模式 | 执行入口 | 基线文件 | 失败夹具 |
|---|---|---|---|---|---|
| A1 | 手写文件或目录继续膨胀 | 阻断 | `just layout-check` | `A1.json` | [布局夹具](../../scripts/tests/checks/layout_gate_test.py) |
| A2 | 用 Dart part 拆分掩盖 library 过大 | 阻断 | `just module-check` | `A2.json` | [依赖图夹具](../../scripts/tests/module_graph_test.py) |
| A3 | Dart 函数继续增长 | 阻断 | `just structure-dart-check` | `A3.json` | [Dart 结构夹具](../../scripts/tests/structure/dart_fixtures.py) |
| B1 | Dart 普通函数的形参继续增加 | 阻断 | `just structure-dart-check` | `B1.json` | [Dart 结构夹具](../../scripts/tests/structure/dart_fixtures.py) |
| B2 | Dart 构造参数膨胀或五个热点构造器继续增加参数名 | 阻断 | `just structure-dart-check` | `B2.json`、`B2-params.json` | [Dart 结构夹具](../../scripts/tests/structure/dart_fixtures.py) |
| C1 | 自有枚举或 sealed 类型新增成员时被兜底吞掉 | 阻断 | `just structure-dart-check`、`just structure-rust-check` | Dart 使用比较提交的 AST，Rust 使用 `C1-Rust.json` | [Dart 结构夹具](../../scripts/tests/structure/dart_fixtures.py)、[Rust 结构夹具](../../scripts/tests/structure/rust_fixtures.py) |
| D1 | Dart 层出现新的逆向依赖 | 阻断 | `just module-check` | `D1.json` | [依赖图夹具](../../scripts/tests/module_graph_test.py) |
| D1-CLI | CLI 入口导入 Flutter 或依赖 Flutter 的插件，导致纯 Dart 编译失败 | 阻断 | `just structure-dart-check` | — | [CLI 导入闭包夹具](../../scripts/tests/structure/cli_guard_fixtures.py) |
| D3 | Dart 包形成依赖环 | 阻断 | `just module-check` | — | [依赖图夹具](../../scripts/tests/module_graph_test.py) |
| F1 | 手写 Rust 增加无理由的 lint 抑制 | 阻断 | `just structure-rust-check` | `F1.json` | [Rust 结构夹具](../../scripts/tests/structure/rust_fixtures.py) |

## 第二轮规则

| 编号 | 防止什么 | 模式 | 执行入口 | 基线文件 | 失败夹具或合同测试 |
|---|---|---|---|---|---|
| S1 | 异步任务发布旧账号、旧会话作用域或过期 `ReadFence` 的结果 | 阻断、评审 | Flutter 的 `ubaa_app` 测试、Rust `ubaa_core` 测试、PR 清单 | — | [账号隔离与迟到异步读取合同](../../packages/ubaa_app/test/session/account_isolation_test.dart)、[课程中心归属与投影合同](../../packages/ubaa_app/test/course_hub_test.dart)、[Core 单飞与 ReadFence 合同](../../crates/ubaa_core/tests/m1_network_v2.rs) |
| S2 | 上一账号的数据、槽位或页面状态泄漏到下一账号 | 评审 | `ubaa_app` 测试、PR 清单 | — | [账号隔离与清理合同](../../packages/ubaa_app/test/session/account_isolation_test.dart) |
| S3 | 异常、取消或替换后资源泄漏、动态槽位未回收或整棵树重建 | 评审 | `ubaa_app`/`ubaa_host` 测试、PR 清单 | — | [动态槽位 60s 回收与取消合同](../../packages/ubaa_app/test/store/dynamic_eviction_test.dart)、[HostPhaseHome 局部重建隔离](../../packages/ubaa_host/test/lifecycle/rebuild_isolation_test.dart) |
| S4 | 重入造成重复读、等待错误任务或取消后占锁（含 `QuerySingleflight` 与 L0b 5s 超时） | 评审 | `ubaa_app` 测试、PR 清单 | — | [SWR 与单飞刷新合同](../../packages/ubaa_app/test/store/resource_store_test.dart)、[L0b 5s 超时与事件流合同](../../packages/ubaa_app/test/session/l0b_and_events_test.dart) |
| K1 | 错误原因、平台通道或 CLI 输出新增键时消费者漏登记 | 阻断 | Flutter 的 `ubaa_app`、`ubaa_platform` 测试和 Rust `ubaa-command` 测试 | — | [错误文案键集](../../packages/ubaa_app/test/contracts/error_reason_contract_test.dart)、[平台方法与回调](../../packages/ubaa_platform/test/contracts/platform_channel_contract_test.dart)、[CLI 成功分支](../../crates/ubaa_command/tests/cli_contract/output_helpers.rs) |
| K2 | 各层使用不同业务边界，导致可选却不可提交 | 评审 | PR 清单 | — | — |
| K3 | 宿主重新推断写入资格或绕过 `CommandExecutor` 直接提交未校验目标（前端确认弹窗 + `_submitting` 防重入后直写，无 `WriteIntent`） | 评审 | `ubaa_host`/`ubaa_ui` 测试、PR 清单 | — | [直接写入协调与注销边界](../../packages/ubaa_host/test/write/coordination_test.dart)、[UI 直接写生命周期](../../packages/ubaa_ui/test/write/direct_lifecycle_test.dart) |
| K4 | 缓存、确认或执行沿用了其他查询、对象或被 `DIRECT_ONLY` 禁止的路线 | 阻断、评审 | Flutter 的 `ubaa_app` 测试、Rust `ubaa_core` 测试、PR 清单 | — | [签到来源与资格隔离合同](../../packages/ubaa_app/test/features/assignments/bridge_test.dart)、[博雅选课与写权限合同](../../crates/ubaa_core/tests/bykc/write_authority.rs)、[路由隔离与 15m 内存表合同](../../crates/ubaa_core/tests/m1_network_v2.rs) |
| P1 | 投影把不完整结果标为完整，或因局部子项失败用 `complete: false` 锁死聚合缓存（应采用子作用域合并并记录 `failed_subscopes` 元数据） | 阻断、评审 | Flutter 的 `ubaa_app` 测试、Rust `ubaa_core` 测试、PR 清单 | — | [课程中心投影与关联合同](../../packages/ubaa_app/test/course_hub_test.dart)、[签到分组与离线投影合同](../../packages/ubaa_app/test/features/assignments/bridge_test.dart)、[子作用域合并与希冀扫描合同](../../crates/ubaa_core/tests/m1_network_v2.rs) |
| P2 | 格式键、标签或索引变化后历史记录不可读（含 SQLite v8→v9 抢救 `user_state`） | 评审 | Rust `ubaa_core` 测试、PR 清单 | — | [v8→v9 迁移与用户态抢救](../../crates/ubaa_core/tests/m1_network_v2.rs) |
| P3 | Bridge 或 CLI 公开合同变形却沿用原版本 | 阻断 | `just structure-dart-check`、`just script-check` | `P3-bridge.json`、`P3-cli.json` | [合同变形夹具](../../scripts/tests/structure/contract_shape_fixtures.py) |
| P4 | 多步持久化在失败或重启后留下半成状态 | 评审 | PR 清单 | — | — |
| P5 | 非幂等 POST 发出后自动重试或切换路线，或写后未调用 `repo.invalidate` 推进 `mutation_seq` 与 `scope_watermarks`（已废除 `readback_hints` / `OutcomeUnknown` 锁死） | 阻断、评审 | Rust `ubaa_core` 测试、`ubaa_app` 测试、PR 清单 | — | [写后 retry::never() 与水位失效](../../crates/ubaa_core/tests/m1_network_v2.rs)、[直接写入与槽位刷新](../../packages/ubaa_app/test/session/write_actions_test.dart)、[CLI 写后前台同步](../../packages/ubaa_app/test/store/resource_store_test.dart) |
| H1 | 降级把错误变成可误解的空结果、零值或旧值 | 评审 | PR 清单 | — | — |
| H2 | 一个错误码触发只适用于其中一种原因的处置（如 L0b 失败保留缓存可读、断网不误触发认证降级） | 阻断 | Flutter 的 `ubaa_app` 测试 | — | [L0b 交互降级保留缓存可读](../../packages/ubaa_app/test/session/l0b_and_events_test.dart)、[断网 0ms 收敛与恢复重验](../../packages/ubaa_app/test/session/network_and_sync_test.dart) |
| H3 | 转换错误时丢掉最终展示依赖的原因、阶段或路线 | 评审 | PR 清单 | — | — |
| T1 | 新能力的实现绕开了正式宿主的装配入口 | 评审 | PR 清单 | — | — |
| T2 | 替身绕开生产分派，导致测试没有命中实际调用（`AppSession` / `ResourceStore` / `LiveBridgeAdapter` 与 v104 `BridgeClient` 对齐） | 阻断、评审 | Flutter 的 `ubaa_app` 测试、PR 清单 | — | [Bridge v104 事件与快照投影合同](../../packages/ubaa_app/test/bridge/live_bridge_adapter_test.dart)、[启动预填与静默重验合同](../../packages/ubaa_app/test/session/app_session_startup_test.dart) |
| T3 | 测试重复装配与断言无关的参数，放大签名变更 | 阻断、评审 | `just structure-dart-check` 通过 Dart AST 拦截测试装配入口（`host_harness.dart`、`home_shell_harness.dart`）之外的生产 `UbaaMainShell`、`UbaaAppHost` 构造，其余重复装配由 PR 清单评审 | — | [Dart 结构夹具](../../scripts/tests/structure/dart_fixtures.py)、[宿主装配入口](../../packages/ubaa_host/test/support/host_harness.dart)、[UI 壳装配入口](../../packages/ubaa_ui/test/support/home_shell_harness.dart) |
| T4 | 断言反转、跳过测试或删除用例后失去覆盖 | 阻断 | `just test-diff-check` | — | [测试差异夹具](../../scripts/tests/structure/test_assertions_test.py) |
| T5 | 用例共享可变录波，或把实现顺序当成公开行为 | 评审 | PR 清单 | — | — |
| X1 | 支持的平台缺少通道处理、注册或不可用路径 | 评审 | PR 清单 | — | — |
| X2（第 9 条 CI 规则） | 平台构建漏输入，或产物无法装载和发布 | 阻断、评审 | `just script-check`、PR 清单 | — | [构建输入闭合与目标选择](../../scripts/tests/release/ci_selection_test.py) |
| X3 | 验证器漏传子步骤失败，导致验收误报成功 | 评审 | PR 清单 | — | — |
| X4 | DTO、缓存、日志或诊断交付了越界字段 | 评审 | PR 清单 | — | — |

构建目标在 [CI 改动选择脚本](../../scripts/check/ci/changes.py) 的 `BUILD_INPUTS` 中声明输入路径。新增或移动平台目录的手写源码时，先把实际消费该源码的目标补入声明。构建输入闭合检查会列出全部未归属的路径。
