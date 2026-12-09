# ADR 0011：网络架构 v2 全量重构

日期：2026-12-06
状态：已实施
取代：[ADR 0007](0007-operation-scopes-and-verification.md)、[ADR 0008](0008-internal-state-ownership.md)
被取代：无

> [!NOTE]
> 文中出现的 Bridge v104 / CLI v23 为本 ADR 落地时的版本快照；现行合同版本以 [Bridge 合同](../contracts/flutter-bridge.md) 与 [CLI 合同](../contracts/auth-and-user.md) 为准。

## 问题与证据

第一代异步架构在演进中累积了跨层摩擦与冗余机制：

1. **Core 内部强持有 `&mut self` 与锁竞争**：旧 `ClientRuntime` 需要 `&mut self`，迫使 `Bridge` 维护 `ClientPool` 与 `barrier.write()` 互斥门控，读取与写入互相阻塞；`DomainRoutes` 将 24 小时 WebVPN 降级结果落盘至 `domain_routes.json`，导致用户回到校园网后长时间被锁在 WebVPN 通道。
2. **两阶段写防御与 `WriteReadback` 过度复杂化**：14 项业务普遍引入两阶段 `WriteIntent` / `PendingWrite` / `WriteCoordinator` / SQLite `readback_hints` / `OutcomeUnknown` 横幅，反而造成待确认或未知结果弹窗冻结后台恢复与离线读取，同时未提供真正的传输层写后不重试隔离。
3. **跨语言反向 `DartFn` 回调与缓存表锁死**：旧 L0 凭据回填依赖跨 FFI 的反向 `DartFn` 回调，在热重启、OHOS 与 CLI 场景存在悬挂死锁风险；SQLite v8 的 `requests` 写锁表会在启动及并发读取时阻塞；多课程聚合刷新（如希冀 `JudgeSummaries`）因单门课程超时而把整份缓存锁死为 `complete: false`。
4. **Dart 状态碎片化与 UI 噪声**：`AppController`、`ReadScheduler`、7 重状态副本与 51 个代次计数器耦合过深；`HostPhaseHome` 监听根部变化触发整棵树重建；`LocalNetworkMonitor` 缺少断网 0ms 收敛与全平台去重；主界面与设置页充斥路线开关、`UiReportBusy` 劫持、双骨架 Key 叠影闪跳以及过度的“未完整加载”常驻横幅。

## 决定

采用独立长分支全量重写，将 Rust Core、FRB Bridge、Dart 应用层与 Flutter UI 统一切换至网络架构 v2：

### 1. Rust Core（`crates/ubaa_core`）

- **共享 `&self` `TransportHub` + 栈上 `RequestContext`**：`TransportHub`（`crates/ubaa_core/src/transport/hub.rs`）以不可变 `&self` 共享 `direct_http`（含 1.5s 快连池与 `reqwest::retry::never()` 写池）、`webvpn_http`、`ibuaa_http` 及两条物理隔离的 `RwLock<CookieJar>`。每请求状态（`reached_domains`、`network_failure_domain`、`cancellation`）迁入栈上 `RequestContext`（`transport/context.rs`）。
- **纯 `Auto` 软路由 + 15 分钟纯内存 `DomainRoutes`**：生产 App 与常规 CLI 全线运行纯 `Auto` 软路由，废除日常显式路线策略（仅 `tools/core_live` 通过内部 `route_pin` 保留诊断固定能力）。`RouteHint` 原子维护 `PreferDirect | PreferWebVpn`，`DomainRoutes`（`routing/domains.rs`）改为纯内存 15 分钟 TTL（`900s`），不写磁盘。`DIRECT_ONLY_DOMAINS`（`space.lib.buaa.edu.cn`、`bhpan.buaa.edu.cn`、`10.60.0.100`、`hzsso.buaa.edu.cn`、`221.12.169.12`、`hzsm.buaa.edu.cn`）绝不走 WebVPN；`OFF_CAMPUS_WEBVPN_DOMAINS` 在 `PreferWebVpn` 时直走 WebVPN。裸传输层切 WebVPN 严格限定于**零字节建连失败**或收到明确的 **69 字节校园网拦截页**，TCP 写出后的读取超时严禁切换路线重发。`on_network_changed()` 只重置底层连接池并发起 500ms 网关探测，绝不取消健康在途请求；`reset_network_routing()` 提供诊断排障逃生口。
- **三级单飞凭证树 `AuthTree`（`crates/ubaa_core/src/auth/tree.rs`）**：
  - **L0a**：`IbuaaCoordinator` 公网直连使用加密原生票据静默换票桥接 L1。
  - **L0b（单向事件流 + 正向 FFI，零反向 `DartFn`）**：L0a 不可用时，Rust 生成 `request_id`、挂起带 **5 秒硬超时**的 `tokio::sync::oneshot` 并通过事件流发送 `CoreEvent::RequestL0bCredential`；Dart 通过正向 FFI `supply_l0b_credential`（`zeroize::Zeroizing<String>` 单次消费即清零）或 `decline_l0b_credential` 唤醒；超时或失败自动释放 L0 锁、进入冷却并发送 `AuthNeedsInteraction`，**保留已缓存页面可读，绝不踢回登录页**。
  - **L1**：`Direct` 与 `WebVpn` 各自持有独立的 `SingleflightGate { lock, auth_gen }`，配合双槽 `session.json` CAS 实现 GUI 与 CLI 多进程共享与 8-way 401 单飞防惊群。
  - **L2**：14 个有状态业务子系统各持独立的 `SubsystemGate { lock, version }` 与 `BusinessSessionCache`，其中 `Judge` 锁严格串行化服务端 `select_course`。
