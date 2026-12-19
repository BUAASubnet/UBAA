# Flutter Bridge 合同

## 概念

Flutter 与 OHOS 宿主通过 FRB 2.13.0 的 typed 接口调用 Rust Core facade。Bridge 投影 Core 的结果、单向事件流与少量真实协议句柄，不自己实现学校协议。接口、类型及字段以 [Rust Bridge API](../../crates/ubaa_flutter_bridge/src/api/) 和[已生成的 Dart 绑定](../../packages/ubaa_bindings/lib/)为准。学校请求的依据见[协议对照](../protocol/README.md)。

## 不变量

- **版本协商（v150）。** Core 导出的版本（`BRIDGE_CONTRACT_VERSION = 150`）以 [`client.rs`](../../crates/ubaa_flutter_bridge/src/api/client.rs) 为准，Dart 支持的当前版本（`supportedBridgeContractVersion = 150`）定义在 [`contract_version.dart`](../../packages/ubaa_app/lib/src/bridge/contract_version.dart)，生产适配接入在 [`live_bridge_adapter.dart`](../../packages/ubaa_app/lib/src/bridge/live_bridge_adapter.dart)。桌面 GUI 通过 `BridgeDesktopAccounts` 解析目录、对账并读写账号、凭据、缓存密钥和助手设置。阻塞操作在 Rust 工作线程执行，材料锁内核对代次和待替换的助手原值。移动端和 OHOS 使用 `MobileAccountStateStore` 和 `BridgeSharedAccount.memory`。同一授权的副本共享撤销状态，不依赖文件锁。`account-state.v1` 记录归属、恢复许可、版本和待完成操作，旧索引只用于首次继承。SQLite 文件名和加密格式不变。`ihomeSetReaction` 必须传入读取诉求时的 `expectedRoute`。发送前路线变化时拒绝提交；回执路线、诉求或状态不符时，结果记为未知，只读核对，不重发。图形宿主在绑定共享账号前核对当前版本。版本不匹配时释放新建资源并停止初始化。原生库与 Dart 绑定按同一生成链交付，不能用放宽版本判断替代重新生成。Bridge 版本与缓存格式（SQLite v9）和 CLI 输出版本（v25）独立。
- **类型和隐私边界。** 宿主只使用 typed DTO 和不透明句柄，不重建路线、解析上游正文或取得 Cookie、会话、Token、签名。不把类型退化为任意 JSON；扫码、交互验证码、L0b 短期密码与主动导出的完整诊断仅从各自专用入口交付，不进入普通 DTO、日志和遥测。诊断的分享范围见[本地诊断手册](../runbooks/local-diagnostics.md)。
- **单槽客户端与启动快照。** 废除 `ClientPool` 与 `barrier.write()`；`BridgeClient` 仅持有 `Arc<RwLock<Option<Arc<UbaaClient>>>>`。登录前或安全存储受限时通过 `BridgeClient::open` / `open_with_app_service` 打开无库客户端；已登录账号通过同步入口 `BridgeClient::open_account` / `open_account_with_app_service`（或登录后 `activate_account`）接收 32 字节 `cache_key` 并立即清零，绑定 SQLite v9 与 `AgendaStore`，同步返回 `BridgeOpenAccountResult { client, snapshot: BridgeBootstrapSnapshot }`（含今日/本周课表、当前周次、首页待办投影及七类学校来源的缓存观测、个人资料、`mutation_seq` 、`agenda_change_fingerprint` 与 `account_epoch`），供应用层在切入主页前预填。今日课表只在指定日期命中记录时返回，携带日期、读取时间、完整度和课程列表。完整空列表表示当日无课。失效水位仅用于同步本地变化。
- **单向事件流与正向 L0b FFI。** 彻底移除反向 `DartFn` 回调。`BridgeClient::subscribe_events(StreamSink<BridgeEvent>)` 提供单一单向事件泵，推送 `ResourceUpdated`、`RequestL0bCredential { request_id }`、`AuthNeedsInteraction { reason }`、`SessionChanged` 与 `AccountInvalidated { reason }`。宿主响应 `RequestL0bCredential` 时调用同步正向 FFI `supply_l0b_credential(request_id, password)`（密码立刻移入 `Zeroizing<String>` 并在 SSO POST 后清零）或 `decline_l0b_credential(request_id)`；超时或失败广播 `AuthNeedsInteraction`，保持已缓存页面可读。
- **共享账号与读取恢复（v149）。** 显式登录通过 `beginLoginCandidate` 在内存中认证。核实身份后，异号切换须先确认清除原账号数据，再核对原版本。绑定新授权时才提交候选会话。`ubaa_runtime` 在绑定和交付时核对原账号版本。课表、考试、资料等可重复读取遇到已知路线的主会话过期或同号会话更新时，只有仍有恢复许可才可补跑一次。财务收入、iHome、健康云和云盘元数据等专用读取也使用这一规则。异身份、业务子系统认证失败、指定路线、下载和写入不进入这条补跑路径。L0b 取钥前先核对持久许可，平台读取后在原账号的材料事务内同步回填，其他进程同号重登也会使旧请求失效。
- **桌面命令。** v115 移除命令解析、执行、登录身份兑换和标准流交付接口。独立的 `ubaa-cli` 通过 `ubaa-command` 调用 Core。图形宿主继续通过 Bridge 使用共享账号、本机日程与安装级应用服务。
- **双进程水位与路由控制。** `BridgeClient::check_storage_watermark()` 读取 SQLite v9 `control.mutation_seq` 和日程变更指纹，供 GUI 前台切回时同步 CLI 写入；若账号已被清理或取代则触发 `AccountInvalidated`。路由配置入口（`set_default_route_policy` 等）已移除，仅保留 `on_network_changed(online)` 与诊断排障入口 `reset_network_routing()`。
- **杭州回读、异步诊断导出与扫描落盘。** 保留 `BridgeClient.hangzhouCgyyOrdersOnRoute` 供杭州场馆读取；`BridgeClient.exportRawDiagnostics` 异步执行以避免阻塞主隔离区；`cloudPrintScanToFile` 与 `cloudPrintScanPdfToFile` 直接写入调用方文件，避免大数组跨 FFI 复制。
- **SPOC 作业显式文件名与课堂 PPT 导出。** `BridgeClient.spocSubmitAssignment`（Rust 侧 [`spoc_submit_assignment`](../../crates/ubaa_flutter_bridge/src/api/write/spoc.rs)）显式接收 `action`、本地 `path`、原始 `name` 与传输句柄，使无扩展名缓存文件也能校验扩展名并直接上传；`prepareClassroomSlideExport` 与 `exportClassroomSlidesPdf` 仅对已返回的可信图片地址执行本地去重打包。
- **账号作用域、日程与 i 北航票据。** `accountScope` 与 `setCampusPreference` 返回 `BridgeAccountScope`；`BridgeAgendaContent` 保留可空 `course_key`/`course_name`；`i 北航` 原生加密票据由 Core 保管。
- **本机退出。** 宿主通过同步 `end_local_session` 清空并暂停原始诊断采集；`dispose` 释放客户端、停止事件泵并通知 Core 关闭控制。

