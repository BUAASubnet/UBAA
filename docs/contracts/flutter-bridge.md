# Flutter Bridge 合同

## 概念

Flutter 与 OHOS 宿主通过 FRB 2.13.0 的 typed 接口调用 Rust Core facade。Bridge 投影 Core 的结果、单向事件流与少量真实协议句柄，不自己实现学校协议。接口、类型及字段以 [Rust Bridge API](../../crates/ubaa_flutter_bridge/src/api/)、`mirrors.rs`（`#[frb(mirror(...))]` 显式投影）和[已生成的 Dart 绑定](../../packages/ubaa_bindings/lib/)为准。学校请求依据见[协议对照](../protocol/README.md)。

## 不变量

- **同链生成与零膨胀类型边界。** 原生库与 Dart 绑定按同一 FRB 2.13.0 生成链交付（见 [`client.rs`](../../crates/ubaa_flutter_bridge/src/api/client.rs) 与 [`live_bridge_adapter.dart`](../../packages/ubaa_app/lib/src/bridge/live_bridge_adapter.dart)），由 `just flutter-codegen` 先清空 `packages/ubaa_bindings/lib/src/rust/` 再重新生成，`just flutter-codegen-check` 保障零漂移。公开 FFI DTO **零 `@freezed` 代数枚举、零公开 `BigInt`**（公开整型使用 `i64` / `u32` 而非 `u64` / `usize`；`BigInt` 仅存在于 FRB 内部生成的 `usize`/句柄指针胶水）。
- **Panic 脱敏处理器。** `FLUTTER_RUST_BRIDGE_HANDLER` 使用 [`SanitizingHandler`](../../crates/ubaa_flutter_bridge/src/api/simple.rs)，将跨 FFI 的 panic 载荷统一改写为固定安全文案 `"bridge operation failed internally"` 并去掉回溯，同时保留宿主既有 panic 钩子与安全遥测位置记录。
- **同型读取记录（`BridgeReadMode`）。** 读取接口按 `BridgeReadMode`（`Auto` / `Cached`）复用同一套 mirrored DTO，返回 `(T, BridgeReadMeta)`（支持离线回退时为 `Option<(T, BridgeReadMeta)>`），不再为缓存态另建重复 DTO 结构体。
- **账号边界与单一 Dart 核心包。** 官方五平台与 OHOS 均复用单一 `packages/ubaa_app`（内含 `domain`、`platform`、`bridge`、`session`、`store`、`services`、`host`、`ui` 等目录），使用标准嵌套 `Navigator`、`IndexedStack` 和 `ShellUtility`。六平台统一通过 `LocalAccountStateStore`、`flutter_secure_storage` 与进程内 `AccountFence`（`bind_account_generation` / `revoke_account_generation`）管理本机账号。`ihomeSetReaction`、`ihomeCreateAppeal`、`ihomeSubmitEvaluation` 必须传入读取对应目标、配置或待评价部门（`ihomeWaitEvaluationDepartment`）时的 `expectedRoute`；发送前路线变化拒绝提交，回执路线不符记为未知且禁止自动重发（关注/支持另做只读核对）。缓存格式（SQLite v9）与 CLI 输出版本各自独立。
- **隐私边界。** 宿主只使用 typed DTO 和不透明句柄，不重建路线、解析上游正文或取得 Cookie、会话、Token、签名。扫码、交互验证码、L0b 短期密码与主动导出的完整诊断仅从各自专用入口交付。诊断范围见[本地诊断手册](../runbooks/local-diagnostics.md)。
- **单槽客户端与启动快照。** 登录前通过 `BridgeClient.open` 异步打开无库客户端。已登录账号通过 `BridgeClient.openAccount` 同步获取 `(BridgeClient, BridgeBootstrapSnapshot)`，已有客户端通过 `activateAccount` 异步获取快照。两种方式都接收 32 字节的 `cacheKey`，Rust 读取后立即清零传入的字节缓冲区，并为账号绑定 SQLite v9 与 `AgendaStore`。首页首帧使用快照中的 `CachedTodaySchedule` 和 `CachedWeekSchedule` 预填课表，两项均可为空。日程覆盖读取失败时，`overlayFailure` 返回 `CacheError`。
- **单向事件流与正向 L0b FFI。** `BridgeClient::subscribe_events(StreamSink<BridgeEvent>)` 推送 `ResourceUpdated`、`RequestL0bCredential { request_id }`、`AuthNeedsInteraction { reason }`、`SessionChanged` 与 `AccountInvalidated { reason }`。宿主响应 `RequestL0bCredential` 时调用同步正向 FFI `supply_l0b_credential`（立刻移入 `Zeroizing<String>` 并在 SSO POST 后清零）或 `decline_l0b_credential`。
- **账号代次围栏与读取恢复。** 显式登录经 `beginLoginCandidate` 在内存认证，异号切换先确认清除原账号数据；`bindAccountGeneration` 提交候选会话，`revokeAccountGeneration` 撤销旧代次。可重复读取遇已知路线主会话过期或同号更新时，仅在仍有恢复许可时补跑一次；异身份、业务子系统认证失败、指定路线、下载和写入不进入补跑。
- **独立桌面命令。** `ubaa-cli` 拥有自己的数据目录和系统安全存储命名空间，直接调用 Core，不经 Bridge。
- **路由控制。** 仅保留 `on_network_changed(online)` 与诊断排障入口 `reset_network_routing()`。
- **专用接口。** 保留 `hangzhouCgyyOrdersOnRoute`、异步 `exportRawDiagnostics`、落盘扫描 `cloudPrintScanToFile` / `cloudPrintScanPdfToFile`、`spocSubmitAssignment`（显式 `action`、`path`、`name` 与传输句柄）、课堂 PPT 打包 `prepareClassroomSlideExport` / `exportClassroomSlidesPdf`、`accountScope` / `setCampusPreference` 与同步 `end_local_session` / `dispose`。

