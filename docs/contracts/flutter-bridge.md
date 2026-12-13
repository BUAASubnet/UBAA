# Flutter Bridge 合同

## 概念

Flutter 与 OHOS 宿主通过 FRB 2.13.0 的 typed 接口调用 Rust Core facade。Bridge 投影 Core 的结果、单向事件流与少量真实协议句柄，不自己实现学校协议。接口、类型及字段以 [Rust Bridge API](../../crates/ubaa_flutter_bridge/src/api/) 和[已生成的 Dart 绑定](../../packages/ubaa_bindings/lib/)为准。学校请求的依据见[协议对照](../protocol/README.md)。

## 不变量

- **版本协商（v136）。** Core 导出的版本（`BRIDGE_CONTRACT_VERSION = 136`）以 [`client.rs`](../../crates/ubaa_flutter_bridge/src/api/client.rs) 为准，Dart 支持的当前版本（`supportedBridgeContractVersion = 136`）定义在 [`contract_version.dart`](../../packages/ubaa_app/lib/src/bridge/contract_version.dart)，生产适配接入在 [`live_bridge_adapter.dart`](../../packages/ubaa_app/lib/src/bridge/live_bridge_adapter.dart)。`ihomeSetReaction` 必须传入读取诉求时的 `expectedRoute`。发送前路线变化时拒绝提交；回执路线、诉求或状态不符时，结果记为未知，只读核对，不重发。图形宿主在绑定共享账号前核对当前版本。版本不匹配时释放新建资源并停止初始化。原生库与 Dart 绑定按同一生成链交付，不能用放宽版本判断替代重新生成。Bridge 版本与缓存格式（SQLite v9）和 CLI 输出版本（v25）独立。
- **类型和隐私边界。** 宿主只使用 typed DTO 和不透明句柄，不重建路线、解析上游正文或取得 Cookie、会话、Token、签名。不把类型退化为任意 JSON；扫码、交互验证码、L0b 短期密码与主动导出的完整诊断仅从各自专用入口交付，不进入普通 DTO、日志和遥测。诊断的分享范围见[本地诊断手册](../runbooks/local-diagnostics.md)。
- **单槽客户端与启动快照。** 废除 `ClientPool` 与 `barrier.write()`；`BridgeClient` 仅持有 `Arc<RwLock<Option<Arc<UbaaClient>>>>`。登录前或安全存储受限时通过 `BridgeClient::open` / `open_with_app_service` 打开无库客户端；已登录账号通过同步入口 `BridgeClient::open_account` / `open_account_with_app_service`（或登录后 `activate_account`）接收 32 字节 `cache_key` 并立即清零，绑定 SQLite v9 与 `AgendaStore`，同步返回 `BridgeOpenAccountResult { client, snapshot: BridgeBootstrapSnapshot }`（含今日/本周课表、当前周次、首页待办投影及七类学校来源的缓存观测、个人资料、`mutation_seq` 、`agenda_change_fingerprint` 与 `account_epoch`），供应用层在切入主页前预填。今日课表只在指定日期命中记录时返回，携带日期、读取时间、完整度和课程列表。完整空列表表示当日无课。失效水位仅用于同步本地变化。
- **单向事件流与正向 L0b FFI。** 彻底移除反向 `DartFn` 回调。`BridgeClient::subscribe_events(StreamSink<BridgeEvent>)` 提供单一单向事件泵，推送 `ResourceUpdated`、`RequestL0bCredential { request_id }`、`AuthNeedsInteraction { reason }`、`SessionChanged` 与 `AccountInvalidated { reason }`。宿主响应 `RequestL0bCredential` 时调用同步正向 FFI `supply_l0b_credential(request_id, password)`（密码立刻移入 `Zeroizing<String>` 并在 SSO POST 后清零）或 `decline_l0b_credential(request_id)`；超时或失败广播 `AuthNeedsInteraction`，保持已缓存页面可读。
- **共享账号与读取恢复（v125）。** `ubaa_runtime` 在绑定和交付时核对原账号代次。课表、考试、资料等可重复读取遇到已知路线的主会话过期或同号会话更新时，只有仍有恢复许可才可补跑一次。财务收入、iHome、健康云和云盘元数据等专用读取也使用这一规则。异身份、业务子系统认证失败、指定路线、下载和写入不进入这条补跑路径。L0b 取钥前先核对持久许可，平台读取后在原账号的材料事务内同步回填，其他进程同号重登也会使旧请求失效。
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

### 校园组合任务（v136）

`BridgeCgyyOrder.state` 与 `BridgeCachedCgyyOrder.state` 直接投影 Core 的北京研讨室订单结论。取消资格、已取消证明和实际时段仍分别核实。杭州场馆使用原有独立协议。

