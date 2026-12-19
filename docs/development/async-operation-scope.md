# Dart 异步任务与并发失效防护

本文供维护 Dart 应用层和跨层写入/缓存协调的贡献者查阅，说明异步任务如何在账号切换、退出登录、页面并发刷新及双进程落盘时防止旧结果污染当前状态。底层架构以 [ADR 0011](../adr/0011-network-architecture-v2.md) 为准（已废除旧 `AsyncOperationScope.capture`、`SessionScope` 与手动路线切换代次）。

## 现行失效防护机制

| 维度 | 现行组件 | 防护方式 |
|---|---|---|
| 账号与单槽客户端 | `AppSession`（[`app_session.dart`](../../packages/ubaa_app/lib/src/session/app_session.dart)）与 [`AuthenticatedSession`](../../packages/ubaa_app/lib/src/session/authenticated_session.dart) | 每次登录或启动恢复都创建新的会话、客户端和资源仓库。退出时旧会话停止接收操作，等待关键写入结束后释放资源。原地重认证沿用当前会话 |
| 业务与动态槽位 | `ResourceSlot`（[`resource_slot.dart`](../../packages/ubaa_app/lib/src/store/resource_slot.dart)）与 `DynamicSlotRegistry` | 每次刷新或查询递增槽位请求令牌（generation）并取消旧请求逻辑；晚到响应或失败在令牌不匹配时丢弃，不覆盖较新结果 |
| 交互与认证恢复 | `LoginContext`（[`login_context.dart`](../../packages/ubaa_app/lib/src/session/login_context.dart)） | 局部 `isCurrent()` 与状态流代次确保并发认证或登录页中途取消/退出时，旧流程不接管或推进新登录态 |
| Core 缓存与双进程 | Rust `ReadFence` 与 SQLite `control.mutation_seq`（[`commit.rs`](../../crates/ubaa_core/src/cache/store/commit.rs)） | 在读后写盘事务内复核账号、代次和写入水位；写操作调用 `repo.invalidate` 推进 `mutation_seq`，GUI 前台通过 `check_mutation_seq()` 同步 CLI 写入 |

## 核心约束

- 在异步 `await` 恢复后，涉及更新 `ResourceStore` 槽位、发布 `AppSession` 状态或调用本地存储清理前，必须确认所属会话仍有效，涉及缓存刷新时还要核对请求令牌；切号或退出后，已销毁的旧会话不得修改后来账号的槽位、缓存或安全存储。
- 生产全线采用纯 `Auto` 软路由，无手动切换路线操作，因此不再以路线切换代次隔离 UI 状态；若用户触发「重置网络连接与路由状态」，仅重置传输池与内存域名表，由槽位正常刷新机制更新数据。
- 写入前位置、照片等平台能力异步获取期间若会话失效或页面销毁，必须取消后续写入提交；不可逆写入发后不自动重试，结果同步依赖 Core `repo.invalidate` 与 `ResourceUpdated` 事件。

## 回归测试组织

并发交错与跨账号隔离回归分别由应用层与 Core 覆盖：

- `packages/ubaa_app/test/session/account_isolation_test.dart` 与 `resource_updated_isolation_regression_test.dart`：覆盖退出、切号与事件隔离期间迟到异步任务的拦截。
- `packages/ubaa_app/test/store/resource_store_test.dart` 与 `dynamic_eviction_test.dart`：覆盖槽位并发刷新、取消与动态槽位淘汰。
- `crates/ubaa_core/src/cache/store/` 相关事务与 `ReadFence` 单测：覆盖过期读取不覆盖新写入或已失效槽位。