- **统一 `Repository` + SQLite v9 + 自驱动扫描（`crates/ubaa_core/src/repository/`、`cache/store/`）**：
  - **SQLite v9 四表结构**：保留 `control`（含 `mutation_seq`、`account_epoch`、`database_id`、`active`）与 `entries`（键 `HMAC(account_alias, query_key)`，不含 `route`）；新增非淘汰的 `user_state`（存储 `JudgeLinkOverrides`、`GradeScoreBaseline`、`ImportedSchedules`，仅随“退出并清除账号”删除）与 `scope_watermarks`（记录写后/清理失效水位）；彻底删除 `requests` 与 `readback_hints` 表。
  - **v8 → v9 原子抢救迁移**：打开 v8 库时在 `Immediate` 事务内二次校验版本并保留 `active`/`epoch`/`database_id`，只读扫描 v8 `entries` 抢救全部历史学期的上述三类不可再生用户状态至 `user_state` 后干净重建为 v9，不触碰独立明文 `agenda` 库。
  - **无锁 `ReadFence`、子作用域合并与 `QuerySingleflight`**：读前采集轻量的 `ReadFence`；落盘核对 `database_id`/`account_epoch` 及 `fence.started_seq >= scope_watermarks[key]`，杜绝写前慢读覆盖写后状态。聚合资源（如 `JudgeSummaries`、`CampusMetrics`）采用**子作用域合并（Sub-scope Merge）**：成功子项覆盖旧值、失败子项保留上次缓存并记录 `failed_subscopes` 元数据，绝不伪造 `complete: false`。同 `(account, query_key)` 通过 `QuerySingleflight` 合并并在 `invalidate` 时取消陈旧任务。
  - **自驱动扫描器**：SPOC、希冀、评教与 20 周课表导入在 Rust 内部驱动；无本地缓存时首包立返并按 800ms 合并推送，已有缓存时静默攒完一次性原子替换；希冀扫描跨课串行、同课内 `buffer_unordered(4)` 强制禁 `3xx` 自动跟随并沿用分段衰减 TTL（`15m`/`6h`/`7d`），手动刷新与单题详情强制穿透重验。同步修正 `ygdk` 非打卡期空 `term_id`、`spoc` 重复 ID 与 `agenda`/`cgyy` 未访问分页的完整度语义。
- **直接 `CommandExecutor`（`crates/ubaa_core/src/facade/command_executor.rs`）**：废除 14 项业务的两阶段 `WriteIntent` / `PendingWrite` / `readback_hints` / `OutcomeUnknown`。写前遇 401/SSO 跳转走 `AuthTree` 单飞重放 1 次；非 `DIRECT_ONLY` 写操作遇零字节建连失败或 69 字节拦截页在**命令入口级**切换至 WebVPN 重建执行（重新获取会话绑定 Token，严禁在裸 HTTP 层改写 URL）；POST 发出后严格 `reqwest::retry::never()`；写成功后立即调用 `repo.invalidate` 推进 `control.mutation_seq` 并触发关联重验。保留 4 个真实协议特例的最小专用句柄（`PreparedSigninScan`、`HangzhouCgyy` 滑块挑战、`Evaluation` 问卷与 `AgendaSync` 云盘对账），绝不阻塞全局读。

