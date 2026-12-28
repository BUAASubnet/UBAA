# 项目现状

后续开发安排见[路线图](roadmap.md)。

## 版本与发布

当前产品版本和构建号以 [`version.toml`](../../version.toml) 为准。各渠道的可用版本和安装入口见[下载页](../site/download.md)。

| 渠道 | 状态 |
|---|---|
| 下载页（GitHub Releases、服务器和北航云盘） | v2.x 已发布，提供 Android 和桌面安装包。 |
| iOS App Store | v2.x 已上架。 |
| HarmonyOS AppGallery | v2.x 已上架。 |

## 功能与平台

| 功能/平台 | 状态 | 说明 |
|---|---|---|
| 学习页与课程主页 | 已实现 | 按本学期课程组织作业、课堂、课件和排课，保留全部作业和按来源浏览。本地代码检查及课程合并、离线身份、刷新保留和页面导航的合成测试通过。实体设备和真实账号端到端验证待维护方执行。 |
| 登录与会话 | 已实现 | 支持直连、WebVPN 和自动选路，校外会话恢复已有 Android 实机验证。 |
| 教务与校园服务 | 已实现 | 支持本科课表、考试和成绩，研究生课表、成绩及考试学期，以及作业、空教室、博雅、每日课程、图书馆、场馆、评教和门户等服务。路线与操作的验证范围见[协议依据](../protocol/README.md)。 |
| SPOC 课堂直录播 | 已实现 | Core、Bridge 和界面已接通。课堂读取、平台构建和设备播放的验证范围见下节。 |
| 财务查询 | 已实现 | 支持查询和离线查看学生财务收入与报销款记录，支持类别与年份筛选，收入与报销独立统计。 |
| 图书馆当前借阅与续借 | 已实现 | 从「我的 → 待还图书」进入，支持单本续借和原路线核对。Direct 会话复用和列表读取已有脱敏 HTTP 证据。生产 App 双路线读取、真实续借与设备验收待补。 |
| 日程 | 已实现 | 支持本地编辑、导出 `.ics`、导入当前学期课表，以及经北航云盘同步。云盘同步默认关闭，已通过直连验证，WebVPN 待验证。 |
| [内置助手](../site/features/index.md#ubaa-助手) | 已接入，双端实际操作待核实 | 可查校方公开资料、本机记录与校园安排，拟定复习草稿、管理自建日程和个人记忆，经用户确认后操作应用或办理部分学校业务。可用操作取决于账号、业务资格和平台能力。见[能力范围](../architecture/assistant.md#校园能力和执行条件)和[验证方法](../development/engineering-and-testing.md#助手与共享账号)。 |
| [桌面命令模式](../site/features/command.md) | 已实现 | `ubaa-cli` 通过统一操作目录提供 200 项读写操作，`ubaa-cli schema [op_id]` 输出完整 JSON Schema v29 或单项定义。 |
| [桌面 MCP](../site/features/command.md#为本机-mcp-客户端授权) | 已实现 | 本机客户端通过 `ubaa-cli mcp serve` 调用与 CLI 一致的全部 `ubaa_*` 读写工具。 |
| 北航云盘与图书馆云打印 | 已实现 | 提供云盘文件管理和云打印、扫描相关功能；部分 WebVPN 链路和系统文件面板待验。 |
| [校园邮箱](../site/features/mail.md) | 协议与 Core/Tools/AI/CLI/MCP/Bridge 已实现，客户端收尾与多端验收待补 | Coremail M0 读写实证已落盘（见[邮箱协议对照](../protocol/parity/mail.md)）；直连 IMAP/SMTP 短连接读写、校园助手动态工具（只读 `BODY.PEEK[]`、`FileSource::MailAttachment`、`mail_compose` 只读确认卡）、CLI 与 MCP 的邮箱凭据管理、别名管理和邮件读写以及 `Feature::Mail` 遥测合同已接入。双宿主 WebView 绑定、Flutter UI 联调、文档站与多端实机验收待完成。 |
| 应用服务 | 已部署 | 提供更新检查、公告和经同意的使用统计。 |
| Android、iOS、HarmonyOS | 已实现 | Android 有签名 APK 和实机运行记录；iOS 有签名 IPA 和模拟器构建记录，课表组件需 iOS 17 及以上；HarmonyOS 有无签名 HAP 和模拟器合成验证记录。 |
| Windows、macOS、Linux | 已实现 | 图形界面与命令模式共享账号和本机数据；Windows 与 macOS 有本机联调记录，Linux 已验证隔离容器内的 SSH 无界面模式。 |

## SPOC 课堂直录播验证

| 项目 | 状态 | 说明 |
|---|---|---|
| 真实账号只读 | 已通过 | 2026-11-26，`core_live` 的 `spoc_classroom` 在 Direct 和 WebVPN 均通过。当时没有直播课，直播仅通过夹具验证。 |
| 回放时间轴 | 已校准 | 已用真实回放校准教师与 PPT 两路，切换画面时保持同一播放位置，见[课堂协议对照](../protocol/parity/spoc-classroom.md)。 |
| 平台构建 | 已通过 | Android、iOS、macOS、Windows、Linux 和 OHOS 的 CI 构建通过。本机 macOS、iOS 模拟器和 Android 构建通过。 |
| 设备播放 | iOS 模拟器已通过 | 2026-11-27，维护方用真实账号在 iOS 模拟器验证了入口、节次、回放、倍速、教师/PPT 切换、章节/PPT/逐字稿跟随与搜索、摘要、全屏和退出释放。模拟器音频设备不可用，声音未验证。macOS 播放待验证，HarmonyOS 仅通过构建验证。 |

## 已知问题

- 博雅上下课只使用课程提供的签到点，不请求设备定位。签到点缺失或配置不完整时，上课和下课按钮均置灰，助手也不能办理。
- 助手的系统通知与 PPT 识别按[平台能力](../architecture/flutter-platforms.md#助手的系统能力)区分。课堂播放验证不覆盖页内文字识别、模型问答和通知点击。

- iOS 随 `media_kit` 分发的 libmpv 需要随包 CA 文件才能校验 HTTPS 媒体连接；Linux 使用系统证书路径。
- 本机 macOS 原生集成用例可能卡在将 App 切到前台的步骤。
- 交付产物已改写到 `dist/`、CI 临时签名材料改放 `$RUNNER_TEMP`，发布工作流尚未在新路径下实际运行，下次发版时留意。
- HarmonyOS 签名包实机验收待补；各平台的正式包覆盖升级验证尚不齐全。
- 研究生考试详情暂不支持；健康云体测的生产 Core 双路线验证仍待完成。
- 刷新期间打开“数据与同步”面板可能看到旧状态，需重新打开；窄屏的刷新指示可能提前结束，手机启动和刷新仍可能闪动。