学校日历刷新明确要求认证时，用当前票转入登录。提交前按新代次重新查询，提交后只核对原单。换代后不沿用旧历史写入权，`historySaved=false` 提醒用户保留当场结果。选择“仅本次”后，普通历史与临时续聊只记非敏感摘要。“始终允许”在宿主保存当前接收方许可后用 `permissionSaved` 恢复，后续步骤仍复核许可。

每轮只有一个 `BridgeAiTurn`。普通聊天和只读提问直接启动同一个 Agent。模型在已装载的工具中选择查询与提议，程序核实账号、授权、对象与结果。失败或取消不改用其他入口。

`startTask(conversation, prompt, readOnly, access)` 复用当前普通或临时会话。`resumeTask(ticket, reply, access)` 只接受当前任务和暂停序号的类型化回复。`BridgeTaskEvent` 分别交付进度、来源卡、交互请求、逐项回执、用量和终态。`need` 结束当前流段并释放锁，`finished` 才表示整轮结束。选择参数、允许资料访问、确认操作和完成身份验证分别回复。宿主按当前账号、登录代次、服务配置和授权复查每次交接。

`BridgeTaskAccess.categories` 按查询所需的实际来源授权。课表与考试用 `calendar`，借阅和场地分别用 `loans` 和 `venues`，忙闲同时需要 `calendar`、`agenda`、`venues`。`requiredCategories` 只列需要重新核实的持久授权。仅本次许可随任务结束而失效。“始终允许”只保存选中的类别，当前步骤仍按原票据恢复。

只有当前入口允许办理学校业务，且用户为通过验证的主模型配置单独开启了单本自动续借，App 才将 `BridgeTaskAccess.automatic` 设为 `true`。Rust 复核本人委托、首次声明、目标唯一性、上下文来源和业务条件。`BridgeTaskNeed.automatic` 仅在本次确实免确认提交时为真。预约和后续事项分别确认，原有单笔办理和校园摘要授权不替代新权限。

`query_agenda` 按日期范围查询未完成作业、个人日程、课表、考试、时间冲突和自习空档，模型只接收对应的精简投影。`query_classrooms` 按空闲课时累计，不把课间算作连续可用时间。未指定校区时在本轮选择。

`suggest_study_plan` 根据本机课表、考试、作业和占用排期。全科覆盖与下一场考试期限是两个独立条件。`propose_study_selection` 消费当前对话保存的原计划，`propose_schedule` 修改本机日程或完成标记。`runTaskPlan` 只执行暂停票据中的提议。App 展示本机目标、时间和冲突，批量排期一次确认，逐项重新核对空档。部分可行的排期不能按完整计划直接写入。普通会话按开关通过 `bindStudyLabels` 借用本机学习标签。选座偏好仅参与本机排序，不提供提交资格。

模型按需要决定是否继续。纯查询可用 `show` 直接交付。提议或本机工具声明 `observe` 时，先展示真实结果，再把同一次调用的结构化回复交回 Rig。`sharingSummary` 表示本次要将资料卡的读取状态和本页条数交给模型，必须另获一次性许可。`recordResults` 按请求顺序返回，不含正文和对象标识。排期返回可行性和时段数量。拒绝、取消或结果未知时停止，部分失败后只允许继续查询或解释。

续借和预约先核实，再按需要交还本轮短引用、实际应还日或订单时段。模型可用 `propose_agenda_change` 的 `source` 引用同轮回执。程序从该回执确定基准时间和偏移，单独请本人确认。写入后不再使用旧候选和查询缓存。

`query_app` 只查询应用帮助和本机状态，`propose_app` 才能提议导航、设置、导出或播放。宿主核实平台能力、实际目标和用户确认，仅交还执行状态。普通会话的 `remember`、`forget_memory` 和 `recall_memory` 分别确认保存内容、待删记录或本次接收方。引用前重新核实开关和原记录，只发送本人同意的单条正文。引用结果按外部资料处理，取消免确认资格，历史不保留这轮明细。临时会话不装载记忆工具。

`query_records` 按资料主题申请许可，卡片、表单和业务编号只在本机使用。引用上一轮卡片查详情时需按实际主题取得本轮许可。`propose_course`、`propose_booking`、`propose_ihome`、`propose_course_file`、`propose_drive` 和 `propose_print` 交付筛选条件。宿主在每次处理前以 `taskCurrent` 检查暂停票据和当前身份。选择与确认由本人在对话中完成。`localStatus` 区分已展示、已完成、已转交、部分完成及待核对等状态，`message` 仅用于模型回答。

北京研讨室的 `levels` 按校区、场馆、场地、空间顺序保留各级名称。排除条件按实际名称核对，显示时才合并。明确要求唯一候选或自动续借时重新核对唯一性，逐笔确认后仅复查本人选择的对象及其依赖。

