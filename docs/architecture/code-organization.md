# 现行代码与目录组织

本页供需要在代码中定位或新增模块的贡献者使用，列出各包的所有权、Dart 包内的目录结构、状态所有者和防止结构退化的约束。分层与请求流转先看[架构概览](overview.md)。决定依据是 [ADR 0006](../adr/0006-explicit-dart-modules.md) 与 [ADR 0011](../adr/0011-network-architecture-v2.md)。

## 包边界

| 位置 | 所有权 |
|---|---|
| `crates/ubaa_core` | 协议、认证、自动软路由、会话、缓存、解析和业务资格；宿主只使用 facade |
| `crates/ubaa_flutter_bridge` | 单槽 `BridgeClient`、typed FRB 映射、单向事件流和直接写入绑定 |
| `crates/ubaa_test_support` | 脱敏协议夹具与 Mock transport |
| `crates/ubaa_tools` | 助手和桌面 MCP 共用的校园后端和本机日程操作，包括时间区间、教室空闲节次、日程冲突、预约核对和成绩统计 |
| `crates/ubaa_ai` | [Rig 对话与工具](assistant.md)、工具参数、候选引用、确认与执行编排、账号历史与记忆、加密快照 |
| `crates/ubaa_command` | 公共命令定义、参数、human/JSON 输出与退出码 |
| `crates/ubaa_cli` | 桌面控制台程序、标准流、信号、命令调度与桌面 MCP |
| `crates/ubaa_runtime` | GUI 与 CLI 共享账号绑定、恢复许可、只读补跑与交付检查。`desktop` 功能另提供桌面材料和缓存访问 |
| `crates/ubaa_vault` | 与 GUI 兼容的系统安全存储、材料事务和进程间锁 |
| `tools/core_live` | 独立的只读真实验证程序 |
| `apps/ubaa_flutter`、`apps/ubaa_ohos` | 官方五平台与 OHOS 薄宿主、原生 runner；官方宿主同时提供桌面命令模式入口 |
| `packages/ubaa_domain` | 不可变展示、查询、结果和隐私模型 |
| `packages/ubaa_app` | 会话生命周期、查询目标解析、业务动作与结果处理、槽位缓存和 Bridge 适配 |
| `packages/ubaa_host` | 常驻外壳、已登录导航树、平台能力和界面反馈 |
| `packages/ubaa_platform` | 平台能力、安全材料、目录、偏好和类型化错误 |
| `packages/ubaa_ui` | 领域组件、导航、查询、表单与响应式展示 |
| `packages/ubaa_bindings` | FRB 生成输出与锁定 Cargokit，不手改生成实现 |
| 三个 OHOS 插件包 | 上游原生适配和最小本地修订，见[适配清单](platform-adapters.md) |

Rust package 保留 `ubaa-core`，Dart package 保留 `ubaa_app`。领域名称沿用 `schedule/grades/bykc/cgyy/libbook/ygdk/spoc/judge/evaluation/signin`，不继续增加 `boya/rooms/sports` 等目录别名。

## 模块与状态

```text
ubaa_app/lib/src/
  session/
    app_session.dart              # 启动恢复、会话切换和异步退出
    authenticated_session.dart    # 单次登录的客户端、资源、日程与助手
    feature_actions.dart          # 业务动作、核对结果与错误处理
    account_lifecycle.dart        # 登录、退出、清账号、应用服务与材料生命周期
    login_context.dart            # 候选登录、取消与原地重认证
    interactive_login_flow.dart   # 交互式登录（验证码 / L0b）状态流
  store/
    resource_store.dart           # 会话级资源槽位与事件路由
    feature_targets.dart          # 按查询、本研、校区和日期选取槽位
    resource_slot.dart            # 单个资源槽位的请求令牌、取消与局部订阅
    dynamic_slot_registry.dart    # 按查询键隔离的动态槽位注册表与淘汰
    course_hub_store.dart         # 课程主页聚合槽位
    home_todo_coordinator.dart    # 首页待办投影协调
    storage_watermark_sync.dart   # 双进程 mutation_seq 水位同步
  bridge/
    bridge_adapter.dart           # 抽象 Bridge 适配器接口
    live_bridge_adapter.dart      # 生产单槽 BridgeClient 绑定与子域分派
    contract_version.dart         # Dart 侧接受的 Bridge 合同版本
    agenda/ assignments/ bhpan/ features/ home/ support/
  write/                          # 前端提交前输入预校验（cgyy_validation / ygdk_validation）
  controller/
    error_mapper.dart             # Core / Bridge 错误到平台 UiError 的映射适配
  services/
    assistant.dart                # 对话、账号与接收方，按轮装配工具
    records/ business/            # 本机资料和学校业务的范围核实与接线
  presentation/ contracts/

ubaa_ui/lib/src/
  widgets.dart                    # 原公开组件的显式导出
  app/                            # 壳、登录、个人页、设置、弹窗与 Shell 写/同步接线
  features/<领域>/                # 独立领域组件
  common/                         # 公共读页面框架、错误卡、详情页与筛选控件
  shared/                         # 无业务状态的共用展示、确认弹窗与反馈提示
  write/<领域>/                   # 表单、草稿与局部防重入状态
```