<a id="2-生命周期与并发"></a>

- **生命周期和并发。** Core `UbaaClient` 全接口采用 `&self` 无锁共享 `TransportHub` 与 `AuthTree`，同域名/子系统由 `QuerySingleflight` 与 L2 `SubsystemGate` 协调，跨业务并行互不阻塞。`subscribe_events` 更换或 `dispose` 时通过原子标记取消旧事件泵。动态资源槽位取消或页面退出不污染全局客户端；释放句柄后后续调用统一返回 `ClientDisposed`。
- **首页投影与扫描。** 冷启动和在线首页共用 `BridgeAgendaEntry`。冷启动在一次 SQLite 读事务中加载七类来源，再应用同账号日程覆盖并复查账号代次。缓存签到只显示状态。投影同时携带原始观测时间、完整度和本地日程覆盖错误。已有日程库读取失败时，首帧暂不展示可能已隐藏的事项。SPOC 扫描返回本次完整度与当前持久化学期。课表导入通过 `ScheduleImportProgress` 推送已读周数与总周数，调用成功表示完整学期已保存。
- **读取观测。** 阳光打卡保留同周期内未观测字段的已知次数，明确的 0 优先。研讨室、座位预约和博雅分页携带完整度，冷读评教保留失败范围。本科成绩携带完整度，基线按账号、学段和学期隔离，旧基线仍可读取。