`bindTaskCalendar` 只绑定当前客户端、同账号日程、缓存和教学周。`readTaskCalendar` 仅执行当前票内的日历查询。Rust 按考试学期读取整学期考试，按日程来源覆盖计算忙闲。宿主可并行读取借阅和北京研讨室，保留完整性、实际路线和原对象。Bridge 按查询号合并，模型只接收必要字段和本轮短引用。缺页、过期、不可用或受限都不能当作没有记录。

`review` 使用正式表单，重读原对象与依赖，调用 `preflightLibraryLoanRenew` 或 `preflightCgyyReservation` 复核资格。只有 `submit` 授予一次执行许可，宿主经原业务服务提交。`libraryLoanRenewIfRouteMatches` 和 `cgyySubmitReservationIfRouteMatches` 把原路线交给 Core，在发送前核对。可能已发送时只核对，不重放。`libraryLoansOnRoute` 固定 Direct，续借必须按原借阅基线核实。`cgyyOrderDetailOnRoute` 只查本次收据中的正数订单号。京杭列表和北京详情均核对固定路线。无编号时只展示原路线列表供核对。订单明确成立且实际时段仍符合委托后，才能按实际时间继续办理已受托的事项。创建事项失败不改变预约结果。

`cancel()` 停止新步骤。仅任务主动要求的同号原地重认证可由账号服务交接到新句柄，`handoffTask` 保留预算和执行事实，作废旧授权、引用和历史轮次。已可能发出的动作只能按原路线核对。切号、退出后重登、换服务或撤权均终止旧任务。

`messages(id)` 在同一修订下返回问答，只有助手消息附带 `BridgeAiHistoryCard`。`BridgeAiHistoryCardKey` 按修订、从零开始的轮次和卡片序号定位。`recheckHistoryItem` 按账号和原事项版本复查。历史保存失败不覆盖业务结果。临时对话仅使用原页面内存，独立办理不读写聊天历史。

刷新时新建独立的 `BridgeAiTurn`。`historyCardQuery` 只恢复条件。借阅和场地由 `TaskBusiness.refreshHistory` 读取。日历先 `bindTaskCalendar`，再调用 `refreshHistoryCalendar(conversation, access, key)`，同一绑定只消费一次。交付前复核账号、接收方、资料权限和对话修订。返回的 `BridgeTaskCard` 保留来源和覆盖状态，日历的 `fetchedAtMs` 取来源中最早的核实时间，没有可用时间时留空。刷新不调用模型，不恢复短引用、表单或提交许可。

### 业务和文件办理

v122 允许原聊天入口通过 `propose_task` 提议一项 `BridgeAiBusiness`。快捷入口仍用 `bindBusiness(prompt)` 识别业务，独立输入不附带历史或其他工具。两条路径都要调用 `verifyBusiness(prompt, proposed)`。从历史重新提问、导入通知或选择复习时段不签发业务提议。

普通对话同时开放资料查询和业务办理时，博雅可选课程查询、推荐和选课共用 `propose_task` 的 `boya` 范围。查询和推荐不带 `enrollment`，独立核对后只展示本机卡片。实际选课要求首轮 `enrollment` 和独立核对分别摘录本轮本人完整委托分句 `instruction` 和其中肯定的选课动作 `action`，两轮的目标字段、限定条件和代选范围必须一致。代选还须有本轮委托挑选的原话。`reading.limits` 中每项限制都要给出原文和可执行的参数。查询已有日程冲突无法排除用户指定的某一天，这类限制若不能用现有参数表达就不提交。`verifyBusiness` 只消费一次同轮核对结果，不重复请求模型。只读工具不能转入办理。

核对只发送本轮用户原话，不附带普通对话的回复、工具结果、历史、个人记忆或提议。只有本人明确要求办理，且核对的操作与提议相同、目标和限制均能从原话确定，才返回 `BridgeAiBusinessDecision`。查询、建议、引用或互相冲突的任务不执行。候选、表单、位置、照片、验证码、扫码结果和回执不回传模型。独立办理入口不保存问答。

普通对话的业务提议绑定发起任务的会话、账号代次和接收方授权版本。`BridgeAiTurn.businessCurrent` 在宿主交付前检查这些条件。`recordBusiness` 只消费一次本轮提议，使用经过凭据检查的原始提问和宿主报告的 `BridgeAiBusinessStatus` 生成一对问答。摘要只说明完成、拒绝、失败、结果未知、取消、未执行或本机接力，不包含业务回执正文、编号、位置、表单、候选、附件或工具输出。模型回答不能充当回执。临时对话只在当前页面内存中保留这对问答。删除对话、切换接收方或撤销任务后不再追加。保存失败时保留实际办理结果并提示核对，不能重办。

v124 的 `BridgeAiBusinessDecision.fields` 与 `plan.terms` 逐项对应。App 按指定字段精确匹配，未提供字段时按名称精确匹配。字段未知或数量不符时不执行。只有明确委托按主题代选博雅课程时，`topic` 才可匹配课程名称或类别中的主题。选座偏好只能对符合条件的座位排序。

