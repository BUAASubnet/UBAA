# Core 与会话合同

本页汇总认证与用户、连接与会话、路由策略、离线缓存与恢复、只读功能、日程及北航云盘的核心行为合同。Bridge 投影见[Flutter Bridge 合同](flutter-bridge.md)，应用服务见[应用服务合同](app-service.md)，学校协议证据见[协议依据](../protocol/README.md)。

## 认证与用户

### 概念

GUI 和桌面命令分别保存账号材料，复用 Core 的会话恢复策略，通过 Core facade 登录、注销、核验会话和读取用户资料。Core 持有传输、认证运行时和持久会话；宿主管理各自的平台安全材料。接口以[认证 facade](../../crates/ubaa_core/src/facade/auth.rs)、[交互认证](../../crates/ubaa_core/src/facade/interactive_auth/)和 `ubaa-cli schema` 输出的 JSON Schema 为准。学校请求依据见[认证与会话对照](../protocol/parity/auth-session.md)。

### 不变量

- **路线各自认证。** Core 独立准备及核验 Direct 和 WebVPN。聚合成功允许部分就绪，保留成功槽位和其资料，只为失败路线返回错误；全部失败不交付身份。固定路线底层入口仅用于显式诊断或测试。
- **验票与资料分离。** SSO 验证一次性票据才确认学校身份，跳转或落地页成功不能代替验票。WebVPN 另外核验网关会话，UC 按需激活，资料读取失败不直接撤销 SSO 会话。认证跳转由 Core 校验主机、路线和 TLS。在线学业入口按已核实的门户身份分流，不从学号或缓存推断。
- **挑战绑定当前准备。** 普通非交互入口不暴露验证码。交互调用使用同一路线、同一次准备对应的短期挑战，不能跨路线复用或在提交前重取登录页替换准备状态。静默尝试耗尽后仅交接仍有效的挑战；更换账号、客户端、会话或路线后重新准备。风险确认不自动循环。
- **图片验证码识别。** `ubaa-core` 默认启用 `ocr` 在本机识别图片；关闭 `ocr` 后，自动登录遇到首个图片挑战即保留当前页面和图片并返回需人工输入错误。`ubaa-bhpan-publish` 关闭该功能，不打包识别模型。
- **登录许可与会话所有权独立。** CLI 与 MCP 只在同一配置中共享账号和会话，独立于图形端和后台通知。未记住密码仍可复用有效会话。只有在本机明确记住密码且账号激活成功后，才允许自动重新登录。登录中断或切号清理时移除相应凭据。退出时即使缺少账号密钥或缓存损坏，CLI 也会删除指定账号的 `session.enc` 并报告清理错误。无法解密路线时，不能据此确认远端已注销。
- **稳定输出。** CLI JSON Schema v30 的 `ok` 表示操作是否成功，部分失败时保留 `data` 和 `error`。调用方按退出码和结构化字段判断结果。见[命令输出实现](../../crates/ubaa_cli/src/command/io/)和 `ubaa-cli schema [op_id]`。

### 错误语义

- 未就绪或明确失效时仅恢复所需路线；无保存许可、凭据遭拒或需交互时转人工登录。超时或上游暂不可用不等于会话失效，不清掉仍有效的账号材料及只读页面。
- 非交互入口遇到不支持的挑战返回稳定协议错误；交互入口区分验证码错误、挑战失效及密码风险确认错误。
- 会话修订冲突废弃当前客户端的旧状态，保留其他进程已保存的新快照；调用方重新打开或恢复后才重做只读操作，不借冲突自动重发写入。

## 连接与会话

### 概念

Core `TransportHub`、`RequestContext` 与三级单飞 `AuthTree` 负责 Direct/WebVPN 地址转换、物理隔离的连接池与 CookieJar、会话快照的比较交换（CAS）及按业务域隔离的子系统会话。实现以[传输中枢](../../crates/ubaa_core/src/transport/)、[三级认证树](../../crates/ubaa_core/src/auth/tree.rs)、[连接与地址校验](../../crates/ubaa_core/src/connection.rs)、[地址转换](../../crates/ubaa_core/src/connection_codec.rs)及[会话模块](../../crates/ubaa_core/src/session/)为准；网络变化监听以 [LocalNetworkMonitor](../../packages/ubaa_app/lib/src/platform/infrastructure/network_monitor.dart) 为准。

