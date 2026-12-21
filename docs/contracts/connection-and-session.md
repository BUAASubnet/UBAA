# 连接与会话合同

## 概念

Core `TransportHub`、`RequestContext` 与三级单飞 `AuthTree` 负责 Direct/WebVPN 地址转换、物理隔离的连接池与 CookieJar、主会话 CAS 持久化以及按业务域隔离的子系统会话。宿主调用 facade，不操作会话文件或业务令牌。实现以[传输中枢与上下文](../../crates/ubaa_core/src/transport/)、[三级认证树](../../crates/ubaa_core/src/auth/tree.rs)、[连接与地址校验](../../crates/ubaa_core/src/connection.rs)、[地址转换](../../crates/ubaa_core/src/connection_codec.rs)及[会话模块](../../crates/ubaa_core/src/session/)为准；网络变化监听以 [LocalNetworkMonitor](../../packages/ubaa_app/lib/src/platform/infrastructure/network_monitor.dart) 为准。学校协议依据见[认证对照](../protocol/parity/auth-session.md)。

## 不变量

- **无 `&mut` 共享 `TransportHub` 与栈上 `RequestContext`。** `TransportHub` 以不可变 `&self` 持有 `direct_http`（普通池 / 1.5s 快连池 / `retry::never()` 写池）、`webvpn_http`（普通池 / `retry::never()` 写池）及 `ibuaa_http`（公网直连池），并维护两条严格物理隔离的 `RwLock<CookieJar>`（`direct_jar` / `webvpn_jar`）。Cookie、会话与连接池均不跨路线共享。每次请求的临时观测状态（`reached_domains`、`network_failure_domain`、`cancellation` 等）全部栈上分配于 `RequestContext`，彻底消除全局可变 `ClientRuntime` 互斥锁。TLS 校验在所有通道始终强制开启。
- **跨平台网络监听收敛与防抖。** `LocalNetworkMonitor` 对全平台网络接口集合去重：接口集合变为空时取消防抖定时器并 **0ms** 立即收敛发布 `offline = true`；从离线恢复或切换非空接口时采用 **800ms** 防抖迟滞后发布 `online = true`，通知 Core 调用 `reset_connections()` 刷新底层失效套接字并按 SWR 重验当前可见超期槽位，不取消健康在途请求。
- **`AuthTree`（L0 → L1 → L2 单飞凭证树）。**
  - **L0a（`IbuaaCoordinator`）**：通过 `ibuaa_http` 公网直连，优先使用本机加密原生票据（`TicketStore`）静默换取 CAS TGT/ST 并桥接进入 L1，全程无需用户感知。
  - **L0b（单向事件流 + 5s `oneshot` + `zeroize`）**：仅当 L0a 不可用或被拒时，在 L0 单飞锁内生成唯一 `request_id`、挂载 **5 秒硬超时**的 `tokio::sync::oneshot` 并向宿主单向推送 `CoreEvent::RequestL0bCredential`；宿主仅在允许自动登录时从 `CredentialVault` 读取密码并调正向 FFI `supply_l0b_credential`（移入 `Zeroizing<String>` 并在 SSO POST 后立刻清零，绝不长驻 Rust 堆或磁盘），否则调 `decline_l0b_credential`。5 秒超时、拒绝、验证码或密码错误立即释放 L0 锁、进入人工登录冷却并广播 `AuthNeedsInteraction`，**保留已缓存页面可读，绝不踢回登录页**。
  - **L1（双路线独立 `SingleflightGate`）**：`direct_gate` 与 `webvpn_gate` 完全独立，各自持有 `AsyncMutex<()>` 与 `auth_gen: AtomicU64`。并发 401 时仅首位入栅栏者执行一次重认证并推进 `auth_gen`，其余等待者比对 `auth_gen > observed_gen` 后直接跳过重登并重放请求（零惊群）。一条路线登录或阻塞互不打断另一条路线。
  - **L2（14 个子系统独立 `SubsystemGate`）**：为 `Byxt`、`Portal`、`Spoc`、`Judge`、`Ygdk`、`Bykc`、`Cgyy`、`HzCgyy`、`Bhpan`、`Libbook`、`Ihome`、`Finance`、`HealthCloud`、`CloudPrint` 分别配置独立的 `AsyncMutex<()>` 与 `version: AtomicU64`。其中 `Judge` L2 锁严格保护服务端 `currentCourse` 的串行 `select_course` 切换。
- **主会话双槽 CAS 与退出边界。** `DualSessionCoordinator` 在私有目录 `session.json` 中保留 Direct 与 WebVPN 两个独立槽位，通过版本比对单次 compare-exchange 原子落盘，兼容 GUI 与 CLI 双进程共享；密码、L0b 材料与业务令牌不进入主会话文件。退出按操作范围清理对应槽位并尝试远端注销，新会话发布前撤销对应旧撤销令牌。

### 业务会话缓存

- **准入与复用。** `BusinessSessionCache` 仅保存 Core 白名单内的有状态子系统业务材料，配合 L2 `SubsystemGate` 跨进程复用。播种前核验主会话账号与路线撤销令牌，在线更新成功才写回。
- **撤销与内容更新分开。** 失效事件在认领旧材料前产生墓碑；撤销轮换令牌，使在途旧任务不能回填。锁顺序为主会话在前、旁车在后，旁车内不反向拿锁。实现以[业务缓存实现](../../crates/ubaa_core/src/session/business_cache/)为准。业务缓存与面向用户的[离线业务内容](offline-cache-and-recovery.md)互相独立。

## 错误语义

- 明确的主会话失效撤销对应槽位并按 L0a → L0b → `AuthNeedsInteraction` 逐级降级；超时、网络故障或服务端暂不可用不撤销有效会话。主会话修订冲突返回安全错误并丢弃旧内存状态，不改动胜出快照。
- L2 业务材料被上游拒绝时仅清理匹配的子系统材料并允许按各自单飞/上限安全重连一次；不因此重发已跨 POST 边界的非幂等写入。
- 旁车读写失败只记录脱敏诊断，不妨碍在线结果、登录或注销。
- 原地重认证绑定当前本机账号。登录成功、进入验证码阶段或关闭重认证表单时，宿主释放表单里的密码和验证码引用。学校明确拒绝密码时，在本机材料事务内核对原账号代次和本次提交的密码，只清除仍与本次尝试相符的保险箱记录。