v126 允许一项操作包含多个目标。`batchName` 逐个标注本人点名的不同目标。`batchAll` 只用于本人明确委托办理全部的范围。本机核对清单是否完整，并让本人一次确认具体目标。两种范围不能混用。批量操作限于评教、云盘下载（含收到的分享）、移动、复制，以及 SPOC 作业附件和本人提交文件下载。缺项、重名或范围不清时不擅自选取子集。结果按项展示，已交付的操作不重放。

普通对话可用 `previous` 指向上轮唯一目标，或用 `previousRow` 和可选的 `previousCard` 指向上轮卡片的具体行。序号按本人原话和实际展示顺序解析，不能用模型提供的业务编号。账号代次、接收方、许可或会话变化时引用失效。上轮卡片只定位目标一次，不授权本轮操作，也不能扩展为批量办理。办理前重新核实真实对象和资格。快捷入口不使用上轮卡片。

预约的 `plan.period` 保留本轮原始时间范围。同一站点、日期、房间和空间组的可约时段必须完整覆盖请求，不能跨空档拼接。北京最多选择相邻两段，杭州允许明确指定不连续时段，最多 48 段。表单和验证码接力后重新核对资格，取消预约时按整个订单核实。

App 通过 `runVerified` 一次性消费决定。指定目标时核对唯一性，只有本轮明确委托代选时才可在限定范围内选择符合资格的候选。默认提交前确认实际目标。即使已有旧版单笔办理权限，评教仍需确认清单并逐门复核，博雅退选及取消座位或场地预约仍需确认。扫码、定位、选文件和填表由用户在本机完成。提交前复核账号、服务、权限和资格。回执来自实际业务结果，提交结果未知时只读核对，不重放写入。

文件提议通过 `AiBusinessInteraction.files(kind, current, criteria: …)` 在对话内展示本机确认卡。手动入口“文件办理”按课程、作业、云盘与分享、云打印与扫描分组，只列设备支持的操作，不经过模型。`AiFileKind` 列出 27 种操作。v126 的 `BridgeAiBusiness.spocAttachmentDownload` 下载教师发布的作业附件，`spocSubmissionDownload` 下载本人提交的文件。`assignment` 限定作业名称。宿主在每次下载前复查课程、作业和文件身份，取消或目标变化时不能换用其他文件。文件、路径、目录句柄、分享链接及提取码均由本机处理。提交文件作业、永久删除、取消分享、删除待打印任务或扫描件均须最后确认，批量文件操作须先确认清单。Android 暂存云盘和作业上传文件时保留完整内容，云打印读取上限另加一个字节供 Core 判断是否超限。取消或复制失败时清理未完成的暂存文件。

### 对话与模型服务

`BridgeAiHistory.open(configDir, accountId)` 按本机账号别名打开 `ai/<accountId>.sqlite`。标题和消息以明文保存，由系统文件权限保护，不使用专用密钥。`list()` 返回本账号的全部对话，每条 `BridgeAiSummary` 的 `service` 是唯一获准接收该对话的服务 ID。同步导入的对话没有获准接收方，`service` 为空字符串。`messages(id)` 返回同一快照中的完整问答和版本号。读取、重命名、删除和清空都不依赖模型配置。App 在操作前和交付结果前用 `AiProfileStore.validateOwner()` 核对账号及代次。

v118 新增 `searchMessages(query)`。用户提交搜索后，SQLite 仅在当前账号的提问和回答中执行一次查询，按字面子串匹配，忽略大小写，返回去重后的会话 ID。标题筛选沿用已加载列表。搜索不读取个人记忆，不改变接收方授权。

`create(service, title)` 只预建内存草稿，首轮成功后才保存标题和问答。草稿的预览版本为 0，问答为空，不能用于授权。`conversation(service, id)` 绑定本轮接收方。普通续聊携带本次提问和最近最多 10 轮问答，不发送标题或其他对话。Rust 直接读取本账号已授权的可见问答，先掩码再按预算摘录，不改写原文。若最近一轮单独超限，优先保留提问，标明摘录并要求本轮操作逐笔确认。切换接收方时，界面展示目标名称、主机和待发送范围，用户可以展开核对消息。同意后才调用 `authorize(id, service, revision)` 按预览版本替换原授权。正文变化时须重新预览并确认。授权通过后再用相同的 ID 续聊。拒绝时不授权、不请求。Rust 在读取上下文时拒绝接收方不匹配的请求。`BridgeAiConversation.temporary()` 只保存内存上下文，离开临时对话即释放。

模型配置和 API 密钥按账号保存在系统安全存储中。新服务使用随机 ID，更换地址不沿用旧 ID、密钥和授权。删除、改地址或切换服务都不删除历史。退出并清除本机数据时删除当前账号的配置、密钥、含个人记忆的历史库及附属文件。