### 不变量

- **无 `&mut` 共享 `TransportHub` 与栈上 `RequestContext`。** `TransportHub` 以不可变 `&self` 持有 `direct_http`（普通池 / 1.5s 快连池 / `retry::never()` 写池）、`webvpn_http`（普通池 / `retry::never()` 写池）及 `ibuaa_http`（公网直连池），维护两条物理隔离的 `RwLock<CookieJar>`（`direct_jar` / `webvpn_jar`）。临时观测状态全部栈上分配于 `RequestContext`。TLS 校验在所有通道始终强制开启。
- **跨平台网络监听收敛与防抖。** `LocalNetworkMonitor` 对全平台网络接口集合去重：为空时取消防抖定时器并 **0ms** 发布 `offline = true`；恢复或切换非空接口时 **800ms** 防抖后发布 `online = true`，通知 Core 调用 `reset_connections()` 并按 SWR 重验当前可见超期槽位，不取消健康在途请求。
- **`AuthTree`（L0 → L1 → L2 单飞凭证树）。**
  - **L0a（`IbuaaCoordinator`）**：经 `ibuaa_http` 优先使用会话快照中的 `ibuaa` 原生票据静默换取 CAS TGT/ST 并桥接进入 L1。
  - **L0b（密码恢复）**。需要密码时，已注入 `CredentialProvider` 的客户端向提供方请求当前账号的密码。未注入且允许交互时，Core 通过 `CoreEvent::RequestL0bCredential` 发出唯一的 `request_id`，用 `oneshot` 最多等待 5 秒。宿主仅在允许自动登录时调用 `supply_l0b_credential`，否则调用 `decline_l0b_credential`。凭据使用 `Zeroizing<String>` 管理，认证需要用户介入时保留可读缓存。
  - **L1（双路线独立 `SingleflightGate`）**：`direct_gate` 与 `webvpn_gate` 各自持有 `AsyncMutex<()>` 与 `auth_gen: AtomicU64`。并发 401 时仅首位执行一次重认证并推进 `auth_gen`，其余等待者跳过重登直接重放（零惊群）。
  - **L2（业务锁 `SubsystemGate`）** 按业务操作隔离。例如，`Judge` 锁串行保护 `select_course`。学生收入与报销款各用一把锁，同一客户端的同类查询从选路到缓存提交依次执行，两类查询可以并行。

### 会话存储与运行模式

[SessionCoordinator](../../crates/ubaa_core/src/session/coordinator.rs) 统一管理 `SessionSnapshot` 的四个槽位。Direct、WebVPN 各有独立的 Cookie 和路线修订号，`business` 保存按路线区分的业务材料，`ibuaa` 保存原生票据。四个槽位共用一个快照修订号，快照不含登录密码。候选登录只改副本，至少一条路线通过认证且原修订号仍匹配时才提交，放弃候选可恢复原快照。

[ClientOptions](../../crates/ubaa_core/src/facade/client.rs) 分别指定 `RuntimeMode` 和 [SessionStore](../../crates/ubaa_core/src/session/store.rs)。默认的 `MemorySessionStore` 不落盘。`EncryptedFileSessionStore` 按账号认证并原子替换整个快照，允许按账号直接删除无法解密的旧文件。CLI 通过 `with_process_lock` 复用保险库的跨进程锁，锁文件独立于会被替换的会话文件。

- `Foreground` 是默认模式。前台可在内存中登录后激活账号，将会话交给加密文件存储，也可从已有账号恢复。
- `BackgroundIsolated` 只接受允许后台隔离的存储，禁用原生票据认证，拒绝绑定前台离线缓存。后台凭据遭拒后停止自动尝试。
- `Tool` 用于工具调用。`ClientOptions::tool` 固定指定路线，默认使用内存会话。

