# Flutter Bridge 合同

## 概念

Flutter 与 OHOS 宿主通过 FRB 2.13.0 的 typed 接口调用 Rust Core facade。Bridge 投影 Core 的结果、单向事件流与少量真实协议句柄，不自己实现学校协议。接口、类型及字段以 [Rust Bridge API](../../crates/ubaa_flutter_bridge/src/api/)、`mirrors.rs`（`#[frb(mirror(...))]` 显式投影）和[已生成的 Dart 绑定](../../packages/ubaa_bindings/lib/)为准。学校请求依据见[协议对照](../protocol/README.md)。

## 不变量

- **同链生成与零膨胀类型边界。** 原生库与 Dart 绑定按同一 FRB 2.13.0 生成链交付（见 [`client.rs`](../../crates/ubaa_flutter_bridge/src/api/client.rs) 与 [`live_bridge_adapter.dart`](../../packages/ubaa_app/lib/src/bridge/live_bridge_adapter.dart)），由 `just flutter-codegen` 先清空 `packages/ubaa_bindings/lib/src/rust/` 再重新生成，`just flutter-codegen-check` 保障零漂移。公开 FFI DTO **零 `@freezed` 代数枚举、零公开 `BigInt`**（公开整型使用 `i64` / `u32` 而非 `u64` / `usize`；`BigInt` 仅存在于 FRB 内部生成的 `usize`/句柄指针胶水）。
- **Panic 脱敏处理器。** `FLUTTER_RUST_BRIDGE_HANDLER` 使用 [`SanitizingHandler`](../../crates/ubaa_flutter_bridge/src/api/simple.rs)，将跨 FFI 的 panic 载荷统一改写为固定安全文案 `"bridge operation failed internally"` 并去掉回溯，同时保留宿主既有 panic 钩子与安全遥测位置记录。
- **同型读取记录（`BridgeReadMode`）。** 读取接口按 `BridgeReadMode`（`Auto` / `Cached`）复用同一套 mirrored DTO，返回 `(T, BridgeReadMeta)`（支持离线回退时为 `Option<(T, BridgeReadMeta)>`），不再为缓存态另建重复 DTO 结构体。
- **账号边界。** 官方五平台与 OHOS 共用 `packages/ubaa_app`。一个客户端一次只绑定一个账号，进程内用 `AccountFence` 区分账号代次。账号存储格式与 CLI 输出版本各自独立。
- **隐私边界。** 宿主只使用 typed DTO 和不透明句柄，不重建路线、解析上游正文或取得 Cookie、会话、Token、签名。扫码、交互验证码、L0b 短期密码与主动导出的完整诊断仅从各自专用入口交付。诊断范围见[本地诊断手册](../runbooks/local-diagnostics.md)。
- **启动快照。** `BridgeBootstrapSnapshot.initial_prefs` 只包含 `UserDb` 的 `Preferences` 域。每个值都序列化为 JSON 文本，Dart 通过 `BootstrapData.initialPrefs` 在首帧恢复账号偏好。`todaySchedule` 和 `weekSchedule` 可分别为空。日程覆盖失败时，`overlayFailure` 返回 `CacheError`。
- **单向事件流。** `BridgeClient::subscribe_events` 推送资源更新或刷新请求、登录交互、会话变化、账号失效与进度事件。宿主收到 `RequestL0bCredential` 后，按请求编号同步调用 `respond_l0b_credential`，传入密码或用 `None` 拒绝。Rust 将密码移入 `Zeroizing<String>` 并在 SSO POST 后清零。安全存储暂时不可用时调用 `decline_l0b_credential_transient`，结束本次请求并允许稍后恢复。收到 `l0b_invalid_credentials` 时，宿主停用本轮自动登录，删除当前账号的失效密码并提示重新输入。
- **账号代次围栏与读取恢复。** 显式登录经 `beginLoginCandidate` 在内存认证。`bindAccountGeneration` 撤销旧代次并绑定新代次及会话保留策略，`revokeAccountGeneration` 使当前代次失效。可重复读取遇已知路线主会话过期或同号更新时，仅在仍有恢复许可时补跑一次；异身份、业务子系统认证失败、指定路线、下载和写入不进入补跑。
- **独立桌面命令。** `ubaa-cli` 拥有自己的数据目录和系统安全存储命名空间，直接调用 Core，不经 Bridge。
- **路由控制。** 网络变化和回到前台分别调用 `on_network_changed` 与 `on_foreground_resumed`。诊断排障可调用 `reset_network_routing()`。
- **专用接口。** 保留 `hangzhouCgyyOrdersOnRoute`、异步 `exportRawDiagnostics`、落盘扫描 `cloudPrintScanToFile` / `cloudPrintScanPdfToFile`、`spocSubmitAssignment`（显式 `action`、`path`、`name` 与传输句柄）、课堂 PPT 打包 `prepareClassroomSlideExport` / `exportClassroomSlidesPdf`、`accountScope` / `setCampusPreference` 与异步 `logout` / `dispose`。