`AiProfileStore.loadBound()` 在同一次安全存储操作中读取配置并为本轮签发共享账号绑定。`BridgeAiTurn.open` 必须接收 `BridgeSharedAccount`，创建时将固定代次交给 Rust。请求发起、回答片段交付和最终写入前均核对该代次。其他进程退出或切换账号后，旧任务不能改绑新账号。对话和通知提取都传入界面展示的 `expectedProfile`。App 在读取密钥时核对当前服务的 ID、名称、地址、模型和操作权限，不一致时终止操作。`chat` 通过同一条 `BridgeAiChunk` 流返回可见文本增量、执行事件、本机卡片和失败终态。`draft` 只用通知原文和当前北京时间提取 `BridgeAgendaContent`，不读取对话或写入日程。`cancel` 可在模型返回首段前中断请求。宿主在退出账号或切换模型服务时取消旧任务，完成后释放句柄。

v123 新增 `BridgeAiChunk.event`。`BridgeAiEvent` 只包含工具类别 `activity` 和阶段 `phase`，不传模型指定的名称、调用编号、参数或结果原文。Rig 的 `ToolExecutionStarted` 和 `ToolResult` 分别表示开始调用和收到结果；调用结束不表示写入成功。保存、遗忘以本机记忆库的实际变更为准，读取仅限本轮手选主题。

原聊天通过本轮 `AiTurnTools.onEvent` 交付任务开始、工具进度、等待授权、人工操作、执行回执和任务终态。校园授权后继续原问题，仍使用同一订阅。日程状态来自 `BridgeAiAgendaReceipt`，业务状态来自实际提交和核对结果。文件交由本机界面处理，交接结束不表示办理成功。停止等待不撤回已发出的提交；结果未知时先核对，不重放。界面将进度与模型正文分开显示，不从回答推断执行结果。进度事件不进入对话历史或复制内容。组合任务通过 `AiTurnTools.onTask` 另行交付卡片、回执和用量。

`BridgeAiTurn.open` 的可选 `options` 指定模型方言和当前连接已验证的普通请求模式。`BridgeAiTurn.listModels` 不要求预填模型名。列表与连接检测均由用户主动发起，错误只交付 `BridgeAiProviderIssue` 分类和固定提示。

`BridgeAiTurn.probe()` 用合成问题检测文本回答和流式输出，用本机算术工具 `sample_sum` 检测工具调用，不读取对话、记忆或校园数据。流式请求不兼容时另测普通文本。`BridgeAiCapabilities` 分别返回 `streaming`、`tools` 和对应的 `streamFailure`、`toolFailure`。`nonStreaming` 表示实际使用普通请求，单段输出不能据此判定降级。未探测的 `structuredOutput` 留空。没有可见回答时返回错误。

宿主在确认接收方或生成标题前调用 `bridgeAiSensitiveInput(text: …)` 检查完整输入，打开模型服务前还在本机比对本账号已保存的服务密钥。Rust 在调用模型前检查输入，发现疑似凭据时返回 `BridgeAiFailure.sensitiveInput`。发送前还检查最终消息，包括工具返回的内容。输入检查和普通历史写入共用同一套凭据识别规则，覆盖夹在正文中的同步恢复码。

外部服务要求 HTTPS 和非空密钥。仅 `localhost` 和 `127.0.0.1` 允许 HTTP 或免密钥。启用 `ux-sim` 的模拟库只连接指定端口的 `127.0.0.1` 模拟服务。

模型服务与学校会话使用独立客户端。普通对话错误只返回稳定的 `BridgeAiFailure` 分类。宿主不向日志、统计或界面传递原始服务错误、密钥和认证头。

### 日程操作和复习计划

普通和临时对话复用各自的 `BridgeAiConversation`，用户输入按轮次递增编号。`prepareActions` 绑定宿主，`chat` 通过 Rig 接收本轮提议，`finishActions` 只消费一次。模型不能直接写入。普通问答不额外请求模型。日程提议要用本轮用户原话和必要的已核实目标状态独立核对，缺少字段时可以在原对话补充。用户明确要求转换上一条通知时，前一条本人提供的材料只能作为事实来源，不能授权操作。手动导入只提取单项草稿，始终需要确认。未执行的日程或复习提议也按轮保存原问题和追问。追问不产生回执，不能作为下一轮的授权。

`BridgeAiAgendaRequest` 通过宿主读取事项、查找本机候选、检查冲突、请求确认或调用 `AgendaService`。冲突详情仅在本机展示。学校数据按当前路线和学期查询，缺失或过期时在许可范围内补读，仍不完整时交给用户复核。App 在交付前核对账号代次、服务和权限。`BridgeAiAgendaReceipt` 区分已执行、拒绝、失败和结果未知。已交付的写入不重试，`historyUnsaved` 不改变操作结果。日程变更通知首页和日程刷新，云盘同步沿用原服务。