<a id="6-写-intent"></a>

- **直接写入与协议句柄。** 废除 14 项业务的两阶段 `WriteIntent` / `PendingWrite` / `WriteReadback` / `OutcomeUnknown` 包装；[Bridge 写入 API](../../crates/ubaa_flutter_bridge/src/api/write/) 直接投影 Core [`CommandExecutor`](../../crates/ubaa_core/src/facade/command_executor.rs) 的领域写入口（`bykc_select_course`、`bykc_deselect_course`、`bykc_sign_course`、`libbook_reserve`、`libbook_cancel_booking`、`library_loan_renew`、`ygdk_submit`、`cgyy_submit_reservation`、`cgyy_cancel_order`、`hangzhou_cgyy_submit_reservation`、`hangzhou_cgyy_cancel_order`、`evaluation_submit_courses`、`spoc_submit_assignment`、`ihome_set_reaction`、`cloud_print_upload`、`cloud_print_delete` 及 `bhpan` 直接写）。写操作消费 Core 在线读取签发的 typed action 与目标，并在 UI 确认及防重入后直接执行。仅对 4 个真实协议特例保留不阻塞全局读的最小句柄：
  - **iClass 扫码签到**：`prepareSigninScan` 返回一次性签名句柄 `BridgeSigninScanPreparation`，扫码后由 `commitSigninScan` 消费并在结束时 `cancel` 释放材料；`decodeQrImage` / `parseSigninScanQr` 在本地解码与解析。
  - **杭州预约验证码**：`hangzhou_cgyy_captcha` 返回滑块图片与本地挑战标识，提交预约时在 Core 校验消费。
  - **教学评教**：完整问卷保留在 Core，按课程逐项或批量提交并返回四态结果。
  - **日程云盘同步**：`agenda_sync_run` 与 `agendaSyncPhase` 维护远端对账与阶段查询。