<a id="2-生命周期与并发"></a>

- **生命周期与并发。** Core `UbaaClient` 全接口采用 `&self` 无锁共享 `TransportHub` 与 `AuthTree`，同域名/子系统由 `QuerySingleflight` 与 L2 `SubsystemGate` 协调。`subscribe_events` 更换或 `dispose` 时原子取消旧事件泵；释放句柄后调用返回 `ClientDisposed`。
- **首页投影与扫描。** 冷启动和在线首页共用 `BridgeAgendaEntry`；冷启动在一次 SQLite 读事务中加载七类来源并应用日程覆盖。SPOC 扫描返回本次完整度与当前学期；课表导入推送 `ScheduleImportProgress`。
- **读取观测。** 阳光打卡保留同周期已知次数，明确的 0 优先；研讨室、座位预约、博雅分页和本科成绩携带完整度；成绩基线按账号、学段和学期隔离。

<a id="6-写-intent"></a>

- **直接写入与协议句柄。** [Bridge 写入 API](../../crates/ubaa_flutter_bridge/src/api/write/) 与 [`client.rs`](../../crates/ubaa_flutter_bridge/src/api/client.rs) 直接投影 Core [`CommandExecutor`](../../crates/ubaa_core/src/facade/command_executor.rs) 的领域写入口（`bykc_select_course`、`bykc_deselect_course`、`bykc_sign_course`、`libbook_reserve`、`libbook_cancel_booking`、`library_loan_renew`、`ygdk_submit`、`cgyy_submit_reservation`、`cgyy_cancel_order`、`hangzhou_cgyy_submit_reservation`、`hangzhou_cgyy_cancel_order`、`evaluation_submit_courses`、`spoc_submit_assignment`、`ihome_accept_agreement`、`ihome_set_reaction`、`ihome_create_appeal`、`ihome_submit_evaluation`、`repair_create`、`repair_review_submit`、`cloud_print_upload`、`cloud_print_delete` 及 `bhpan` 直接写；评价前先由只读 `ihome_wait_evaluation_department` 取得待评价部门与路线）。仅 4 个真实协议特例保留轻量句柄：
  - **iClass 扫码签到**：`prepareSigninScan` / `commitSigninScan` / `cancel`、`decodeQrImage` / `parseSigninScanQr`。
  - **杭州预约验证码**：`hangzhou_cgyy_captcha` 返回滑块图片与本地挑战标识。
  - **教学评教**：完整问卷保留在 Core，按课程提交并返回四态结果。
  - **日程云盘同步**：`agenda_sync_run` 与 `agendaSyncPhase`。