v127 通过 `BridgeAiAgendaRequest.mark` 区分待办完成和恢复未完成。`BridgeAiTaskMark.origin` 为 `local` 时，宿主按原事项和发生时间 `at` 调用 `AgendaService.complete`。无日期待办不传发生时间。`assignment`、`spoc`、`judge` 只允许对本机唯一匹配的学校作业调用 `setOverlay`，保留备注和隐藏状态。只改 UBAA 完成标记，不提交或撤回学校作业。开启日程云盘同步后，完成标记也会同步。学校作业键留在本轮宿主内。`assignmentFound` 只表示找到目标，`overlayVerified` 表示覆盖已写入并核实。个人待办按原发生项回查，读回不符按结果未知处理。首页、课程主页和作业列表沿用日程页的刷新通知。

创建课程待办时，`course` 只携带本人指明的课程名、教师或课程号。宿主获得校园查询许可后，按需补齐当前学期的完整课表和 SPOC 课程，复用课程主页的 `courseKey`。研究生按 SPOC 学期和课程核实，不要求本科课表。写入前再次核对课程。重名时可以补充教师或课程号，不能借补答改变标题或期限。找不到唯一的课程时不创建无关联待办。无截止课程待办可在新对话中按课程和标题标记完成或恢复。此时 `find` 携带 `course` 和 `title`，`date` 为空。宿主只返回本账号该课程下同名无截止待办的候选，写入前仍须唯一匹配。模型不能指定或读取课程键。

v126 的 `BridgeAiAgendaRequest.series` 仅在办理重复事项时携带 `BridgeAiAgendaSeries`。`scope` 指定仅此次、此次及以后或整个系列，`at` 是所选发生项的原始时间。`rule`、`exdates` 和 `summary` 分别提供本机规则、例外日期与范围说明。确认和冲突复核使用 `preview` 中的实际发生项，最多预查 366 天。`incomplete` 表示可能还有未覆盖的时段，提交时不再传预览。缺少重复条件时不能改建单次事项，改撤范围不明时先追问。系列范围与上一批独立日程的选择分开处理。对最近收据发起新操作时，两轮都须摘录本轮改撤动作，序号和范围不能代替动作。面对多项收据，两轮都须从本人本轮非引文中摘录明确范围 `selection.evidence`，并核实全称量词、与实际项数相符的数量或指定的序号。`batch`、收据数量或单数指代都不能授权整批操作。范围不明时原地追问，不修改任何事项。仅补答范围用 `reading.force=selection`。保留其他项的要求仅能绑定到已核对的单项序号。只有本机正在追问范围时才能单独补答选择，仍须核对原操作、目标和参数。

获得校园查询许可后，普通对话用 `propose_task` 的 `study` 范围提议复习规划。独立核对区分建议和实际排期。只读轮次仍使用 `suggest_study_plan`。复习建议根据课表、考试、作业、个人日程和北京研讨室预约生成，只展示可选卡片，不写入。`BridgeAiStudySelection` 只接受当前卡片的 `studyId` 和用户选择的编号。用户直接委托助手排定复习时段时，无须额外说明保存方式。首轮和独立核对分别摘录本人委托排期的完整分句 `instruction` 和动作短语 `directive`。动作被否定、只询问可行性或仅需建议时不写入。本轮委托的 `reading.force` 和 `reading.limits` 由两次请求独立提取。否定、意图不一致、无法用实际参数落实的限制都不能触发写入。两次判断的日期、次数、时长、明确时段、科目和考试限制须一致，未指定的作息和排序以独立核对结果为准。达到用户要求的次数即可完成排期；用户点名的课程或明确要求的全科须全部排入。卡片显示实际覆盖的课程数，未满足委托条件时不自动写入。核对只判断本人要求，实际课表、考试与空档由本机查询。时间、目标、限制或任务范围仍有歧义时，助手展示对应追问，不执行排期。委托排期的本机卡片没有 `studyId`，不能再次提交。咨询方法、只要建议或要求先看草案均不授权写入。课程、题目和截止时间用于本机卡片和日程。选定后及每次交付前均复核原时段，按权限逐笔确认和写入。拒绝、失败或结果未知时停止，保留已有回执。只有实际写入并逐项回读一致的目标才能用于后续改期或取消。改期后使用更新的回执。单一目标可以省略描述，用户明确限定的标题和类型必须与真实记录一致。多个目标必须明确操作范围，不能从历史文字恢复授权。

v127 的 `BridgeAiSource.cgyy` 表示北京研讨室预约。宿主根据当前账号的校区判断是否适用，杭州账号不要求北京预约数据。校园查询、日程冲突检查和复习规划只计入有效预约。原 `campus_agenda` 冲突查询只向模型和 MCP 返回冲突数，具体冲突时段留在本机。组合任务按类别授权后可向模型提供占用或空闲时段，不提供个人预约的房间、地点、订单号或正文。宿主在许可范围内按同一路线补读订单分页。缺页、过期或无法核实占用时段时保留已知冲突，不能据此判定空闲或自动排期。

