# 桌面命令模式与独立运行边界

本文说明桌面命令入口（`ubaa-cli` / `ubaa-cli mcp`）与桌面 Flutter GUI 独立运行时的产品行为与平台存储边界。命令链路的技术细节见 [App 命令模式设计](app-command-mode.md)。

## 运行与存储隔离

- **完全独立**：macOS、Windows、Linux 上的桌面 Flutter GUI 与 `ubaa-cli` / `ubaa-cli mcp` 各自持有完全独立的数据目录、OS 密钥存储标识与本地 SQLite 数据库，不再跨进程共享账号状态、会话或文件锁。
  - **桌面 Flutter GUI**：全 6 端（含 macOS / Windows / Linux）统一走单一本机账号存储（`LocalAccountStateStore` + `flutter_secure_storage`）与进程内原子切号围栏（`AccountFence`）；macOS/Linux 自动兼容老版本遗留目录以保护既有明文日程库。
  - **独立 CLI / MCP**：默认目录为 macOS `~/Library/Application Support/cn.edu.ubaa.cli`、Linux `${XDG_DATA_HOME:-~/.local/share}/cn.edu.ubaa.cli`、Windows `%APPDATA%\cn.edu.ubaa\ubaa-cli`，并使用专属密钥服务名（`cn.edu.ubaa.cli.vault` / `vault.dpapi`）和 `ubaa.cli.v1.` 前缀；仅通过 `<cli_dir>/vault.lock` 串行化并发 `ubaa-cli` 与 `ubaa-cli mcp serve` 自身的密钥库写入。
- **独立交付与无图形运行**：`ubaa-cli` 随桌面应用交付但可独立运行，无需打开 App 窗口或常驻后台；Linux 额外支持无图形会话的 SSH 环境。
- **终端登录**　首次登录及人工验证均在交互终端完成。只有在本机明确记住密码后，同一配置的 CLI 和 MCP 才能自动使用该凭据，详见[本机授权和认证恢复](app-command-mode.md#本机授权和认证恢复)。
- **跨设备同步**：如需在多端同步自建日程，通过 Core 提供的北航云盘不可变快照同步（`agenda sync`）完成，而非跨进程共享本机库。

## 账号与安全边界

- 每个配置目录仅持有单个可选的 `owner`；`--config-dir` / `UBAA_CONFIG_DIR` 覆盖 CLI 业务目录并通过 `.ubaa-profile.v1` 隔离自定义目录在系统密钥库中的命名空间。
- 每个账号使用独立的加密会话文件 `session.enc` 和业务缓存 `cache.sqlite`，自建日程保存在 `user.sqlite` 的明文日程表中。普通登出保留日程，显式清除账号数据时删除该账号的目录和密钥。详见[账号数据与清理范围](../contracts/core-and-session.md#账号数据与清理范围)。
- 学校写操作保留准备资格、显式确认与结果未知后的只读核对，不自动重试。
- 已发送的学校写请求按未知结果规则收尾，不因恢复会话自动重放。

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
