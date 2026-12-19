# UBAA 2 路线图

本页说明 UBAA 2 的长期方向。当前目标、功能和发布状态见[项目现状](status.md)，架构细节见[架构导读](../architecture/overview.md)。

## 愿景：一个核心，多个宿主

UBAA 2 不再扩展旧版 KMP 工程，而是重构为“Rust 核心 + 多种宿主”：

| 宿主 | 平台 | 状态 |
|---|---|---|
| 图形界面 | Android、iOS、HarmonyOS、Windows、macOS、Linux | 已实现，v2.x 已发布 |
| 桌面命令模式 | 随 Windows、macOS、Linux 应用提供，与图形界面共用账号和本机数据；Linux 支持没有图形界面的 SSH 环境 | 已实现 |
| SDK | Rust、Flutter/Dart，以后可能扩展到 Node.js、Kotlin、Swift、ArkTS | 长期方向 |
| 桌面 MCP Server | 本机客户端通过 `ubaa-cli mcp serve` 的标准流调用已授权的只读工具 | 已实现 |

所有宿主由同一个 Rust Core 驱动，业务逻辑不放在任何 UI 框架里。访问学校系统只使用直连和学校 WebVPN 两种方式，旧版的服务器中转模式和 Ktor Server 已移除。

## 分工原则

- **Rust Core** 负责一切与业务正确性有关的内容：认证、直连与 WebVPN 协议、Cookie 与会话、加密签名、HTML/JSON 解析、各业务 API、稳定的数据模型与错误。Core 不依赖任何 UI 或移动平台 API。
- **Flutter** 负责界面、导航和交互。HarmonyOS 使用 OpenHarmony Flutter 分支，需要锁定 Flutter OH、HarmonyOS SDK、DevEco Studio 和插件版本。平台差异集中在插件层。
- **内置助手** 使用用户选择的模型服务。保存服务即授予统一只读权限，删除即撤销。应用在本机核对账号和操作目标，所有[写入操作](../site/tech/configuration.md#写入权限)都需确认。
- **桌面命令模式** 由 Rust 程序 `ubaa-cli` 执行，与图形界面共用账号和本机数据，不依赖 Flutter、模型服务或后台常驻进程。公共 Rust 命令库维护命令定义和输出格式。设计见[桌面共享服务](../design/desktop-shared-state.md)。
- **桌面 MCP** 复用助手的原生查询工具，通过标准输入输出（stdio）与本机客户端通信，不监听网络端口。只开放 `campus_agenda` 和 `find_study_classrooms`，详见[授权与查询范围](../site/features/command.md#让本机-mcp-客户端只读查询)。客户端不能通过 MCP 执行普通命令、申请授权或写入数据。

## 已交付能力

| 交付 | 用户得到什么 | 状态 |
|---|---|---|
| 日程界面 | 汇总学校安排与自建事项，查看、编辑、完成和导出 `.ics` | 已实现 |
| [内置助手](../site/features/index.md#ubaa-助手) | 查询公开和个人资料、复习课堂内容、管理单次和重复自建事项，按需办理学校业务、文件和应用操作 | 已接入，[实际验证范围](status.md)按平台区分 |
| [助手加密同步](../site/tech/configuration.md#助手加密同步) | 通过个人北航云盘手动合并普通对话和个人记忆，与日程同步分开管理 | 已实现，默认关闭 |
| 统一命令模式 | 图形界面与终端共用账号和数据 | 已实现 |
| 北航云盘 | 浏览、管理、上传下载、分享与回收站 | 已实现 |
| 日程同步 | 多台设备经云盘合并自建事项和本地标记 | 已实现，默认关闭 |
| 应用服务 | 更新检查、定向公告、经同意的产品改进统计（[ADR 0010](../adr/0010-app-service-worker.md)） | 已部署到生产环境 |
| v2.x 发布 | 安装包与商店分发 | 已发布，各渠道见[项目现状](status.md#版本与发布) |

## 后续方向

继续扩展本地通知和多语言 SDK。若将来向外部客户端开放选课、预约或评教等写入，需要单独设计确认流程，不能沿用内置助手的授权。
