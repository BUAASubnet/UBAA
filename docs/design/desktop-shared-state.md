# 桌面命令模式与共享账号

Windows、macOS 和 Linux 的图形界面、`ubaa-cli` 与 `ubaa-cli mcp serve` 在同一系统用户、同一资料目录下共用一个账号。终端命令无需启动图形界面。命令调用见[用户指南](../site/features/command.md)，平台入口见 [App 命令模式设计](app-command-mode.md)。

## 资料目录与升级

默认沿用图形界面已有的系统安全存储、随机账号标识和数据库。安全材料继续使用 `ubaa.material.v2.` 前缀。Linux 和 macOS 在当前目录尚不存在时兼容旧版图形界面目录。

| 平台 | 默认资料目录 | 系统安全存储 | 旧版独立 CLI 目录 |
|---|---|---|---|
| Windows | `%APPDATA%\cn.edu.ubaa\UBAA\UBAA` | 上一级目录的 `flutter_secure_storage.dat`，当前用户 DPAPI | `%APPDATA%\cn.edu.ubaa\ubaa-cli` |
| macOS | `~/Library/Application Support/cn.edu.ubaa/UBAA` | 登录钥匙串 `flutter_secure_storage_service` | `~/Library/Application Support/cn.edu.ubaa.cli` |
| Linux | `$XDG_DATA_HOME/cn.edu.ubaa/UBAA` | Secret Service `cn.edu.ubaa.secureStorage` | `$XDG_DATA_HOME/cn.edu.ubaa.cli` |

Linux 未设置 `XDG_DATA_HOME` 时使用 `~/.local/share`。同一系统用户的 Secret Service 条目使用固定的协调目录，防止不同进程因环境变量不同而绕过同一把锁。旧版独立 CLI 的数据不自动合并、覆盖或删除。用 `--config-dir` 或 `UBAA_CONFIG_DIR` 显式选择旧路径时，沿用旧密钥库和 `ubaa.cli.v1.` 前缀。其他自定义目录使用 `.ubaa-profile.v1` 的随机标识区分材料。

若旧图形端缺少账号索引，仅在本机只有一个旧日程库、旧业务会话归属与此次核验的账号一致，且业务缓存没有缺失密钥时复用。其他情况保留原文件，不自动合并或删除。

## 账号与安全边界

- `ubaa-runtime` 管理本机账号和安全材料。Core 管理 Direct、WebVPN 会话与业务会话。三种入口共用业务缓存、日程、邮箱绑定、校区选择、助手配置和历史。命令工具不提供读取保存的密码或模型密钥的接口。
- 命令登录默认登记可恢复的会话。`--remember-password` 和 `--auto-login` 分别控制保存密码和自动重新登录。图形界面的临时登录只允许当前客户端使用。
- 图形界面切号须经用户确认。命令切号需 `clear_previous=true`。清除账号数据需同时提交 `clear_data=true` 和 `confirm_clear=true`。先验证新身份，再按登录前捕获的账号版本提交。确认期间若另一个进程切号，旧操作失败。
- 普通退出撤销共享会话和邮箱绑定，保留账号标识、已记住的学校密码、校区偏好、业务缓存、助手数据与日程。确认清除后先删除对应账号的数据库与附属文件，再移除密钥。未完成的清除由下次打开时继续核对。图形界面根据上次记录的账号标识清理对应偏好。
- `materials.lock` 串行化安全材料变更。`account-generation.v1` 只用于阻止旧句柄读写，不能授予登录许可。Core 的短本地事务持共享锁，等待网络期间释放。命令和 MCP 通过 `changes.v1` 提醒图形界面重新读取安全存储与本地数据，窗口返回前台也会核对。常驻 MCP 在每次操作前重新绑定当前账号。
- 写请求交给传输层后遇到账号切换，先只读核对结果，不自动重发。跨设备日程同步仍使用北航云盘。

## 平台运行选择

| 平台 | 运行方式 |
|---|---|
| macOS | `UBAA --command` 在窗口与 GUI 单实例检查前通过 `execv` 运行包内 `ubaa-cli` |
| Windows | 控制台程序 `ubaa-cli.exe` 独立运行；`UBAA.exe --command` 在创建 GUI 互斥量前启动它并等待退出 |
| Linux | `UBAA --command` 在 GTK 初始化前执行同目录的 `ubaa-cli`。SSH 只需命令程序和系统运行库 |

各平台已验证与未验证的范围见[状态页](../project/status.md#功能与平台)。

macOS 分发、平台目录与旧材料连续性沿用已有决定，具体事实见[状态页](../project/status.md)和[决策记录](../protocol/decision-log.md)。不因平台入口调整而隐含迁移真实材料、签名或发布。

## 验收与证据边界

每个可验收场景使用固定候选和对应证据。涉及身份、并发、存储和跨语言边界的实现按 [AGENTS.md](../../AGENTS.md#验收)与[检查选择与完成条件](../development/setup-and-commands.md#检查选择与完成条件)执行检查及独立审查。

开发验证使用合成材料与 Mock 学校 HTTP，真实操作遵循 [来源对照与真实验证](../development/setup-and-commands.md#来源对照与真实验证)。运行证据与交接放私有 `.ubaa_local/`。