### 2. Bridge v104 & CLI v23（`crates/ubaa_flutter_bridge`、`crates/ubaa_command`）

- **`BridgeClient` 单槽无锁投影（合同 v104）**：删除 `ClientPool`、`api/write/{prepare,commit,support,readback,lifecycle}.rs`、`api/read/write_readback.rs` 与旧多路线恢复模块。`BridgeClient` 仅持有 `Arc<RwLock<Option<Arc<UbaaClient>>>>`；登录前使用 `open`，已登录账号通过 `open_account` / `activate_account` 同步携带 `BridgeBootstrapSnapshot`（含今日/本周课表、待办预览、用户资料、`mutation_seq`、`account_epoch`）在进入主页前完成预填；单一 `subscribe_events(StreamSink<BridgeEvent>)` 推送资源更新、L0b 请求、需交互认证与账号失效事件，配合正向 `supply_l0b_credential` / `decline_l0b_credential`、`check_mutation_seq`、`reset_network_routing`、`on_network_changed` 与直接领域写入口。
- **CLI v23**：`crates/ubaa_command` 移除 `--mode`（`CliConnectionMode`）及两阶段写/回读模板代码，直连 `CommandExecutor` 并推进 `control.mutation_seq`，使 GUI 切回前台即可同步 CLI 写入；`CLI_JSON_SCHEMA_VERSION` 升至 `23`。

### 3. Dart 应用层、平台与 UI（`packages/ubaa_platform`、`ubaa_app`、`ubaa_host`、`ubaa_ui`）

- **`LocalNetworkMonitor`**：全平台统一 `Set<String>` 接口去重，断网 **0ms** 立即收敛为 `offline = true`，恢复/切网采用 **800ms** 防抖迟滞并仅触发 `on_network_changed(true)` 与可见超期槽位重验。
- **`AppSession` + `ResourceStore` + `ComputedListenable<T>`**：删除 `AppController`、`ReadScheduler`、`WriteCoordinator`、`WriteReadback`、双重试/恢复队列与 51 个代次计数器。`AppSession` 维护最小核心信号（`phase`、`user`、`offline`、`needsInteraction`、`error`、`accountScope`）与账号隔离；`ResourceStore` 管理正交状态（`data + activity + issue + updatedAt + stale`）的常驻核心槽位与引用计数动态槽位（最后监听者移除 **60 秒**后取消在途请求并回收），前台通过 `checkMutationSeq()` 同步 CLI 变动，并实施经典 SWR `staleTime`（课表/待办/作业 3～5 分钟、考试/成绩/资料 30 分钟、整学期课表 4 小时）。
- **零路线 UI 与零闪动界面**：`HostPhaseHome` 仅订阅会话阶段与网络/交互提示，shell 与各页面通过局部 `ValueListenableBuilder` 订阅各自槽位。彻底移除主界面、登录页与设置页的日常路线开关、顶栏路线图标与 `WriteReadbackNotice`（仅在“设置 → 诊断与排障”最底部保留“重置网络连接与路由状态”单按钮）。写入口采用标准前端确认弹窗 + 按钮级 `_submitting` 防重入。`UiSyncStatus` 仅在 `initialLoading` / `userRefreshing` 时转圈（强制 `600ms` 最短驻留与 `500ms` 冷却），废除 `UiReportBusy`。首页课表与待办统一单一骨架 Key（`home-schedule-skeleton` / `home-todos-skeleton`）、修复待办未就绪时的假空态、使用 `AnimatedSize` + 首次淡入；课程中心、首页与日程下沉局部缺损至二级详情，消除常驻“未完整加载”横幅。

## 取舍与验证

- **不采用局部补丁或双模式过渡垫片**：一次性升级 Bridge v104、CLI v23 与 SQLite v9，代价是同步更新跨语言绑定、测试替身与结构基线，但彻底消除了历史双轨状态机并存的维护成本。
- **独立证据覆盖**：Rust Core 并发与迁移规则由 `crates/ubaa_core/tests/m1_network_v2.rs` 覆盖；Bridge 与 CLI 合同由 `crates/ubaa_flutter_bridge`、`crates/ubaa_command` 与 `D1-CLI` 守卫覆盖；Dart 会话、SWR、动态槽位回收与 `AsyncPause` 并发交错由 `packages/ubaa_app/test/`、`packages/ubaa_platform/test/` 覆盖；Host 局部重建隔离与 UI 零噪/零闪动由 `packages/ubaa_host/test/`、`packages/ubaa_ui/test/` 覆盖。