### 课堂问答

回放页通过 `RecordingStudyService` 调用 `BridgeAiTurn.askRecording`。`BridgeRecordingRequest` 限定当前账号和教师路回放，使用已加载的逐字稿、章节、问答和摘要。v122 支持通过 `recognizeRecordingSlide` 单独识别用户选定的一页 PNG。`BridgeRecordingRequest.slide` 只包含页码、起始毫秒和提取的文字。`history` 只含当前回放面板最近三组问答，关闭面板即丢弃。可用本人先前问题的原词继续检索。每次请求单独建立内存索引，模型只能检索本节片段一次，回答须重新引用本次证据。问题、复习主题或用户自述的疑点和命中片段可发送给服务，不提供播放地址和回放标识。`BridgeRecordingReply` 只返回引用编号通过核对的回答和本机证据。跳转位置取自资料的毫秒时间戳，不解析模型文本。课堂问答不加载普通对话、个人记忆或日程工具。

### 只读校园查询

原聊天入口的 `BridgeAiTurn.bindCampus` 使用本轮校园查询许可或当前服务已有的 `campusAccess`。撤销时取消在途请求。更换地址、模型或切换服务时，旧版校园摘要许可重置。组合任务的单项资料许可不能用于 `bindCampus`。

`LiveBridgeSessionClient` 核对当前账号与日程所属账号，借用已打开的日程和客户端。Bridge 沿用本轮共享账号代次、当前路线和同账号缓存，按当前学期、教学周和有效期查询。查询空教室只使用本轮选择的校区。未授权或未选择校区时，`BridgeAiNext` 请求本轮许可或选择校区。测试连接和通知提取不绑定校园工具。

`BridgeAiCampusInput` 分别传入课表、考试、SPOC 和希冀的缓存有效期，取自各自的资源槽或查询键。混合查询逐个判断来源，`BridgeAiRefresh` 只列出覆盖不足的来源。缺少学期时，宿主先从教学周读取当前学期，再按该学期刷新所查日期相交的课表周、考试、SPOC 或希冀作业，日期含起日、不含止日。刷新不改变页面选择。Rust 重读缓存后判断覆盖范围。缺失、过期或部分可用不能当作没有安排。取消或账号失效后不再启动后续刷新。

`BridgeAiChunk.card` 来自工具的本机投影。界面单独显示事项、时段、教室、覆盖状态和不确定性。模型只接收工具精简后的结果，不接收自建事项标题。这类临时卡片不进入回答文本、复制内容或对话历史，与组合任务保存的卡片摘要分开。模型在回答中复述的内容按普通消息处理。

### 校园资料与本机操作

v125 在 `bindRecord` 后通过 `BridgeAiTurn.bindGuide` 绑定 `campus_guide`。每轮只接受首次单独提议的一个 `BridgeGuideCommand`，不能与其他工具串联。导入通知、选定复习卡片或手选其他资料时不注册。重新提问只允许查询说明和查看状态。

`publicCampus` 用本轮问题在本机检索校方公开资料，卡片列明来源、发布日期和适用范围。其他命令单独核对本人本轮原话、操作种类和目标，不附带历史或其他工具结果。询问用法不授予操作权限。助手不能通过导航替用户调整授权。默认在操作前核对实际影响；关闭产品改进统计始终需要确认。选取日历范围、保存位置或课堂场次由本机界面接手。

宿主在执行前核对账号、会话、模型配置和权限。页面跳转在本轮结束后再次核对。卡片展示本机读取或执行结果，模型仅收到 `BridgeRecordState`。`BridgeAiActivity.guide` 标记工具调用过程，确认、人工操作和拒绝单独展示。调用结束不表示操作成功。导出日历时直接使用系统返回的 `AgendaFileResult`，仅 `saved` 显示导出数量，`cancelled` 显示取消，作用域变化后的结果不作为当前会话的成功回执。

### 本机资料查询

v123 扩展 `BridgeAiTurn.bindRecord` 的只读工具 `read_selected_record`。普通和临时对话均可一次查询多项本机资料。Agent 只提议主题；独立核对只读取本人本轮输入，逐项提取请求原话、筛选条件、学期、日期和时段。`BridgeRecordQuery` 的文本区间按 Unicode 码点从零计，含起点不含终点。App 从原话取得对应文字，不能确认范围时要求补充。模型只收到主题和状态，不接收卡片详情。

v127 的 `BridgeRecordQuery.allTerms` 仅用于成绩查询，标明本人明确要求汇总全部学期的原文区间，不能与单学期 `term` 同时提供。本科成绩复用成绩页的学期索引及各学期读取结果；未取得索引时不把当前学期当作全部学期。部分学期未能读取时，卡片标明实际覆盖范围和部分统计。研究生成绩使用已有总览。