IMAP 的[连接与读写](../../crates/ubaa_core/src/features/mail/imap.rs)接入 `operation_control`。等待网络时也能响应操作停止和邮箱授权撤销，已停止的操作不能按正常成功返回。

### 业务会话缓存

[业务会话](../../crates/ubaa_core/src/session/business_cache.rs)只复用同账号、同路线下白名单允许且仍有效的材料。回填时检查账号、路线修订号、来源有效性和各业务域版本。撤销后，旧任务不能覆盖新材料。业务会话随快照保存，与[离线业务内容](#离线缓存与恢复)分开管理。

### 连接错误语义

- 明确主会话失效撤销对应槽位并按 L0a → L0b → `AuthNeedsInteraction` 降级；超时、网络故障或暂不可用不撤销有效会话。主会话修订冲突返回安全错误并丢弃旧内存状态。
- L2 业务材料被拒时仅清理匹配的子系统材料并允许安全重连一次，不重发已跨 POST 边界的非幂等写入。
- 原地重认证绑定当前本机账号，结束时释放表单密码和验证码引用；明确密码拒绝时仅清除仍与本次尝试相符的保险箱记录。

## 路由策略

### 概念

Core `RoutingEngine` 负责纯 `Auto` 软路由决策、校园网网关探测、`RouteHint` 维护及基于纯内存 15 分钟 TTL 的 `DomainRoutes` 回退记录。宿主与常规 CLI 不暴露路线策略配置或切换 UI，仅在诊断深处提供手动重置入口。核心实现以 [Core 配置](../../crates/ubaa_core/src/config.rs)、[路由引擎](../../crates/ubaa_core/src/routing/mod.rs)、[域名表](../../crates/ubaa_core/src/routing/domains.rs)和[路由门面](../../crates/ubaa_core/src/facade/routing.rs)为准。

### 不变量

- **生产全线纯 `Auto` 软路由。** 废除显式路线策略选择与 `domain_routes.json` 落盘；`RouteHint` 以无锁原子变量维护进程内提示（`PreferDirect | PreferWebVpn`）。仅 `tools/core_live`（内部 `route_pin`）和 `tools/bhpan_publish`（固定 Direct）使用明确路线。网关探测仅在 500ms 预算内做校园网关私网 TCP 建连，不发 HTTP/TLS 或认证材料。

### 校外域名配置

- **直连独占名单（`DIRECT_ONLY_DOMAINS`）**：严禁路由至 WebVPN，校外不可达时明确报错：
  - `space.lib.buaa.edu.cn`（图书馆借阅）；
  - `bhpan.buaa.edu.cn` 及云盘动态预签名对象传输地址；
  - 杭州校区直连域：`10.60.0.100`（网费）、`hzsso.buaa.edu.cn`（SSO）、`221.12.169.12`（校园卡）、`hzsm.buaa.edu.cn`（场馆）。
- **校外直接走 WebVPN 名单（`DOMAIN_POLICIES` 中的 `DomainRoutePolicy::OffCampusWebvpn` 条目，由 `off_campus_prefers_webvpn` 判定）**：`RouteHint == PreferWebVpn` 或网关判定为 `OffCampus` 时，已知内网域名（`print.lib.buaa.edu.cn`、`judge.buaa.edu.cn`、`iclass.buaa.edu.cn`、`i.buaa.edu.cn`、`10.212.28.38`（`health_cloud`）、`icw.buaa.edu.cn`、`chaxun.icw.buaa.edu.cn`）直接选用 WebVPN。校准后 `uc.buaa.edu.cn` 与 `resource.msa.buaa.edu.cn` 均归入 `Auto`（前者校外直连 `user.info` 可达，后者校外直连可达且不加入 `SpocClassroom` 目标列表）。依据见[认证对照](../protocol/parity/auth-session.md#2026-12-29-域名软路由校准精准回退记忆与-30-秒读超时)与[当前借阅与续借](../protocol/parity/campus.md#当前借阅与续借)。
- **15 分钟纯内存 `DomainRoutes` 与零字节/69 字节切换红线**：名单外域名直连尝试中，仅在以下两种情况允许切至 WebVPN：
  1. **零字节建连失败**：`direct_fast_http` 1.5s TCP Connect Timeout、`ECONNREFUSED` 或 DNS 失败（请求负载尚未写出）；
  2. **明确 69 字节校园网拦截页**（`Direct` 2xx、`body.len() <= 1024` 且去空白等于 `<html><body><h1>请在校园网环境下访问</h1></body></html>`）。
  TCP 负载字节写出后的读取超时**严禁**切换路线重发（`ClientProfile::ORDINARY` 读超时与 Linux/Android/Fuchsia `tcp_user_timeout` 为 30s，`connect_timeout` 为 8s，`fast_connect` 为 1500ms）。回退确认可用后仅将实际发生 Direct 失败的域名 `(fallback_domain, now + 900s)` 写入纯内存 `DomainRoutes`，不记录整条调用链触达的所有域名。
- **网络变化与手动重置**：`on_network_changed` 更新连接池并发起 500ms 网关探测；探测为 `Campus` 时切 `PreferDirect` 并清空 `DomainRoutes`。`reset_network_routing()` 推进路由代次、重置连接池、清空 `DomainRoutes` 并重探网关，绑定旧路由代次的准备句柄需重新取得。
- **写入路线边界**：非 `DIRECT_ONLY` 写操作仅在 `CommandExecutor` 命令入口级遇到上述零字节失败或 69 字节拦截页时整条命令切至 WebVPN 重建执行（含重取会话绑定 Token）；POST 进入传输层后固定 `retry::never()`，绝不跨路重发。

### 校园网限定提示页

- Direct 的成功 HTTP 响应只有匹配精确、短小的“请在校园网环境下访问”单标题页，才归为 `campus_network_required`；普通业务 HTML 与 WebVPN 同页不套用此分支。Auto 读取和命令入口级写前探测按上述规则切 WebVPN；`DIRECT_ONLY` 或显式 `route_pin` 直接报错。依据：2026-11-20 Android 诊断观察到分时段 69 字节拦截页。

## 离线缓存与恢复

### 概念

Core 通过 [Repository](../../crates/ubaa_core/src/repository/) 统一读取持久缓存和有界内存缓存。宿主通过[离线 facade](../../crates/ubaa_core/src/facade/offline.rs)绑定账号，管理[平台安全材料](../../packages/ubaa_app/lib/src/platform/local_account_store.dart)和恢复许可。

### v3 目录与密钥

[AccountPaths](../../crates/ubaa_core/src/internal/account.rs) 只接受 32 位小写十六进制的随机账号标识。文件按需创建，目录名不使用学号或路线。

```text
<config_dir>/
  app_service.sqlite3
  accounts/<32-hex>/
    session.enc
    cache.sqlite
    user.sqlite
    ai.sqlite
    agenda_sync/
    notification-grant.enc
    .notification-grant.lock
    notifications.sqlite
```

[安装级应用服务库](../../crates/ubaa_core/src/app_service/sqlite.rs)以 WAL 模式读写，独立于各账号。核验最低支持版本时，`UpdateGate::open` 经 `open_gate_read_only` 只读打开已有库，缺库返回 `None`，不建库、不迁移。`agenda_sync/` 仅用于日程同步临时文件。

[AccountKey](../../crates/ubaa_core/src/internal/crypto.rs) 是每个账号独立的 32 字节主密钥。HKDF-SHA256 使用盐 `ubaa.account.v3.hkdf` 和不同用途标签，分别派生 `Session`、`UserPrivate`、`Ai`、`Cache`、`Notifications` 五个域的密钥。AES-256-GCM 封装依次为版本字节 `0x01`、12 字节随机 nonce、密文和 16 字节认证标签。附加认证数据（AAD）由读取方按目标位置重建，密文不能跨账号、用途或记录替换。会话的 AAD 为 `ubaa.session.v3`、一个零字节和账号标识，解密后还要核对快照中的账号。

### 账号数据与清理范围

- [UserDb](../../crates/ubaa_core/src/sync/store/) 管理 `user.sqlite`。`account_meta` 记录邮箱绑定代次等账号元数据，`agenda_*` 保存日程与日程同步状态，`sync_*` 保存设备身份、同步开关、域状态、游标和待确认操作。
- `account_values` 按域和键保存配置及版本。`PrivatePreferences` 的值使用 `UserPrivate` 域加密，AAD 绑定账号、域和键。`SecretsVault` 只记材料是否存在。普通偏好和本机日程以明文存储。`grade_baselines` 使用同一私有域按账号、表名、培养层次和学期认证正文，在同一事务中读取旧基线并写入新基线。
- [助手历史库](../../crates/ubaa_ai/src/history.rs)对 `ai.sqlite` 中的会话标题、问答、回合本地元数据和个人记忆等列使用 `Ai` 域加密，AAD 绑定账号、列名和记录 ID。`vault_id` 隔离不同同步保险库的历史分块。清除账号目录前，`History::close_account` 撤销已有句柄及其副本的访问权并释放连接。
- 普通清缓存只淘汰可再取得的内容。普通退出保留账号映射、主密钥、日程、导入课表、成绩基线和希冀课程关联设置，同时立即吊销并清理 `notification-grant.enc` 与 `notifications.sqlite`。显式清除账号数据时，`clear_account_data` 只删除指定账号目录。

### 后台通知轮询

[BackgroundPollRunner](../../crates/ubaa_core/src/notifications/mod.rs) 在独立无头轮询中仅消费由平台安全存储保护的独立密钥解封后的 `NotificationGrant` 内存字节，绝不打开前台 `user.sqlite`、`session.enc` 或 `flutter_secure_storage`：

- **跨进程锁与授权校验**：短临界区文件锁 `.notification-grant.lock` 仅包裹授权校验与本地提交（网络请求期间绝不持锁），校验 `grant_generation` 单调性与磁盘 `notification-grant.enc` 的 SHA-256 摘要，并受安装级只读 `UpdateGate` 约束（强制更新生效时返回 `blocked_update_required`）。
- **隔离加密通知库（schema v2）**：`accounts/<id>/notifications.sqlite`（WAL、`busy_timeout=3000`、`secure_delete=1`、`PRAGMA user_version=2`）使用授权包携带的 32 字节专用密钥经 HKDF `Notifications` 域派生的 `AccountCipher` 加密所有轮询水位、待投递队列与待消费前台事件，单事务提交水位与投递记录；宿主展示成功后调用 `ack_deliveries` 确认，防重不漏。v1 升级到 v2 时丢弃旧延迟标记队列并保留未领取的前台成绩事件。应用不内置夜间免打扰延迟投递或锁屏脱敏开关，锁屏隐私交由操作系统原生能力（Android `VISIBILITY_PRIVATE` + 通用 `publicVersion`、iOS `UNNotificationCategory.hiddenPreviewsBodyPlaceholder`、HarmonyOS 系统通知设置）。
- **零 SSO 与普通 SSO 来源**：校园邮箱（直连 IMAP 明确上界增量查询，支持本机别名与 `mail_muted_senders` 静音发件人过滤，`AUTHENTICATIONFAILED` 立即熔断）与宿舍低电量（独立公开电表读取，失败绝不当 0 度，按阈值 + `1.0 kWh` 回差重新武装提醒，30 天绑定过期暂停）不触发 SSO；普通 SSO 来源（`SsoPollGrant`，默认开启，仅在授予系统通知权限且持有有效学校凭据时下发）以 `BackgroundIsolated` 跳过 i 北航检查成绩与 SPOC/希冀新作业（仅在扫描完整时推进基线），遇认证拒绝启动 24 小时熔断器。
- **前台成绩合并与撤销**：后台发现的新成绩写入 `pending_foreground_events`，前台经 `consume_background_grade_events` 一次性合并入 `user.sqlite::grade_baselines` 并返回未读 `GradeScoreNotice`；关闭、退登、切号或清除账号时经 `revoke_notification_storage` 加锁删除 `notification-grant.enc` 及 `notifications.sqlite`（含 `-wal`/`-shm`）。

### 不变量

- **缓存索引与载荷。** [cache.sqlite](../../crates/ubaa_core/src/cache/store/) 使用 SQLite schema v10。`meta` 保存库标识、代次、修订号、变更序号及激活状态。`entries` 以明文 SQL 字段索引完整查询键、范围、主题、过期时间、保留类别、访问时间和大小。查询键不含路线。所有 `payload` 统一使用 `Cache` 域认证加密，AAD 绑定账号与完整查询键。单条记录损坏只影响对应范围。未知版本拒绝打开，只有空库自动初始化。
- **内存缓存。** 实时空座、空场地、教室网格、博雅分页、云盘目录、云打印队列、iHome 配置与图书借阅等瞬态查询使用 `MemoryOnly`，不落 SQLite。
- **无锁 `ReadFence`、水位校验与 `QuerySingleflight`。** 读取前捕获 `ReadFence { database_id, account_epoch, started_seq }`。落盘时检查库标识、账号代次和激活状态。查询键及关联范围在 `scope_watermarks` 中的失效序号都不能晚于 `started_seq`。`repo.invalidate` 原子推进 `mutation_seq`、写水位、取消命中键的在途 `QuerySingleflight` 并触发静默重验。
- **子作用域合并与自驱动扫描。** 聚合资源（`JudgeSummaries`、`CampusMetrics`）采用子作用域合并：成功项覆盖对应子项，失败项保留旧缓存值并记录 `failed_subscopes`。SPOC、希冀（跨课串行、同课内 `buffer_unordered(4)` 禁 `3xx` 跟随、衰减 TTL `15m`/`6h`/`7d`）、评教与 20 周课表导入均由 Rust 自驱动并推流。阳光打卡非打卡期 `term_id` 为空视为合法 `Complete`。
- **缓存不可写与按需恢复。** 不缓存写意图、写资格、敏感位置、照片、锁码、原始响应和认证材料。L0a/L0b 失败时广播 `AuthNeedsInteraction`，保持已缓存页面可读。

### 同账号资料的连续展示

- 缓存资料保留学校已提供的展示值，不还原遮罩，不保存证件或登录材料。网络抖动与会话重建不清空同账号 UI 槽位，保留导航、筛选、滚动、分页与草稿；仅确认换号、退出或显式清理时销毁并重置 `ResourceStore`。
- 财务收入快照保留可选的部门名称、项目编号和项目名称，旧记录缺失时读取为 `null`。
- 报销款查询使用独立快照和缓存键，不与财务收入合并；旧收入记录无需迁移。对私记录保留凭证日期、凭证编号、分录编号、摘要、报销金额（学校网页错配将金额列写为“余额”）、对方单位、对方银行与交易状态，不保存对方账号或回单图片字段。

### 缓存错误语义

- 缓存缺失、密钥错误、损坏、版本不支持、资源忙和超限分别处理；格式不兼容只允许用户显式重建。保存失败不掩盖已取得的在线结果。
- 读取期间若账号代次改变或相关范围已失效，缓存层返回 `CacheError::Superseded`，旧结果不能回填。
- 写请求发后遵守[直接写入与发后不重试](flutter-bridge.md#6-写-intent)。

## 只读功能

### 概念

CLI、MCP 和 Bridge 通过 [Core 只读 facade](../../crates/ubaa_core/src/facade/read/) 查询学校信息。CLI 子命令与 MCP 工具共用[业务操作目录](../../crates/ubaa_cli/src/ops/)，统一认证使用独立的 MCP 定义。可用 `ubaa-cli schema [op_id]` 或 `ubaa-cli schema [工具名]` 查看对应参数和结果。

### 不变量

- **只读与路线所有权。** 宿主不经读取入口写入，不导入上游实现或构造 URL，不交付原始 HTML、签名或认证材料。研讨室锁码可用性与专用短期显示分离。
- **精确范围与来源。** 成功空结果须有有效响应依据；静态用途兜底标明来源。学业身份按门户在线身份分流，不用学号或缓存推断。成绩统计统一由 Core `domain/gpa.rs` 计算 BUAA GPA，无有效分母时保持未知。
- **账户指标与流量。** 独立指标互不影响，有效零值区别于缺失；新在线免费剩余含套餐。云盘剩余指标不授予云盘操作权限。
- **作业与校园服务。** 作业保留目标身份、完整度和未知提交状态。iHome 公开、本人、关注范围保持区分。
- **图书馆当前借阅。** `current_library_loans()` 通过独立 `library` 路线键服务待还图书页，对应命令为 `ubaa-cli library loans`；协议见[当前借阅与续借](../protocol/parity/campus.md#当前借阅与续借)。

### 财务收入

- 采用有证据的 WebVPN 路线，全部分页成功后才发布完整快照；人民币金额精确且区分空值和零；证件、银行账号、门户票据和 Token 不进入公开结果或缓存。接口见[财务 facade](../../crates/ubaa_core/src/facade/finance/)。
- 部门名称、项目编号、项目名称分别来自 `bmmc`、`xmbh`、`xmmc`，缺失为 `null`；详情展示并纳入搜索。
- 报销款查询独立按页读取全历史完整范围，分页完整性由同页及跨页 `tableCount` 恒定与连续行号 `rn`（`1..=tableCount`）控制，持久记录 ID 采用 `lybh:pznm:flbh:fflsh` 四段式复合键（碰撞组内按确定性字段稳定排序追加 `#序号` 消歧）。报销金额不计入学生收入的应发、实发或税额。报销总计与月度小计只累计交易成功且金额已知的记录。没有可计入的金额时显示“—”。

### 部分读取

- 网络失败可按[路由策略](#路由策略)恢复只读操作；权限、业务拒绝、上游结构变化和解析错误分别上报。
- CLI JSON 中评教待评与希冀作业在部分读取时仍输出已成功条目，错误信息随结果返回；评教提交继续要求完整本次读取及逐课程资格。

## 日程

### 概念

Core 管理本机事项、重复展开、学校事项投影、本机覆盖、范围导出和云盘同步，通过 [Core facade](../../crates/ubaa_core/src/facade/agenda/) 和 [Bridge](../../crates/ubaa_flutter_bridge/src/api/agenda/) 访问。实现见 [Core 日程](../../crates/ubaa_core/src/agenda/)、[Dart 日程](../../packages/ubaa_app/lib/src/domain/agenda/)和[同步实现](../../crates/ubaa_core/src/facade/agenda_sync/)。产品取舍见[日程设计](../design/agenda.md)。

### App 日程命令

查询、修改、清除和范围导出均为本机操作；仅显式同步访问云盘。命令签名见[命令定义](../../crates/ubaa_cli/src/ops/agenda.rs)，机器输出以 `ubaa-cli schema` 为准。

### 不变量

- **校园时间与稳定身份。** 按 `Asia/Shanghai` 解释校园日期，查询与全天事件结束边界排他；发生移动后完成和删除仍使用原发生身份。教学周以学期第一周为基准，持久化采用标准重复规则；展开超上限整体失败。

### 持久化与修改

- **日程与用户数据共用账号库。** 本机事项和覆盖分别存于 `user.sqlite` 的 `agenda_items` 和 `agenda_overlays`，按账号隔离、跨路线共享。日程正文采用明文 JSON。禁止扫描或认领其他账号的库，损坏或版本不支持时不自动重建。缓存清除、重建及普通退出均保留日程。
- **关闭先撤销，再收尾。** 退出、换号或重建立即撤销旧代次的新访问，等待已交后端的写入收尾后才释放并重开；失败写入不自动重试。

### 学校投影与合并查询

- 仅消费同账号已取得的学校结果，保留来源、观察时间、覆盖范围与缺口，不用本机覆盖改写学校状态。缓存不可用时本机日程仍可查询。
- 选课冲突只作提醒：按左闭右开严格相交比较，首尾相接不冲突；排除隐藏、已完成、同已选课或缺失时段的事项。

### 跨设备同步

- **不可变发布与完整拉取。** 各设备按持久身份和发布序号创建独立快照，不覆盖共同文件。完整遍历目录并读取选定正文后原子合并；同版本不同内容拒绝合并。自动同步默认关闭，只读拉取不授予写许可。启用确认绑定账号、客户端及策略（Auto/Direct 均用云盘直连，显式 WebVPN 不允许启用）。见[日程对照](../protocol/parity/agenda.md)。
- **先登记尝试，再发送。** 每账号唯一在途尝试，未知结果在下次同步时按完整目录对账：存在同发布身份、对象标识匹配且正文一致则收敛；远端确认不存在则解除挂起；本地已清除正文且远端有旧文件则保持未决。清除本机不删云端、不重置序号。

### RFC 5545 范围快照导出

- 使用本机一致日程快照及同账号已有学校缓存，不在线刷新。每次重复发生独立导出且身份稳定，不承诺导回重复系列；未知时段跳过并报告数量，预算不足或缓存失败不退化成不完整文件。

### 日程错误语义

本机日程 JSON 操作报告 `agenda_busy`、`agenda_capacity`、`agenda_unavailable`、`agenda_unsupported_version` 和 `agenda_corrupt`（退出码 7）。旧代次返回 `superseded` 仅表示结果不可交付，不证明后端写入未提交。

## 北航云盘

### 概念

GUI、App 命令和日程同步复用 Core 的云盘认证、目录、分享、文件管理与传输能力；未取得来源依据的全文检索、在线编辑、版本修改、预览和持久断点续传不作为可用能力。实现见[云盘 facade](../../crates/ubaa_core/src/facade/bhpan/)、[领域类型](../../crates/ubaa_core/src/domain/bhpan/)、[Bridge API](../../crates/ubaa_flutter_bridge/src/api/bhpan/)和[命令定义](../../crates/ubaa_cli/src/ops/bhpan.rs)，证据见[云盘对照](../protocol/parity/bhpan.md)。

### 不变量

- **作用域独立。** 个人授权绑定当前账号和实际路线；分享授权绑定特定分享及后代对象，不能回退为个人 Token。分享密码留在 Core，只有用户明确请求的分享链接进入专用输出。
- **句柄与路线绑定。** 对象、确认及传输由 Core 以不透明句柄绑定客户端、账号、实际路线、会话和用途。只开放已有证据的 Direct 能力；WebVPN 未验证，不将网页回退用于文件和对象传输。
- **只用当次传输授权。** 动态 HTTPS 地址与对象存储头来自当次响应，由 Core 校验并消费；对象传输隔离学校 Cookie、个人和分享 Bearer，不接受宿主任意地址、不跟重定向。
- **分阶段发送。** GUI 宿主对永久删除、移入回收站和取消分享分别要求用户确认。CLI 和 MCP 不进行交互式确认。所有入口的写入都绑定当前目标与实际路线，每个可能产生效果的阶段至多发送一次。批次逐项交付，结果未知时停止后续写入。
- **本机交付。** 只缓存允许的元数据，不保存授权、写资格或传输正文。文件目的地由用户明确选择，既有同名文件不被隐式覆盖。

### 云盘错误语义

- 认证不足与分享过期使用各自恢复入口。权限拒绝、同名冲突、目标变化、范围不完整、协议变化和本机文件故障分别呈现。
- 区分发送前拒绝、确定业务拒绝、确定成功与 `outcome_unknown`。可能已发送但无法证明结果时不自动重发，只在原授权、原路线及原目标上只读核对。
