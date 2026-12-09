# 离线缓存与恢复合同

## 概念

Core 持有统一仓储 `Repository`（SQLite v9 加密持久化 + `MemoryOnlyStore` 有界内存缓存）与本地读取票据；平台持有私有目录、随机账号索引和安全密钥；GUI、命令及 Bridge 只消费稳定投影与事件推流。数据与接口以 [Core 缓存](../../crates/ubaa_core/src/cache/)、[Core 仓储](../../crates/ubaa_core/src/repository/)、[离线 facade](../../crates/ubaa_core/src/facade/offline.rs)、[Dart 会话](../../packages/ubaa_app/lib/src/session/)、[Dart 资源存储](../../packages/ubaa_app/lib/src/store/) 和[平台账号材料](../../packages/ubaa_platform/lib/src/material/)为准。业务缓存不存储主会话与业务令牌，[日程](agenda.md)亦独立存储。

## 不变量

课程中心从已导入的整学期课表读取排课。SPOC 课程列表只放在内存中。希冀课程关联覆盖属于加密载荷白名单，只保存本账号在指定学期取消关联的希冀课程编号。恢复关联删除该编号；退出并清除账号时一起删除。见[本地操作对照](../protocol/parity/offline-cache.md#课程中心希冀关联覆盖与已导入课表合同-86)。

- **账号和安全材料。** GUI 与命令共用稳定的随机账号别名，不用学号、遮罩或显示姓名推断账号。业务正文和敏感查询条件使用账号密钥认证加密，与密码分开保存；不能降级明文、固定密钥或为旧库自动补替代密钥。退出或普通清缓存保留账号映射、原密钥和用户不可再生配置，不连带清除日程。只有身份明确且允许恢复的本机账号可从启动经 `BridgeBootstrapSnapshot` 同步预填进入首页，索引或安全材料异常时保留原材料并安全回退登录页。
- **SQLite v9 四表结构与双模式存储。** 业务库升级至 `CACHE_SCHEMA_VERSION = 9`，废除旧 `requests` 锁表与 `readback_hints` 表，改为职责清晰的四张表：
  1. `control(id=1, body)`：加密记录 `{ schema_version: 9, database_id, account_epoch, mutation_seq, active, generation }`；
  2. `user_state(key, body)`：**非淘汰、普通 `clear()` 不误删**的用户配置与基线（`JudgeLinkOverrides`、`GradeScoreBaseline`、`ImportedSchedules`），仅在“退出并清除账号”时删除；
  3. `entries(key, body, accessed)`：可淘汰业务缓存，键为使用账号 32 字节 `CacheKey` 对序列化后的 `(account_alias, query_key)` 计算的 HMAC 索引（不含 `route`）；
  4. `scope_watermarks(key, invalidated_seq)`：记录写操作或显式清理推进后的范围失效水位。
  实时空座/空场地/教室网格、博雅浏览分页、云盘目录、云打印队列、iHome 配置与图书借阅等瞬态查询在客户端/仓储层归入 `MemoryOnly` 策略，不写入加密 SQLite。
- **v8 → v9 原子抢救迁移。** 打开旧 v8 库时，在 `Immediate` 写事务内二次核对 `PRAGMA user_version == 8`，保留 v8 `control` 的 `active`、`epoch` 与 `database_id`（绝不重新激活已停用数据库），只读扫描 v8 `entries` 抢救全部历史学期的 `JudgeLinkOverrides`、`GradeScoreBaseline` 与 `ImportedSchedules` 写入 `user_state`，再重建四表并 `VACUUM`；明文 `agenda` 库、随机账号别名与 AES-GCM 密钥全程不动。
- **无锁 `ReadFence`、水位校验与 `QuerySingleflight`。** 读取前以轻量的 `ReadFence { database_id, account_epoch, started_seq }` 捕获当前基准，无需写入锁表。落盘提交校验：① `active` 为真且 `database_id` / `account_epoch` 匹配；② `fence.started_seq >= scope_watermarks[key]`（彻底拦截写前慢读覆盖写后缓存）。进程内同 `(account, query_key)` 通过 `QuerySingleflight` 合并；`repo.invalidate` 原子推进 `control.mutation_seq`、写入 `scope_watermarks`、取消命中键的在途 `QuerySingleflight` 并触发静默重验。GUI 前台切回时经 `check_mutation_seq()` 比对水位，自动重载 CLI 写入影响的本地槽位。
- **子作用域合并与自驱动扫描。** 完整成功或有依据的空结果替换单实体记录；对于多课程/多指标聚合资源（如 `JudgeSummaries`、`CampusMetrics`），采用**子作用域合并（Sub-scope Merge）**：成功子项覆盖旧记录对应子项，失败子项保留旧缓存值并推进 `fetched_at`，仅在元数据记录 `failed_subscopes` 供二级详情展示，绝不因单门课程超时而用 `complete: false` 锁死整份真值。SPOC、希冀（跨课串行、同课内 `buffer_unordered(4)` 禁 `3xx` 自动跟随、分段衰减 TTL `15m`/`6h`/`7d`）、评教与 20 周课表导入均由 Rust 自驱动并通过 `StreamSink` 推流（无缓存时首包立返 + 800ms 节流合并；已有缓存时静默攒完一次性原子替换）。阳光打卡非打卡期 `term_id` 为空视为合法 `Complete`，研讨室不再把未翻页的 `2..N` 页视作缺口。
- **缓存不可写与按需恢复。** 缓存不保存写意图、写资格、敏感位置、照片、锁码、原始响应和认证材料。L0a 静默换票或 L0b 5 秒单向事件回填失败时广播 `AuthNeedsInteraction`，**保留已缓存页面可读，绝不踢回登录页**；恢复联网后仅重置底层连接并按 SWR `staleTime` 重验当前可见超期槽位。

### 同账号资料的连续展示

- **展示独立于认证。** 缓存资料保留学校已提供的展示值，不还原遮罩，不保存证件或登录材料。网络抖动与会话重建不清空同账号 UI 槽位，页面保留导航、筛选、滚动、分页与草稿，待新快照到达后原子替换；仅确认换号、退出或显式清理时销毁并重置 `ResourceStore`。
- **财务旧记录兼容。** 财务收入快照保留可选的部门名称、项目编号和项目名称。旧记录缺少这些字段时仍可读取，缺失值为 `null`。

## 错误语义

- 缓存缺失、不可用、密钥错误、损坏、版本不支持、资源忙和超限分别处理；格式不兼容只允许用户显式重建。允许时继续在线只读，保存失败不能掩盖已取得的在线业务结果。清除失败保留原句柄和内容；清除成功后的压缩失败单独报告，不声称已经回收磁盘空间。
- 过期 `ReadFence` 或被 `scope_watermarks` 拦截的迟到提交**静默收敛**，不向 UI 返回错误，也不伪造 `complete: false`。
- 网络与暂态上游失败保留当前账号和可用页面。会话确实失效且无法由 L0a/L0b 恢复时通知人工登录；后台不无限弹验证码或重试非幂等写入。写请求发后遵守[直接写入与发后不重试](flutter-bridge.md#6-写-intent)。