- **发后不重试与写后失效。** 每项非幂等 POST 经 `retry::never()` 发送通道至多发送一次；发送前遇 `401` 或零字节/69 字节校园网拦截由 `CommandExecutor` 在命令入口级完成单飞重认或切 WebVPN，进入 POST 后严禁跨路线或重发，无专用核对流程时，超时或网络错误直接返回 `Timeout` / `NetworkError`。写入成功后由 Core 立即调用 `repo.invalidate` 推进 `control.mutation_seq` 与 `scope_watermarks`，并触发相关 `ResourceUpdated` 静默刷新。
- **SPOC 文件作业核对。** 最终提交可能已发出且无明确拒绝时，Core [原路只读核对一次](../protocol/parity/write-actions.md#2026-12-12-spoc-文件作业提交核对)。无法确认时返回 `OutcomeUnknown`，失效作业列表与目标详情并发送 `ResourceNeedsRefresh`，本机失效成功时携带 `mutation_seq`。宿主只读刷新，不重发提交。
- **评教核对事件。** 评教有已提交项、结果未知项，或已发送提交后批次返回错误时，Core 发送一次 `ResourceNeedsRefresh`。宿主撤下旧写权限并只读刷新列表。事件在本机失效成功时携带 `mutation_seq`。

- **财务收入。** `BridgeFinanceIncome` 通过 `department`、`projectCode` 和 `projectName` 提供可空的部门名称、项目编号和项目名称。在线结果和离线快照使用同一种投影。v125 的 `BridgeFinanceResult.savedForOffline` 仅在本次快照成功写入时为真。保存出错时 `saveError` 返回 `BridgeCacheFailure`，在线收入仍可展示。未写入且没有保存错误时，宿主也不能声称已保存。
- **宿主遥测。** Dart 崩溃只上报净化后的异常类型和可选仓库内栈帧。功能打开使用已支持的功能标识，当前借阅映射为 `library_loans`。健康云仅接受无路线的打开计数。Core 按共享隐私同意与遥测开关控制入队。

## 校园助手

### 快照计算（v150）

[快照接口](../../crates/ubaa_flutter_bridge/src/api/ai/agent/snapshot.rs) 只计算传入的事实，不打开会话或发起学校请求。`reviewAgentAgenda` 返回匹配的本机标识和冲突，`selectBoya` 返回可选课程在原集合中的位置和重复标记，`summarizeGrades` 汇总本科成绩，`matchingOrder` 只返回唯一匹配的订单号。

查询教室时，宿主按校区返回 `BridgeRoomAvailability`，工具根据节次和查询窗口生成空闲时段。`BridgeOrderCheck` 携带原目标、实际订单、路线和状态证据，提交和后续只读核对使用相同的回执规则。成绩查询传递课程类型和研究生统计范围，模型只收到筛选后的结果。

### Agent v2（v147）

v147 移除资料类别、单轮授权及其历史标记、切换服务的授权接口和只读信息卡。宿主在聊天前核对统一授权，通过 `BridgeAgentConfig.memoryEnabled` 控制记忆工具，通过 `BridgeAgentEventKind.toolStep` 接收工具步骤。

`BridgeAgentSession.open` 接收共享账号、`BridgeAgentConfig` 和可选历史，`openSaved` 使用已绑定的历史轮次。`startTurn(prompt, limits)` 按 `BridgeAgentLimits` 限制轮数、工具数和模型请求数。`checkOperation(tool, operation)` 只读核对已有操作。两个入口都返回 `BridgeAgentEvent` 流，按 `turnId` 区分轮次。

| `BridgeAgentEvent.kind` | 宿主处理 |
|---|---|
| `toolStep` | 读取 `BridgeAgentEvent.toolStep`，按 `turnId` 和 `stepId` 更新同一步骤，保留并行调用的独立状态 |
| `progress`、`textDelta`、`textReset` | 更新进度、追加 `text`、撤回本次响应在调用工具前显示的文字。重置正文保留步骤、草稿和回执 |
| `card` | 按 `BridgeAgentCard.kind` 在主时间线展示 `draft` 或 `receipt` |
| `need` | 按 `BridgeAgentNeed` 暂停对应步骤，使用原 `BridgeAgentTicket` 回复 |
| `finished` | 读取可选的 `usage` 和 `failure`。用量包含轮数、工具数、请求数和可用的 Token 计数 |

`BridgeAgentToolStep` 包含 `stepId: BigInt`、`title: String`、`summary: String?`、`state: BridgeAgentToolStepState` 和 `detail: String?`。`running` 表示执行中，`done` 和 `failed` 表示步骤结束。面板默认收起，可展开查看中文动作、范围和简要结果或错误。步骤状态不能代替业务回执。确认、回执、草稿和重认证提示不随面板折叠。

票据包含 `turnId`、`ticketId` 和 `authGeneration`。`replyInteraction(ticket, reply)` 返回是否接受本次回复。`BridgeAgentReply` 按请求类型填写对应字段，迟到的回复不能恢复失效操作。

| `BridgeAgentNeed.kind` | 回复与交接 |
|---|---|
| `confirm` | 展示 `confirmations` 中每项的目标、冲突和后果，`confirm` 返回 `approved` |
| `hostInput` | `hostInput` 可返回不透明的 `hostResourceToken`，原生资源留在宿主 |
| `hostCall` | `BridgeAgentHostCall` 的 `read`、`prepare`、`submit` 分别对应 `read`、`prepared`、`submitted`，返回业务数据、准备结果或 `BridgeWriteOutcome`。失败用 `BridgeAgentHostError` 表示 |
| `reauth` | 用 `handoffReauth` 交接原票据、同账号的新共享绑定和认证代次 |

`cancelTurn(turnId)` 取消指定轮次，`supersedeTurn()` 用新问题打断等待。两者都使旧票据失效。`AgentHostResourceStore` 随轮次释放，提交只消费一次准备资源。

`BridgeAcademicRequest`、`BridgeCampusInfoRequest` 和 `BridgeFilesRequest` 分别读取教学、校园和文件资料。对应的 `BridgeAcademicPage`、`BridgeCampusInfoPage` 和 `BridgeFilesPage` 传递业务字段。Rust 分别生成脱敏模型数据、工具步骤和本机引用。成绩统计区分课程学分合计与计入绩点的学分。`BridgeAcademicTarget` 和 `BridgeFileEntry` 的定位信息只保存在本机。`BridgeExerciseRequest` 与 `BridgeAppRequest` 分别处理打卡和应用操作。`BridgeActionPrepared` 绑定确认内容、路线和一次性 `hostResourceToken`，照片、扫码和文件选择留在宿主。

`BridgeCampusRequest` 支持查询借阅、空教室、京杭场馆、图书馆座位和已有预约。每笔准备结果通过 `hostResourceToken` 绑定独立表单。批量续借只确认一次，逐本提交并用 `renewalBaseline` 和原路线的借阅列表核对。遇到未知结果时，后续图书标记为未发送，跨轮用 `checkOperation` 只读复查。每笔已核实操作都有独立的 `rcpt_*` 引用。预约提醒按场次起止时间计算，续借提醒按新应还日北京时间 09:00 加上指定偏移量计算。

`BridgeAgentConfig.campus` 取账号生效校区。时间轴通过 `BridgeTimelineQuery` 查询课表、考试、个人日程和适用的预约，作业沿用独立读取接口。日期包含首尾两天。空档和草稿共用时间轴，`BridgeAgentDraftItem.conflicts` 列出逐项冲突。批量创建逐项准备，合并为一次清单确认，再逐项消费提交票据。遇到未知结果时停止提交剩余项。

`BridgeAgentConfig.memoryEnabled` 是必填布尔值。宿主传入 `id != null && memorySnapshot.enabled`，仅在普通对话开启个人记忆时注册 `recall_memory` 和 `manage_memory`。`BridgeMemoryChange` 通过 `preparedMemory` 绑定待确认内容，宿主提交后从当前账号的加密记忆中核对结果。

### 正式聊天与权限

普通聊天与临时聊天都由 `AgentTurnRunner` 驱动 `BridgeAgentSession`。`BridgeAiTurn` 用于独立的模型探测、日程提取和课堂问答。等待用户响应时发送新消息，宿主先调用 `supersedeTurn`，保留已交付的回执。旧票据不能回复新一轮请求。

按账号保存服务即统一授权按需读取校园资料，删除服务即撤销。新建或更换地址时须确认，旧配置首次用于聊天前补充确认一次。跨轮引用对象时核实原对象。所有写入都须确认，批量操作可一次确认清单。

`AgentTurnRunner` 按 `turnId` 过滤事件，在启动、资料读取与交付、确认与提交三个边界核对账号和接收方配置。高频进度与正文事件不重读安全存储。

`BridgeAgentReceiptView` 按 `operation`、`tool`、`target` 和 `state` 表示每一项操作。准备后可拒绝或不发送；提交前先记 `possiblySent`，随后区分 `verified`、`pendingApproval`、`rejected` 和 `unknown`。账本向模型提供操作序号、工具、状态和已核实的短引用。拒绝原因、核对提示和订单号留在本机。核对 `unknown`、`rejected` 或 `pendingApproval` 时按 `operation` 和 `tool` 查账本，只读核实原对象，不调用模型或提交写入。

日程草稿用 `draftRef` 和 `itemRef` 标识。调整时重新展示条目和冲突，勾选后将条目引用交给 `manage_agenda`。写入前展示实际目标、冲突和后果。文件、扫码和预约表单由宿主收集，确认时核对原目标和路线。

`BridgeCgyyOrder.state` 与 `BridgeCachedCgyyOrder.state` 直接投影 Core 的北京研讨室订单结论。取消资格、已取消证明和实际时段仍分别核实。杭州场馆使用原有独立协议。

### 对话与模型服务

`BridgeAiHistory.open(configDir, accountId)` 按本机账号别名打开 `ai/<accountId>.sqlite`。标题和消息以明文保存，由系统文件权限保护，不使用专用密钥。`list()` 返回本账号的全部对话，`BridgeAiSummary.service` 记录关联的服务 ID，不限制续聊接收方。同步导入时该字段为空字符串。`messages(id)` 返回同一快照中的完整问答和版本号。读取、重命名、删除和清空都不依赖模型配置。App 在操作前和交付结果前用 `AiProfileStore.validateOwner()` 核对账号及代次。

v118 新增 `searchMessages(query)`。用户提交搜索后，SQLite 仅在当前账号的提问和回答中执行一次查询，按字面子串匹配，忽略大小写，返回去重后的会话 ID。标题筛选沿用已加载列表。搜索不读取个人记忆，也不请求模型。

`create(service, title)` 只预建内存草稿。`beginAgent` 仍传入当前 `service`，绑定账号、对话和历史修订号。`BridgeAgentSession.openSaved` 接收 `scope`、`config` 和 `saved`，核对账号、对话 ID 和历史版本，不再传入 `service`。同账号切换已授权服务或续聊导入的对话时直接读取相关问答，新会话不继承旧 `RefStore` 或挂起票据。临时对话用 `open`，离开时释放内存上下文。

`BridgeAgentHistoryTurn.finish` 接收 `prompt`、`answer`、`calls` 和 `outcomes`，按修订号核对并发修改，将问答和本机逐项状态分开保存，同时更新关联服务 ID。历史卡片不能直接发起写入，已有日程关联可用 `recheck` 复查原事项。

模型配置和 API 密钥按账号保存在系统安全存储中。新服务使用随机 ID，更换地址不沿用旧 ID、密钥和授权。删除、改地址或切换服务都不删除历史。退出并清除本机数据时删除当前账号的配置、密钥、含个人记忆的历史库及附属文件。

`AiProfileStore.loadBound()` 在同一次安全存储操作中读取配置并为本轮签发共享账号绑定。创建会话时通过 `BridgeSharedAccount` 将固定代次交给 Rust。其他进程退出或切换账号后，旧任务不能改绑新账号。对话和通知提取都传入界面展示的 `expectedProfile`。App 在读取密钥时核对当前服务的 ID、名称、地址和模型等配置，不一致时终止操作。

`AiTurnTools.onTask` 接收 `AiToolStep`、交互请求、正文重置和逐项回执等事件。`onCard` 交付可交互的日程草稿。`onEvent` 反映宿主执行进度；只有实际回执能证明操作结果。

`BridgeAiTurn.open` 的可选 `options` 指定模型方言和当前连接已验证的普通请求模式。`BridgeAiTurn.listModels` 不要求预填模型名。列表与连接检测均由用户主动发起，错误只交付 `BridgeAiProviderIssue` 分类和固定提示。

`BridgeAiTurn.probe()` 用合成问题检测文本回答和流式输出，用本机算术工具 `sample_sum` 检测工具调用，不读取对话、记忆或校园数据。流式请求不兼容时另测普通文本。`BridgeAiCapabilities` 分别返回 `streaming`、`tools` 和对应的 `streamFailure`、`toolFailure`。`nonStreaming` 表示实际使用普通请求，单段输出不能据此判定降级。未探测的 `structuredOutput` 留空。没有可见回答时返回错误。

宿主在发送提问或生成标题前调用 `bridgeAiSensitiveInput(text: …)` 检查完整输入，打开模型服务前还在本机比对本账号已保存的服务密钥。Rust 在调用模型前检查输入，发现疑似凭据时返回 `BridgeAiFailure.sensitiveInput`。发送前还检查最终消息，包括工具返回的内容。输入检查和普通历史写入共用同一套凭据识别规则，覆盖夹在正文中的同步恢复码。

外部服务要求 HTTPS 和非空密钥。仅 `localhost` 和 `127.0.0.1` 允许 HTTP 或免密钥。启用 `ux-sim` 的模拟库只连接指定端口的 `127.0.0.1` 模拟服务。

模型服务与学校会话使用独立客户端。普通对话错误只返回稳定的 `BridgeAiFailure` 分类。宿主不向日志、统计或界面传递原始服务错误、密钥和认证头。

### 课堂问答

回放页独立确认课堂问答的发送范围，通过 `RecordingStudyService` 调用 `BridgeAiTurn.askRecording`。`BridgeRecordingRequest` 限定当前账号和教师路回放，使用已加载的逐字稿、章节、问答和摘要。v122 支持通过 `recognizeRecordingSlide` 识别用户选定的一页 PNG，外发图片须逐页确认。两项入口不依赖聊天授权。`BridgeRecordingRequest.slide` 只包含页码、起始毫秒和提取的文字。`history` 只含当前回放面板最近三组问答，关闭面板即丢弃。可用本人先前问题的原词继续检索。每次请求单独建立内存索引，模型只能检索本节片段一次，回答须重新引用本次证据。问题、复习主题或用户自述的疑点和命中片段可发送给服务，不提供播放地址和回放标识。`BridgeRecordingReply` 只返回引用编号通过核对的回答和本机证据。跳转位置取自资料的毫秒时间戳，不解析模型文本。课堂问答不加载普通对话、个人记忆或日程工具。

### 校园资料与本机操作

`get_campus_info` 的 `campus_guide` 和 `app_status` 分别查询校园指南和应用状态。宿主启用 `appActions` 后，`run_app_action` 可请求打开页面、修改允许的设置、导出 ICS 或打开直播与回放。操作前须展示目标和后果并确认。

### 个人记忆

`AiService.memories` 提供本机管理接口，不依赖模型配置。`AccountAssistant.withMemories` 只在回调期间借出 `BridgeAiMemories`。`AiProfileStore.withMemoryKey` 在同一材料锁内核对账号、签发共享代次并读取账号缓存密钥。释放材料锁后，App 调用 `BridgeAiMemories.open(history, scope, accountKey)`。Dart 和 Rust 用完后都清零临时密钥。打开普通历史、临时对话和从通知提取日程不需要这个句柄。

`PersonalMemories::open` 在本账号的历史库内建独立的记忆表。从已有缓存密钥按账号别名和用途派生记忆密钥，用 AES-256-GCM 加密类别、主题、来源和正文。开关、记录 ID 和更新时间不加密。密钥不匹配时拒绝打开，不重建或清除已有数据。打开和每次本机操作都通过 `SharedAccountGuard` 核对代次。`BridgeAiMemories::access` 只接受同步的本机操作，不能跨网络等待持有许可。

v118 为 `BridgeAiMemory` 和 `save` 增加可选的 `BridgeAiMemoryStudy`。目标可设置校园日期 `dueDate`（YYYY-MM-DD）、`progress`（0–100）、`status`（进行中、已暂停、已完成）和 `followUp`。学习经历以 `topic` 为知识点，另存课程名 `course`、学期 `term` 和收藏标记 `favorite`。`PersonalMemory.study` 随原有加密标签读写。旧标签缺少该字段时读取为 `None`，无需迁移。`study` 还包含选座偏好 `seating`、本机排期时段 `studyWindow` 和薄弱点标记 `difficulty`。撤销编辑和恢复删除时一并还原。模型检索结果包含短引用、类别、主题和正文。

`snapshot()` 供本机管理页读取开关和记录，普通对话据此决定是否启用记忆工具。`setEnabled` 控制保存和检索，默认关闭。`save` 仅用于用户主动保存，来源为 `ExplicitRequest`，传入 ID 时更新原记录。关闭后仍可查看、`delete` 或 `clear`。清空记忆保留开关和对话。清空对话不清除个人记忆。

普通对话可以检索多条匹配记录。保存、修改和删除前在本机展示具体记录并确认。临时对话不注册记忆工具。

### 助手加密同步

`AiService.sync` 只供账号设置页调用。用户同意后，`BridgeAiSync.open` 使用本账号的记忆句柄、共享账号代次、本机别名和已核实的登录名。`verify` 通过现有主客户端直连个人北航云盘，只读核对身份及已有快照。恢复码必须能认证云端快照。宿主将核实过的独立密钥写入系统安全存储 `ai-sync.v1.<accountId>` 并读回成功后，才调用 `enable`。停用和退出使旧操作失效。账号清理与中断重置一并删除该密钥。

`run` 仅由用户手动发起，复用[北航云盘的完整分页、指定版本读取和不可变发布](../protocol/parity/bhpan.md)。`UBAA/ai_snapshots` 中每份快照在本机使用 AES-256-GCM 加密，密钥按账号派生，文件名参与认证。同步合并普通问答、已保存的记忆和版本信息。本机卡片摘要与事项关联不上传，合并时保留本机仍匹配的记录。加密快照中的记忆可包含 `study`，旧快照缺少该字段时按空值读取。导入前按类别校验学习信息，再用目标设备的记忆密钥重新加密，来源标为 `Synced`，不导入本机授权。并发修改保留副本，删除记录优先。新快照读回一致后才回收已合并的旧版本，按发布设备保留最新快照。

`AccountAssistant.clearLocalData()` 取消助手当前请求，通过 `withMemories((handle) => handle.clearLocalData())` 调用 `BridgeAiMemories.clearLocalData()`。该调用不需要同步密钥或网络，在同一事务中先停用同步、撤销在途作业并解除版本关联，再关闭记忆、删除本机记忆和对话。保留未决写入的核对标记。App 随后单独清空模型配置，保留独立同步密钥。普通的 `clear()` 用于用户主动删除对话或记忆，下次同步传播删除，不可用于本机清理。

`run(clearConfirmed: true)` 逐份核实快照，清除本机对话和个人记忆，保留模型配置和密钥，发布删除记录并将原快照移入回收站。云盘失败时本机可能已清除。明确拒绝会解除本次提交标记。结果未知时 `checkPending` 只读核对，用户人工核实后可用 `dismissPending` 解除对应标记。两者均不重放写入。

## 错误语义

<a id="3-错误合同"></a>

- Core 错误码、类别、重试标志和已解析路线经 Bridge 保留，定义以 [Core 错误类型](../../crates/ubaa_core/src/error/mod.rs) 和 [Bridge 类型与映射](../../crates/ubaa_flutter_bridge/src/api/) 为准。宿主按稳定码选文案，不用原始正文，也不把解析失败归为协议变化或自行推导可重试性。未知 Core 码和普通 panic 归为安全的内部错误。
- `BridgeErrorCode::OutcomeUnknown` 对应 `outcome_unknown`。宿主提示先核对，保留原操作编号，不重放提交。正常返回的业务拒绝、写入异常和成功后的刷新错误分别处理。`BridgeSigninActionResult.resolvedRoute` 来自本次扫码提交的 `resolution.mode`，不使用课表缓存或默认路线。
- 图书续借只展示应用为已知拒绝原因定义的固定提示。诊断只保留固定原因标记。
- 会话无法由 L0a/L0b 自动恢复时，通过 `AuthNeedsInteraction` 通知宿主提示人工登录，同时保持离线可读页面可用；网络、超时与业务不可用按返回标记呈现，不将普通写超时包装为全局阻断横幅。