用户手选资料时只能读取该项一次，模型传空对象。手选记忆主题时不注册资料工具。自动查询只消费本轮核准且未交付的主题；同问已授权的课表或空教室时须并列提议，不能从资料结果转入记忆或写入。`previous` 和 `previousDetail` 只在同账号代次、接收方和会话的上一轮真实卡片中匹配。卡片和行号从 1 开始，无法唯一确定目标时不打开详情。切换账号、服务或会话后旧卡片不能用于查询。

App 从当前登录作用域读取既有资源槽或调用对应的只读服务。作业详情只跟随列表中唯一匹配项的类型化导航。宿主检查账号、代次和取消状态，将结果直接交给本机卡片，不把卡片写入对话。卡片标明所查范围，保留缓存时间、来源、过期和部分失败提示。回调只返回 `BridgeRecordState`：已展示、没有匹配项、部分可用、过期、不可用、需进一步筛选或已取消。取消后停止本轮交付。

### 个人记忆

`AiService.memories` 提供本机管理接口，不依赖模型配置。`AccountAssistant.withMemories` 只在回调期间借出 `BridgeAiMemories`。`AiProfileStore.withMemoryKey` 在同一材料锁内核对账号、签发共享代次并读取账号缓存密钥。释放材料锁后，App 调用 `BridgeAiMemories.open(history, scope, accountKey)`。Dart 和 Rust 用完后都清零临时密钥。打开普通历史、临时对话和从通知提取日程不需要这个句柄。

`PersonalMemories::open` 在本账号的历史库内建独立的记忆表。从已有缓存密钥按账号别名和用途派生记忆密钥，用 AES-256-GCM 加密类别、主题、来源和正文。开关、记录 ID 和更新时间不加密。密钥不匹配时拒绝打开，不重建或清除已有数据。打开和每次本机操作都通过 `SharedAccountGuard` 核对代次。`BridgeAiMemories::access` 只接受同步的本机操作，不能跨网络等待持有许可。

v118 为 `BridgeAiMemory` 和 `save` 增加可选的 `BridgeAiMemoryStudy`。目标可设置校园日期 `dueDate`（YYYY-MM-DD）、`progress`（0–100）、`status`（进行中、已暂停、已完成）和 `followUp`。学习经历以 `topic` 为知识点，另存课程名 `course`、学期 `term` 和收藏标记 `favorite`。`PersonalMemory.study` 随原有加密标签读写。旧标签缺少该字段时读取为 `None`，无需迁移。`study` 还包含选座偏好 `seating`、本机排期时段 `studyWindow` 和薄弱点标记 `difficulty`。撤销编辑和恢复删除时一并还原。模型召回只返回正文。

`snapshot()` 供本机管理页和本轮主题选择器读取开关和记录。`setEnabled` 控制保存和检索，默认关闭。`save` 仅用于用户主动保存，来源为 `ExplicitRequest`，传入 ID 时更新原记录。关闭后仍可查看、`delete` 或 `clear`。清空记忆保留开关和对话。清空对话不清除个人记忆。

普通保存对话通过 `bindMemories` 绑定当前账号的记忆句柄和本机决策回调，无须触发词。v125 返回本轮是否实际启用了记忆。只有用户在本机为当前接收方选择本轮 `BridgeAiRecall` 的类别和主题，并在提问中提及该主题，模型才可收到匹配的最新正文，最多一条。模型不能授权外发或扩大范围。换服务、重新提问和下一轮都不沿用选择。学习规划只在本机使用获准的时间偏好和目标，不向模型提供记忆正文。用户给出每日可用范围时，先在该范围内按习惯安排。明确指定冲突时段或要求本轮忽略作息时，以本轮要求为准。临时对话、连接测试和通知提取不打开记忆。

用户在普通对话中明确委托代选座位，且没有给出本轮优先条件或手选其他记忆时，已绑定记忆的任务可调用 `BridgeAiMemories.seatPreference()`。读取时再次核对账号与开关。只读最新一条本人明确保存的选座标签，不解密正文，不沿用同步导入的许可。`BridgeAiSeatPreference` 在 Dart 侧的 `library_` 映射为 `library`，其余字段为 `floor`、`area`、`name`、`seat`。这些条件只在本机排序，不传给模型。独立办理不读取偏好。

直接保存或遗忘前，独立核对本轮原话中的动作和主题，引用、假设或否定不授权。遗忘核对必须从本人原话中同时摘出删除动作和具体主题。类别或选座标签不能代替目标，核对也不能省略用户的限定条件。保存推断内容须逐次确认，办理权限不能代替确认。查看在本机打开管理页。删除目标不唯一时只在本机列出候选，附上已有的进度、期限、状态或课程等信息，便于区分同名记录。`BridgeAiMemoryRequest` 的回调返回负数表示拒绝，确认或展示返回零，选择删除返回从零开始的候选下标。取消、账号失效或下标越界均不执行。管理页快照和候选列表不发给模型。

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