<a id="2-生命周期与并发"></a>

- **生命周期与并发。** Core `UbaaClient` 全接口采用 `&self` 无锁共享 `TransportHub` 与 `AuthTree`，同域名/子系统由 `QuerySingleflight` 与 L2 `SubsystemGate` 协调。`subscribe_events` 更换或 `dispose` 时原子取消旧事件泵；释放句柄后调用返回 `ClientDisposed`。
- **首页投影与扫描。** 冷启动和在线首页共用 `BridgeAgendaEntry`；冷启动在一次缓存读事务中加载课表、档案和首页来源，再从用户库读取偏好并应用日程覆盖。SPOC 扫描返回本次完整度与当前学期；课表导入推送 `ScheduleImportProgress`。
- **读取观测。** 阳光打卡保留同周期已知次数，明确的 0 优先；研讨室、座位预约、博雅分页和本科成绩携带完整度；成绩基线按账号、学段和学期隔离。

<a id="6-写-intent"></a>

- **直接写入与协议句柄。** [Bridge 写入 API](../../crates/ubaa_flutter_bridge/src/api/write/) 与 [`client.rs`](../../crates/ubaa_flutter_bridge/src/api/client.rs) 直接投影 Core [`CommandExecutor`](../../crates/ubaa_core/src/facade/command_executor.rs) 的领域写入口（`bykc_select_course`、`bykc_deselect_course`、`bykc_sign_course`、`libbook_reserve`、`libbook_cancel_booking`、`library_loan_renew`、`ygdk_submit`、`cgyy_submit_reservation`、`cgyy_cancel_order`、`hangzhou_cgyy_submit_reservation`、`hangzhou_cgyy_cancel_order`、`evaluation_submit_courses`、`spoc_submit_assignment`、`ihome_accept_agreement`、`ihome_set_reaction`、`ihome_create_appeal`、`ihome_submit_evaluation`、`repair_create`、`repair_review_submit`、`cloud_print_upload`、`cloud_print_delete` 及 `bhpan` 直接写；评价前先由只读 `ihome_wait_evaluation_department` 取得待评价部门与路线）。仅 4 个真实协议特例保留轻量句柄：
  - **iClass 扫码签到**：`prepareSigninScan` / `commitSigninScan` / `cancel`、`decodeQrImage` / `parseSigninScanQr`。
  - **杭州预约验证码**：`hangzhou_cgyy_captcha` 返回滑块图片与本地挑战标识。
  - **教学评教**：完整问卷保留在 Core，按课程提交并返回四态结果。
  - **日程云盘同步**：`agenda_sync_run` 与 `agendaSyncPhase`。
