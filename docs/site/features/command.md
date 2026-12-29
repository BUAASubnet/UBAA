---
description: 在终端使用 UBAA 桌面版附带的 ubaa-cli 命令查询校园信息、办理校园业务和管理本机日程。
---

# 桌面命令模式

本页帮你在终端里使用 UBAA：找到 `ubaa-cli` 命令、完成常用查询，以及在脚本中安全地调用。

`ubaa-cli` 可以查询校园信息、办理校园业务和管理本机日程。同一系统用户下，桌面图形界面、命令行和 MCP 默认共用账号、登录会话和本机数据。已有可恢复的登录时，无需再次输入密码。

## 找到命令

Windows、macOS 和 Linux 的官方安装包都附带 `ubaa-cli`，不需要另外下载，见[下载 UBAA](/download)。命令与图形应用来自同一个安装包，版本始终一致。

| 平台 | 命令位置 | 加入 PATH 的方式 |
| --- | --- | --- |
| Windows | 安装目录中的 `ubaa-cli.exe`，默认在 `%LOCALAPPDATA%\Programs\UBAA` | 把安装目录加入 PATH，或直接运行完整路径 |
| macOS | `UBAA.app/Contents/MacOS/ubaa-cli` | 把该文件链接到 PATH 中的目录，或使用下面的脚本 |
| Linux | 解压目录 `bundle/` 中的 `ubaa-cli` | 把它链接到 PATH 中的目录 |

三端的 `ubaa-cli` 都可以独立运行，无需启动图形界面。也可以在应用主程序后加 `--command`，例如 `./UBAA --command --help`。Windows 脚本请直接调用 `ubaa-cli.exe`，便于等待命令结束并读取退出码。

macOS 可以在 PATH 中的目录创建名为 `ubaa-cli` 的脚本，路径改为实际安装位置，再添加执行权限：

```sh
#!/bin/sh
exec "/Applications/UBAA.app/Contents/MacOS/UBAA" --command "$@"
```

## 常用查询

```bash
ubaa-cli --help
ubaa-cli auth login --username YOUR_USERNAME --password-stdin
ubaa-cli auth status
ubaa-cli schedule terms
ubaa-cli grades list --term 2025-2026-1
ubaa-cli finance incomes
ubaa-cli finance reimbursements
ubaa-cli dormitory info
ubaa-cli dormitory electricity
ubaa-cli agenda list --from 2026-11-01 --to 2026-11-08
ubaa-cli agenda export --from 2026-11-01 --to 2026-11-08 --output-path ./agenda.ics
```

- 用 `--password-stdin` 从标准输入读取密码，避免把密码写进命令历史。命令登录默认保存会话。加 `--remember-password` 可将密码保存到系统安全存储，另加 `--auto-login` 才允许自动重新登录。图形界面未勾选“记住密码”的登录只在当前窗口有效。
- 切换账号会删除原账号的本机数据。图形界面会弹窗确认，命令登录需显式加 `--clear-previous`。未确认时保留原账号。
- `finance incomes` 查学生收入，`finance reimbursements` 查报销款，也可简写为 `finance reimburse`。核账时只合计成功且金额已知的报销款，和收入分开统计。财务记录不代表银行实际到账。
- `dormitory info` 仅查宿舍位置，`dormitory electricity` 查空调与照明电表的剩余电量、预估电费和单价（`dormitory` 可简写为 `dorm`，`electricity` 可简写为 `elec`）。
- 本机日程的查询和导出不请求学校服务。
- 关闭窗口或结束命令只释放当前进程。`ubaa-cli auth logout` 会让同一资料目录的所有入口退出，保留缓存、日程、助手资料、账号偏好和已记住的学校密码，清除邮箱绑定。
- **永久删除当前账号的本机数据**需要同时指定 `auth logout --clear-data --confirm-clear`。单独清空日程、业务缓存或解绑邮箱时，也必须为 `agenda clear`、`cache clear` 或 `mail auth clear` 加 `--confirm-clear`。这些操作不删除北航云盘备份。

## 接入本机 MCP 客户端 {#为本机-mcp-客户端授权}

在可信的客户端中选择标准流（stdio），命令填 `ubaa-cli` 或其完整路径，参数依次填 `mcp`、`serve`。客户端会启动 `ubaa-cli mcp serve`，无需配置端口或模型。

**MCP 客户端能执行与命令行相同的全部读写操作。** 例如，`ubaa_schedule_terms` 查询课表学期，`ubaa_mail_send` 直接发信。UBAA 不按功能分配权限，学校业务写入没有额外弹窗。只接入可信客户端，并检查它会向外部服务发送哪些资料。

MCP 切号需传 `clear_previous: true`。退出并清除账号需同时传 `clear_data: true` 和 `confirm_clear: true`。清空日程、清空缓存和解绑邮箱也需传 `confirm_clear: true`。这些参数由客户端提供。请让客户端先向你确认，再调用相应工具。

## 修改与脚本调用

运行 `ubaa-cli schema` 可离线查看 CLI JSON Schema v30 和全部核心读写操作。用操作 ID 或 MCP 工具名查看单项输入、输出和命令路径。

```bash
ubaa-cli schema agenda.list
ubaa-cli schema ubaa_agenda_list
ubaa-cli --json agenda list --input-json '{"from":"2026-11-01","to":"2026-11-08"}'
```

上例查询 11 月 1 日至 7 日的日程。也可以用 `--input 文件路径` 读取 JSON 对象，或用 `--input -` 从标准输入读取。单独指定的参数优先于 JSON 中的同名字段。

- 写入会直接执行。调用前用子命令的 `--help` 核对账号、目标和参数。
- 使用 `--json` 时同时检查退出码、`ok` 和业务结果。部分失败时，`data` 和 `error` 可以同时出现。
- CLI 和 MCP 都不会自动重试写入。若 CLI 返回的 `error.outcomeUnknown` 为 `true`，先查询记录核对结果，脚本不要自动重发。

## 资料目录

默认沿用桌面图形界面已有的账号和数据。同一资料目录里的登录凭据、校园邮箱、课表等业务缓存、自建日程、校区选择和助手资料归属于同一个账号。命令和 MCP 工具不会返回保存的学校密码、邮箱专用密码或模型 API 密钥。

升级前若单独用过命令行，旧目录会原样保留，程序不会自动合并或删除。可用 `ubaa-cli --config-dir <旧目录绝对路径> agenda unsynced` 查看旧资料中是否有未同步日程。Windows 的旧目录为 `%APPDATA%\cn.edu.ubaa\ubaa-cli`，macOS 为 `~/Library/Application Support/cn.edu.ubaa.cli`，Linux 为 `${XDG_DATA_HOME:-~/.local/share}/cn.edu.ubaa.cli`。请先把环境变量和主目录展开为绝对路径。

可用环境变量 `UBAA_CONFIG_DIR` 让不同入口使用指定的资料目录。命令行的 `--config-dir` 优先。不同目录分别登录和退出，在同一系统用户下并不构成权限隔离。

## 平台说明

通过 SSH 使用 Linux 命令时，可以只复制匹配系统和架构的 `bundle/ubaa-cli`，保留执行权限。目标机需要 libsecret 和 GLib 运行库，不需要图形会话。访问账号时，当前系统用户必须有可用且已解锁的 Secret Service（如 GNOME 钥匙环）。远程主机不会继承本机登录状态。

随应用安装的命令会随应用一起更新、卸载。手动创建的 PATH 链接或脚本和单独复制的命令需要自行维护。

想自己从源码构建，见[参与开发](/tech/contributing)。