- **发后不重试与写后失效。** 非幂等 POST 经 `retry::never()` 发送通道至多发送一次；发送前遇 401 或零字节/69 字节校园网拦截由 `CommandExecutor` 在命令入口级重认或切 WebVPN，进入 POST 后严禁跨路线或重发。写入成功后由 Core 立即调用 `repo.invalidate` 推进 `control.mutation_seq` 与 `scope_watermarks` 并触发 `ResourceUpdated`。
- **SPOC 文件作业核对。** 最终提交可能已发出且无明确拒绝时，Core [原路只读核对一次](../protocol/parity/write-actions.md#2026-12-12-spoc-文件作业提交核对)。无法确认时返回 `OutcomeUnknown`，失效列表与目标详情并发送 `ResourceNeedsRefresh`。
- **评教核对事件。** 有已提交项、结果未知项或已发送后批次出错时，Core 发送一次 `ResourceNeedsRefresh`，宿主撤下旧写权限并只读刷新。
- **财务与遥测。** `FinanceIncome` 提供可空 `department`、`projectCode`、`projectName`；报销款查询通过独立 `financePrivateReimbursements` 读取 `FinancePrivateReimbursements`，只投影凭证日期、凭证编号、分录编号、摘要、报销金额、对方单位、对方银行与交易状态，不提供对方账号、回单图片或认证材料。两类查询均返回 `BridgeFinanceMeta`。在线读取时，只有本次快照写入成功，`savedForOffline` 才为真。写入失败时保留在线结果，`saveError` 返回 `CacheError`。未绑定仓储时没有保存回执。Dart 崩溃只上报净化异常类型和可选仓库内栈帧；功能标识与 `app_service.schema.json` 同步（`library_loans`、`dormitory` 等）。
- **宿舍与电表。** `dormitory_snapshot` 经 `#[frb(mirror(...))]` 投影 `DormitorySnapshot` 与 `BridgeDormitoryMeta`（内含 `BridgeReadMeta` 与可选 `meterError: BridgeError`），由 `BridgeReadMode::Auto.read` 和 `RecoveryTarget::Dormitory` 负责账号代次检查和读取恢复。电表匹配不唯一/缺失或单表读取失败时，`meters` 保留成功的读数，`meterNotice` 标明提示，`read.complete` 记为 `false`，并通过 `meterError` 透出安全诊断错误供本地诊断与「错误详情」记录。电价以万分之一元投影，参考金额以分投影。宿主无法取得 SSO Cookie、公寓 token、学号或个人详情中的其他字段。
- **随手拍（报修与诉求）。** `repair_*` 共 9 个只读接口与 2 个写入接口（`repair_create`、`repair_review_submit`）经 `#[frb(mirror(...))]` 直接投影 21 个 `Repair*` 领域类型并返回 `(T, BridgeReadMeta)`；只读调用经 `BridgeReadMode::Auto.read` 与 `RecoveryTarget::Repair` 保护，写入调用经 `BridgeReadMode::Auto.online` 绑定 `expectedRoute`、单次提交且发后不重试，结果不明时返回 `OutcomeUnknown` 并由页面刷新核对，不进入 `ResourceStore` 持久化。WebForms 隐藏字段、客户隐藏字段、`pn`、照片路径与 `ClientCode` 均在诊断导出边界脱敏。

## 校园助手

### Agent v3

- `BridgeAgentConfig` 传入校区 `campus` 和学段 `academic`。`interactiveInput` 的 `question` 含问题、1 至 3 个选项与 `allowCustom`。`BridgeHistoryRow` 独立保存 `subtitle`、`badge`、日期、时段与剩余次数。
- `BridgeAgentSession.open` 和 `openSaved` 继承 `AccountFence`，绑定客户端、日程和个人记忆。`startTurn(input, limits)` 接受 `userMessage`（最多 4 张 JPEG/PNG，单张 4 MiB，合计 10 MiB）、`importNotice`（不可信资料）和 `commitDraft`（直接办理，不请求模型）。

| `BridgeAgentEvent.kind` | 宿主处理 |
|---|---|
| `toolStep` | 按 `turnId` 和 `stepId` 更新同一步骤，保留并行状态 |
| `progress`、`textDelta`、`textReset` | 更新进度、追加正文、撤回调用工具前的过渡文字（保留步骤、草稿与回执） |
| `card` | 展示 `read`（共用 `BridgeAiHistoryCard`）、`draft` 或 `receipt` |
| `reasoningDelta` | 单独追加思考片段（每轮最多 16,000 字符），不并入正文或历史 |
| `need` | 按 `BridgeAgentNeed` 暂停并用原 `BridgeAgentTicket` 回复 |
| `dataChanged` | 按 `scopes` 刷新日程、个人记忆或学校缓存变更序号 |
| `finished` | 读取可选 `usage` 与 `failure` |

- `BridgeAgentToolStep` 包含 `stepId: int`（Rust `i64`）、`title: String`、`summary: String?`、`state: ToolStepState` 和 `detail: String?`。确认、回执、草稿和重认证提示不随工具面板折叠。
- 票据包含 `turnId`、`ticketId` 和 `authGeneration`；`replyInteraction(ticket, reply)` 拒绝迟到回复。`BridgeAgentNeed.kind` 支持 `confirm`、`interactiveInput`、`appAction`、`reauth`。
- `cancelTurn(turnId)` 与 `supersedeTurn()` 均使旧票据失效并调用 `drainWrites()` 等待在途写入；退出或切号前先取消交互再等待写入。

### 正式聊天与权限

- 普通聊天与临时聊天均由 `AgentTurnRunner` 驱动 `BridgeAgentSession`；`BridgeAiTurn` 仅用于独立的模型探测、日程提取和课堂问答。
- 按账号保存服务即统一授权按需读取校园资料，删除即撤销；新建或更换地址须确认。所有外部写入均须确认，批量操作可一次确认清单。
- `AgentTurnRunner` 在启动、资料读取与交付、确认与提交三个边界核对账号和接收方配置。`BridgeAgentReceiptView` 与 `WriteLog` 一一对应（`declined` / `succeeded` / `failed` / `uncertain`），提交前先记为 `uncertain`。
- `read_recording` 实时与历史录播行通过 `RecordingPoint` 定位，历史行不恢复工具权限。

### 对话、模型服务与个人记忆

- `BridgeAiHistory.open(configDir, accountId)` 按本机账号别名打开明文 SQLite `ai/<accountId>.sqlite`（`user_version = 3`），支持 `list()`、`messages(id)`、`searchMessages(query)`（按字面子串忽略大小写匹配当前账号提问与回答）。
- 模型配置和 API 密钥按账号存入系统安全存储；更换地址不沿用旧 ID、密钥和授权。外部服务要求 HTTPS 和非空密钥，仅 `localhost`/`127.0.0.1` 允许 HTTP 或免密钥。
- `BridgeAiTurn.open` 支持 OpenAI Chat Completions、OpenAI Responses、Anthropic Messages 和 Gemini；`discover_models()` 自动按 URL 线索与标准鉴权顺序发现模型列表，`probe_auto(explicit_protocol)` 优先探测 OpenAI Responses（要求文本与工具调用同时通过）并检测流式、工具、视觉与思考能力；`BridgeAgentTurnInput.web_search` 支持单轮热切换联网搜索（默认开启）；出站守卫仅阻止当前服务的 `api_key` 泄漏进请求正文或模型列表。
- `PersonalMemories` 复用同账号 SQLite v3 历史库中的明文 `personal_memories(id, content, updated)` 表，经 `BridgeAiMemories.open(history)` 同步操作并受 `AccountFence` 保护；退出并清除本机数据时同一事务清空对话和记忆。

## 错误语义

<a id="3-错误合同"></a>

- Core 错误码、类别、重试标志和已解析路线经 Bridge 保留，定义见 [Core 错误类型](../../crates/ubaa_core/src/error/mod.rs)和 [Bridge API](../../crates/ubaa_flutter_bridge/src/api/)。未知 Core 码和 panic 统一归为安全的内部错误。
- `BridgeErrorCode::OutcomeUnknown` 对应 `outcome_unknown`，提示先核对并保留原操作编号，不重放提交。图书续借只展示固定拒绝提示。
- 无法由 L0a/L0b 自动恢复时广播 `AuthNeedsInteraction` 提示人工登录，同时保持离线可读页面可用。