- **诉求写入路线。** `ihomeSetReaction`、`ihomeCreateAppeal`、`ihomeSubmitEvaluation` 必须传入读取对应目标、配置或待评价部门（`ihomeWaitEvaluationDepartment`）时的 `expectedRoute`。发送前路线变化拒绝提交，回执路线不符记为未知且禁止自动重发，关注与支持另做只读核对。
- **发后不重试与写后失效。** 非幂等 POST 经 `retry::never()` 发送通道至多发送一次；发送前遇 401 或零字节/69 字节校园网拦截由 `CommandExecutor` 在命令入口级重认或切 WebVPN，进入 POST 后严禁跨路线或重发。写入成功后由 Core 立即调用 `repo.invalidate` 推进 `meta.mutation_seq` 与 `scope_watermarks` 并触发 `ResourceUpdated`。
- **SPOC 文件作业核对。** 最终提交可能已发出且无明确拒绝时，Core [原路只读核对一次](../protocol/parity/write-actions.md#2026-12-12-spoc-文件作业提交核对)。无法确认时返回 `OutcomeUnknown`，失效列表与目标详情并发送 `ResourceNeedsRefresh`。
- **评教核对事件。** 有已提交项、结果未知项或已发送后批次出错时，Core 发送一次 `ResourceNeedsRefresh`，宿主撤下旧写权限并只读刷新。
- **财务与遥测。** `FinanceIncome` 提供可空 `department`、`projectCode`、`projectName`；报销款查询通过独立 `financePrivateReimbursements` 读取 `FinancePrivateReimbursements`，只投影凭证日期、凭证编号、分录编号、摘要、报销金额、对方单位、对方银行与交易状态，不提供对方账号、回单图片或认证材料。两类查询均返回 `BridgeFinanceMeta`。在线读取时，只有本次快照写入成功，`savedForOffline` 才为真。写入失败时保留在线结果，`saveError` 返回 `CacheError`。未绑定仓储时没有保存回执。Dart 崩溃只上报净化异常类型和可选仓库内栈帧；功能标识与 `app_service.schema.json` 同步（`library_loans`、`dormitory` 等）。
- **宿舍与电表。** `dormitory_snapshot` 经 `#[frb(mirror(...))]` 投影 `DormitorySnapshot` 与 `BridgeDormitoryMeta`（内含 `BridgeReadMeta` 与可选 `meterError: BridgeError`），由 `BridgeReadMode::Auto.read` 和 `RecoveryTarget::Dormitory` 负责账号代次检查和读取恢复。电表匹配不唯一/缺失或单表读取失败时，`meters` 保留成功的读数，`meterNotice` 标明提示，`read.complete` 记为 `false`，并通过 `meterError` 透出安全诊断错误供本地诊断与「错误详情」记录。电价以万分之一元投影，参考金额以分投影。宿主无法取得 SSO Cookie、公寓 token、学号或个人详情中的其他字段。
- **随手拍（报修与诉求）。** `repair_*` 共 9 个只读接口与 2 个写入接口（`repair_create`、`repair_review_submit`）经 `#[frb(mirror(...))]` 直接投影 21 个 `Repair*` 领域类型并返回 `(T, BridgeReadMeta)`；只读调用经 `BridgeReadMode::Auto.read` 与 `RecoveryTarget::Repair` 保护，写入调用经 `BridgeReadMode::Auto.online` 绑定 `expectedRoute`、单次提交且发后不重试，结果不明时返回 `OutcomeUnknown` 并由页面刷新核对，不进入 `ResourceStore` 持久化。WebForms 隐藏字段、客户隐藏字段、`pn`、照片路径与 `ClientCode` 均在诊断导出边界脱敏。

## 多账号与本机存储

### 账号索引与升级

六个平台共用 [Dart 存储层](../../packages/ubaa_app/lib/src/platform/)。登录页列出已保存账号，可直接选择、移除或登录其他账号。切换账号保留原账号的本机数据。

| 组件 | 职责 |
|---|---|
| `SecureStorage` | 通过系统安全存储读写 `ubaa.material.v3.*`。Android 密钥失效时由用户确认重置。 |
| `AccountSecretBox` | 维护 `accounts_index` 和按账号 ID 分开的 `account_key`、`school_cred`、`mail_cred`、`ai_keys`、`sync_rvk`、`notif_key`。 |
| `LocalAccountStore` | 管理已保存账号、当前账号和代次。学号去除首尾空白并转为小写后匹配，同号复用原 ID，新账号随机生成 32 位十六进制 ID，持久账号另生成独立的 32 字节主密钥。 |
| `DevicePreferences` | 保存设备主题与冷启动所需的外观、截止时间偏好副本。 |
| `StorageCutover` | 执行 v2 到 v3 的一次性交接。 |

`ensureEpoch3()` 在存储版本低于 3 时，从旧账号索引和别名中找出可确定归属的模型配置、启用状态与邮箱凭据，按规范化学号先写入安全存储的 `v2_handoff`，再删除旧安全材料，尽力清理旧偏好、目录与会话文件，最后写入版本标记。持久账号绑定时，`StorageCutover.consume` 先从交接表移除该学号并保存剩余条目，再导入该账号的材料。旧学校密码和会话不参与交接。

### 打开与退出

- **冷启动。** 有活动账号时，`BridgeClient.openAccount` 同步返回客户端和启动快照。宿主传入 `configDir`、`accountId`、`expectedIdentity` 与 `accountKey`。Rust 解析主密钥后清零输入缓冲区，打开[账号目录中的会话和离线数据](core-and-session.md)。主密钥缺失或格式错误时回到登录页。
- **显式登录。** `BridgeClient.open` 异步打开登录前客户端。登录成功并绑定代次后，`activateAccount` 异步核对账号、绑定离线仓储并返回快照。允许保留会话时，Core 将内存会话转入 `EncryptedFileSessionStore`。禁止保留时删除对应的 `session.enc`。
- **临时模式（`ephemeral`）。** 安全存储不可用时，`openEphemeral` 和 `activateEphemeralAccount` 使用内存会话，不创建账号文件。激活返回空快照，`isEphemeral()` 为真。退出时丢弃临时账号。
- **退出。** [AppSession](../../packages/ubaa_app/lib/src/session/app_session.dart) 的 `beforeLogoutOrClear(accountId, clearData: false)` 核对当前账号和代次，解除活动账号绑定，调用已配置的通知清理回调，等待在途任务结束，停用日程、退出会话并关闭本地句柄，清理平台状态和邮件临时附件。持久账号仍在选择列表中，保留账号密钥和本机数据库。
- **移除账号。** `beforeLogoutOrClear(accountId, clearData: true)` 还会移除该账号的安全材料、索引条目和诊断数据。从登录页移除已保存账号时会取消该学号的登录尝试。宿主先释放客户端、日程和用户库句柄，再调用 [`clear_account_data`](../../crates/ubaa_flutter_bridge/src/api/client/cache.rs) 关闭该账号的 AI 连接池句柄并删除 `accounts/<id>/`。清理步骤失败时继续执行其余步骤，最后报告首个错误。

### 用户库、成绩与提醒

[`BridgeSyncStore`](../../crates/ubaa_flutter_bridge/src/api/cloud_sync/store.rs) 通过 `fromClient` 复用当前账号的 `UserDb`，也可通过 `open` 传入目录、账号 ID 和主密钥独立打开。

- `readValue`、`writeValue`、`deleteValue`、`listValues` 按 `ValueDomain` 读写 JSON。`getKv`、`setKv`、`listKv` 操作同步域条目。`recordSecretChanged` 记录凭据是否存在。`mailBindingEpoch` 和 `incrementMailBindingEpoch` 读取和推进邮箱绑定代次。
- `vaultIdentity` 返回保险库 ID、密钥 ID 和版本。`masterEnabled` 与 `domainEnabled` 分别读取总开关和分域开关，`domainSummary` 返回指定域的同步状态。
- `disableSync` 只关闭同步总开关。`resetSyncMetadata` 关闭同步，清除保险库身份、同步游标、待处理记录与确认令牌，保留本机内容并将可同步的账号值标记为本地已修改。
- `compare_and_update_grade_baseline` 由 Core 比对并更新基线。`compare_and_update_undergraduate_grade_baseline` 接收本科完整学期成绩，`compare_and_update_graduate_grade_baselines` 将研究生成绩总览拆成各学期并返回逐学期结果。`list_grade_score_baselines` 供前台构造后台 SSO 授权中的 `seed_grade_baselines`；`consume_background_grade_events(configDir, accountId, notificationsDbKey)` 在启动、恢复前台及打开成绩页前一次性合并后台发现的新成绩到 `user.sqlite::grade_baselines` 并返回未读 `GradeScoreNotice`（Dart 侧在 `finally` 中清零 `Uint8List` 密钥副本）。
- [`project_local_reminders`](../../crates/ubaa_flutter_bridge/src/api/agenda/mod.rs) 核对日程句柄与缓存所属账号，按日期区间和可选路线从本地缓存与日程生成 `BridgeLocalReminderItem` 列表。投影包含北京与杭州预约、图书馆座位和借阅等来源，接口本身不调度系统通知。

### 小组件与通知授权

Android、iOS 和 OHOS 将课表副本原子写入沙盒内的明文 `schedule-widgets.json`。Android 和 iOS 在文件中内嵌周次选择 `choices`，iOS 通过 App Group 共享文件。OHOS 将卡片 ID 与周次选择另存到文件锁保护的 `home-card-forms.json`。小组件不持有通知授权密钥。

三端的 `NotificationGrantStore` 独立于小组件，使用平台密钥封装授权包，文件位于 `accounts/<id>/notification-grant.enc`。Android、iOS 和 OHOS 分别使用 AndroidKeyStore、Runner 私有 Keychain 和 HUKS 管理密钥。授权包使用 AES-256-GCM 加密，附加认证数据（AAD）为 `ubaa.notification.grant.v1:<accountId>`。

- **后台轮询入口、密封锁与 OCR 策略**：Android（`WorkManager` 周期任务 `BackgroundPollWorker` 经 JNI 调 `BridgeRuntime.runBackgroundPoll`，`allowOcr = true`）、iOS（`BGAppRefreshTask` `BackgroundPollManager` 经 C-FFI `_ubaa_bg_*` 调 `ubaa_bg_run_poll`，`allowOcr = true`）与 HarmonyOS（`WorkSchedulerExtensionAbility` 经独立薄 N-API 库 `libubaa_bg_napi.so` 调 Core，`allow_ocr = true`）统一启用本机静默验证码离线识别。`run_poll` 要求宿主传入非空 `expected_grant_sha256_hex`（解密前完整授权文件的小写 64 位 SHA-256）；Android 授权读写删除统一经 JNI（`nativeWriteSealedGrant` / `nativeReadSealedGrant` / `nativeDeleteSealedGrant`）与 Rust 共享 `.notification-grant.lock` 的 `flock(2)` 文件锁。三端通知通道已移除闲置的 `showImmediate` MethodChannel 分支，仅保留原生后台工作器直接调用。
- **授权字段与静音/隐私边界**：`MailPollGrant` 携带 `muted_senders`（对应 `PrivatePreferences` 中的 `mail_muted_senders`，可随北航云盘同步）；已移除应用级 `hide_details_on_lock_screen` 与 `dnd_*` 字段，锁屏内容隐藏与免打扰交由操作系统原生通知设置管理（Android 使用 `VISIBILITY_PRIVATE` + 通用 `publicVersion`，iOS 使用 `hiddenPreviewsBodyPlaceholder`）。
- **SSO 后台授权前提与撤销**：`NotificationCoordinator` 仅在当前账号非临时、设备已授予系统通知权限、持有有效 `school_cred.<id>`（未失效）且 `ssoUpdatesEnabled`（默认开启，可随时单独关闭）为真时才填充 `NotificationGrant.sso`（含 `username`、`password`、`grades_enabled`、`coursework_enabled`、`allow_ocr`、`campus_preference` 与 `seed_grade_baselines`），并在前台更新成绩基线、校区偏好或原地重认证后自动重同步。收到 `l0b_invalid_credentials` 清除 `school_cred.<id>` 时，经 `LocalAccountStore.onRevokeSso` 立即剥离 `sso` 或在无剩余零 SSO 源时撤销整个后台授权包；退登或移除账号时同时撤销原生任务、`notification-grant.enc`、`notifications.sqlite`、`notif_key.<id>` 与全部已排期本地提醒。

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

- `BridgeAiHistory.open(configDir, accountId, accountKey)` 打开 `accounts/<id>/ai.sqlite`。标题、提问、回答、本地元数据与个人记忆内容按列使用 AEAD 加密。`searchMessages(query)` 分批解密，按字面子串忽略大小写匹配提问与回答。`history_chunks` 以 `(vault_id, chunk_id)` 为主键，`selectVault` 切换保险库并解除旧分块引用。`close_account` 从连接池移除该账号并使已有克隆失效。
- 完整的非密钥模型配置保存在用户库的 `LocalOnly` 域，可同步模板另存。API 密钥按账号存入系统安全存储。更换地址不沿用旧 ID、密钥和授权。外部服务要求 HTTPS 和非空密钥，仅 `localhost`/`127.0.0.1` 允许 HTTP 或免密钥。
- `BridgeAiTurn.open` 支持 OpenAI Chat Completions、OpenAI Responses、Anthropic Messages 和 Gemini；`discover_models()` 自动按 URL 线索与标准鉴权顺序发现模型列表，`probe_auto(explicit_protocol)` 优先探测 OpenAI Responses（要求文本与工具调用同时通过）并检测流式、工具、视觉与思考能力；`BridgeAgentTurnInput.web_search` 支持单轮热切换联网搜索（默认开启）；出站守卫仅阻止当前服务的 `api_key` 泄漏进请求正文或模型列表。
- `BridgeAiMemories.open(history)` 异步打开同一账号历史库中的 `PersonalMemories`，所有操作受 `AccountFence` 保护。移除账号时随历史库一起删除。

## 错误语义

<a id="3-错误合同"></a>

- Core 错误码、类别、重试标志和已解析路线经 Bridge 保留，定义见 [Core 错误类型](../../crates/ubaa_core/src/error/mod.rs)和 [Bridge API](../../crates/ubaa_flutter_bridge/src/api/)。未知 Core 码和 panic 统一归为安全的内部错误。
- `BridgeErrorCode::OutcomeUnknown` 对应 `outcome_unknown`，提示先核对并保留原操作编号，不重放提交。图书续借只展示固定拒绝提示。
- 无法由 L0a/L0b 自动恢复时广播 `AuthNeedsInteraction` 提示人工登录，同时保持离线可读页面可用。