现行架构按 [ADR 0011](../adr/0011-network-architecture-v2.md) 组织（已废除旧 `AppController`、`WriteCoordinator`、`BridgeBackend` 以及 ADR 0007/0008 的全局 `SessionScope`/`AcademicTermsOwner`/`ControllerActivityOwner`）：

- **会话与生命周期**：`AppSession` 每次登录或本地恢复时创建独立的 `AuthenticatedSession`。退出后直接释放旧会话，下一次登录使用新的 `ResourceStore`。
- **读取与状态订阅**：`ResourceStore` 为每个业务槽位维护独立的 `ResourceSlot`，UI 按槽位精准订阅并触发局部刷新，不再使用单一巨型 `ChangeNotifier`；动态查询使用 `DynamicSlotRegistry` 按键隔离。
- **写入与确认**：原业务页按操作请求确认，助手的所有写入都需确认，批量操作可一次确认清单。各入口防重入后，经 `AuthenticatedSession` → `BridgeSessionClient` 调用 Core `CommandExecutor` 单阶段执行；`write/` 仅做提交前输入校验，不维护两阶段状态机。

Bridge 适配层的所有权：

- `LiveBridgeAdapter` 通过 `bridge_adapter.dart` 定义窄抽象边界，按子文件拆分 `reads`、`writes`、`dynamic_reads`、`interactive_login` 与领域扩展。
- 单槽 `BridgeClient` 生命周期与事件泵（`BridgeEvent`）由 `AuthenticatedSession` 与 `LiveBridgeAdapter` 管理；不为单个领域另建账号会话或写状态机。

UI 模型与 callback 经构造参数传递。`part` 只用于同一局部 State 的紧密实现，不再聚合整个应用。公共 barrel 显式导出原组件，不批量公开内部实现。照片、锁码等专属生命周期独立管理。

## 测试与入口

普通测试在 `packages/ubaa_app/test/` 按 `session`、`store`、`bridge`、`write`、`services`、`features`、`contracts` 与 `command` 组织（UI、Host、Platform 各自放在对应包的 `test/` 目录）；共享夹具放 `packages/ubaa_test_support`。每个行为文件独立注册，不依赖其他文件留下的窗口、时钟或全局状态。

原生集成只保留真实平台能力和真实 FFI，其余合成全流程与人工预览已删除；合成夹具位于 `apps/ubaa_flutter/test/support/`，覆盖范围见[测试策略](../development/testing.md)。

## 防止退化

结构约束由 `just structure-check` 调度布局和模块检查，入口见[开发命令](../development/commands.md)。

- 受管手写源码每文件至多 1,000 行、每目录直属源码至多 16 个，包括 Python、CJS 和 MJS。现有超限写入 A1 baseline，额度只许收紧。FRB 生成文件与 Cargokit 排除在外。
- 全部自有 Dart 包和 app 的源码都检查 library 聚合规模和 part 唯一归属。UI library 上限 2,000 行，其余 1,000 行。聚合时加总 library 和全部 part，现有超限按 A2 baseline 纳入棘轮。
- 自有包的生产 `lib` 导入、导出和 pubspec 的生产依赖遵循[工程规范中的依赖方向](../development/engineering-standards.md#跨宿主边界)。D1 baseline 记录现有引用上限。
- 依赖环从 `ubaa_ui` 和 `ubaa_app` 的 `lib` 播种并沿自有源码依赖验证。
- 原生入口与清单保持双向一致，辅助文件中的真实账号标记也要检查；真实和人工入口不进入默认 CI。
- 公开 API 编译、类型、内部成员边界、行为、golden 与 FRB 生成一致性各自保留独立覆盖。

阈值只是防线，代码定位和状态所有权仍需评审。小领域保持平铺；机械移动、行为修改、生成输出和 golden 更新分开审查。

## 文档与证据

各类文档的存放位置见[文档规范](../development/conventions.md#文档规范)。默认源码检索使用 `just source-files` 或限定源码目录的 `rg`。
