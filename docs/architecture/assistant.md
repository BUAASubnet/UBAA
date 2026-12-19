# 内置助手：从提问到执行回执

校园 Agent v2 由模型规划，程序提供事实并执行，用户决定资料授权和每笔写入。设计取舍见 [ADR 0015](../adr/0015-agent-v2-runtime-and-tool-protocol.md)，跨端类型见 [Flutter Bridge 合同](../contracts/flutter-bridge.md#校园助手)。

## 一轮请求经过哪些模块

1. Flutter 的 `AgentTurnRunner` 通过 [BridgeAgentSession](../../crates/ubaa_flutter_bridge/src/api/ai/agent/session.rs) 启动普通或临时对话。会话绑定账号、认证代次、模型接收方和会话标识。
2. [通用运行时](../../crates/ubaa_ai/src/agent/runtime/) 用 Rig 驱动模型循环，管理上下文、模型请求和工具预算、票据、取消及重认证。运行时不按校园业务名称分支。
3. [校园工具](../../crates/ubaa_ai/src/agent/tools/) 解释参数、管理候选和确认流程。[宿主适配器](../../packages/ubaa_app/lib/src/services/agent/adapters/) 从当前会话的 `ResourceStore` 取数或刷新，沿用该会话的 Bridge 客户端。[共享查询库](../../crates/ubaa_tools/src/) 计算区间、筛选和统计。学校业务资格、写入防重和缓存提交由 Core 负责。
4. [模型协议](../../crates/ubaa_ai/src/agent/protocol/) 将同一份事实按需分成三份：`model_view` 是经出站检查的脱敏结果，`ui_cards` 只承载草稿和回执，`local_refs` 在本机保存对象身份。卡片文案、订单号和宿主资源句柄不拼进模型消息。

运行时在执行工具前后发送 `AgentEvent::ToolStep`。Flutter 按 `turnId` 和 `stepId` 更新同一步骤，并行调用分别记录。[工具面板](../../packages/ubaa_ui/lib/src/features/assistant/tool_steps.dart)默认收起，执行中显示当前动作，结束后收成一行。展开可逐条查看中文标题、查询范围、状态和简要结果或错误。写入确认、回执、日程草稿和重认证提示始终在主时间线单独显示。

收到文本就发 `TextDelta`。同一响应随后开始调用工具时，`TextReset` 只撤回过渡正文，保留本轮步骤和回执，该响应余下的文字不再追加。下一次请求带上本轮精简账本事实，最终总结不能改变办理结果。

## 校园能力和执行条件

[工具注册入口](../../crates/ubaa_ai/src/agent/tools/mod.rs) 按校区和宿主能力装配，完整目录共 17 个工具。首期不接入 iHome。

| 工具 | 用途 |
|---|---|
| `get_schedule` | 按日期、来源和状态查课表、考试、作业、日程和预约 |
| `find_free_slots` | 按校区读取适用的占用来源，计算空档和时段冲突 |
| `get_academic_info` | 查课程、成绩、学分、博雅、评教和课程资料 |
| `get_library_loans` | 查在借图书、应还日和续借条件 |
| `get_spaces` | 查空教室、京杭场馆、图书馆座位和已有预约 |
| `get_campus_info` | 查个人概况、校园卡、网络、未读邮件数、打卡进度、财务、体测、校园指南和应用状态 |
| `list_files` | 列出云盘、云打印和教学文件 |
| `get_item_detail` | 按 `target_ref` 的类型选择详情读取器，读取作业要求、预约详情或支持的文件正文；用 `offset` 续读 |
| `recall_memory` | 按关键词和类别检索个人记忆 |
| `manage_agenda` | 预览草稿、创建、修改、删除自建事项或更改待办完成状态 |
| `book_or_cancel_space` | 预约或取消场馆、研讨室或座位 |
| `renew_library_loans` | 续借单本或多本图书 |
| `run_academic_action` | 博雅选退课、签到签退、提交评教和课堂扫码签到 |
| `submit_exercise_checkin` | 提交阳光打卡 |
| `manage_files` | 办理文件传输、作业提交、文件管理、分享和云打印操作 |
| `manage_memory` | 保存、修改或删除个人记忆 |
| `run_app_action` | 宿主启用后可打开页面、修改允许的设置、导出 ICS 或打开直播与回放 |

工具按北京时间使用绝对日期、时刻和时间戳，时长以分钟表示。查询条件只作用于当次调用。返回的 `status` 表示调用结果，`coverage` 表示资料是否完整、部分缺失或为空，并按需标明缺失来源、过期、截断和分页信息。调用成功但缺少占用来源时，不能据此断言某段时间空闲。

### 动作、引用和权限

保存模型服务即授予该服务当前账号的统一只读权限，删除即撤销。新建或更换地址（由 `sameAiEndpoint` 判断）时，用户核对地址和资料范围，确认后才保存。旧配置缺少 `unifiedConsent: true` 时保留连接参数和密钥，首次进入聊天时补一次确认。取消后不能用该配置发问。[AssistantChat.connect](../../packages/ubaa_app/lib/src/services/assistant_chat.dart) 在建立会话前核对 `consentConfirmed`。

工具解析实际动作后决定 `ExecutionMode`。同批 `ReadOnly` 可并发，单项失败不影响其他读取。`Mutating` 须单独串行执行，混批会返回可修正的错误。一次写调用可包含多项，运行时逐项记账。

[`RefStore`](../../crates/ubaa_ai/src/agent/runtime/refs.rs) 是按 `ref_id` 查找的扁平内存表。记录绑定 `account_id`、对象类型和本机数据 `local_payload`，不同查询用 `canonical_object_key` 识别同一对象。引用分三层：

1. 当轮短引用指向真实对象、已核实回执或草稿及其条目。
2. 同一会话跨轮引用对象时，工具通过 `revalidate` 重新核实原对象，不能按列表位置替换目标。
3. 持久化历史只保留展示和只读复查所需的线索，不能据此恢复短引用或提交票据。

模型按提示只查询与问题直接相关的资料，包括必要的财务、健康或文件内容。外部正文用 `UntrustedContent` 标注，不能授予操作权限。工具结果可包含名称、日期、数值、时段和短引用。[出站检查](../../crates/ubaa_ai/src/privacy.rs)阻止强身份标识、凭据、原始学校报文、本机路径或分享提取码进入模型工具结果。聊天 Markdown 不请求外部图片或打开外链。

### 本人委托与实际执行

所有写入都要确认，包括学校办理、日程和记忆修改、导出 ICS、云盘分享或删除。工具准备真实对象和参数，提供效果键用于同轮防重，向用户展示目标、冲突与后果。批量操作可一次确认整份清单。`ExecutionLedger` 逐项记录写入结果，不判断业务资格。

- `Prepared` 后拒绝记为 `Declined`，未发送记为 `NotSent`。两者不阻塞其他独立操作。
- 确认后，账本先记 `PossiblySent`，再交付一次性 `SubmitToken`。按实际结果记录 `Verified`、`PendingApproval`、`Rejected` 或 `Unknown`。
- 批量中途出现 `Unknown` 时停止剩余项，锁定本轮后续写入，保留已完成回执和未核实线索。后续按原对象和路线只读核对，不自动重试。多笔已核实预约可分别用回执引用作为 `anchor_ref` 创建提醒。

### 事实与提交前复核

成绩页、课程聚合、成绩监测和助手共用 `GradeRecord`。本科成绩先按查询条件筛选，再汇总，最后分页。研究生沿用学校给出的统计范围。博雅课程和修读进度来自 `BykcOverview`，借阅来自 `LibraryLoan`，作业文件的名称和标识来自 `SpocTermOverview`。文件选择、单次访问授权和打开文件留在宿主。

教室、场馆和图书馆座位共用 `SpaceRecord`。宿主按请求的校区、日期和楼馆读取必要的日表，Rust 再按时间、时长和关键字筛选并排序。界面和工具都从记录读取场地标识、节次和订单状态。写入还需要本次在线读取附带的独立操作资格。

日程按左闭右开区间判断冲突，前一项结束时后一项可以开始。确认清单同时列出已有日程和同批事项的冲突。提交前重新读取原事项，比对版本、内容和冲突，只排除本批已核实且内容未变的记录。预约提交前按原路线刷新目标并复查冲突。提交后按订单和时段核对，待审核与已经生效分别记录。没有订单号时，只有唯一匹配的订单才能继续核对。

### 从空档到日程

复习排期没有专用工具。模型结合 `get_schedule` 和 `find_free_slots` 返回的事实分配各科时长，用 `manage_agenda(action="draft")` 检查冲突并展示可勾选的草稿。草稿只在内存中，`draft_ref` 指整份草稿，`item_ref` 指其中一项。用户说“第一项推迟半小时”时可用 `overrides` 调整。`create` 可以引用草稿和选中项，确认清单后逐项写入并回读核实。

## 宿主和会话隔离

[AgentTurnRunner](../../packages/ubaa_app/lib/src/services/agent/runner.dart) 在三个边界复核账号代次和接收方配置：启动轮次、资料读取与交付、确认与提交。`AgentBinding` 绑定账号、接收方、认证代次和共享账号守卫。普通进度、步骤与正文事件只检查轮次归属。`AgentHostResourceStore` 按不透明令牌保存当轮准备好的对象，结束或取消时释放。新问题打断等待时，旧票据失效，已经执行的操作不撤销。同账号重认证由 Rust 会话接手续办判断。

获取模型列表、测试连接、回放页[课堂问答](../../crates/ubaa_ai/src/transcript/)和单页 PPT 识别独立于聊天授权。`BridgeAiTurn.askRecording` 经面板单独确认后只使用本次输入、有限上下文和所选课节引文，不读取助手历史或个人记忆，不开放校园办理工具。向模型发送 PPT 图片须逐页确认。桌面 MCP 使用[独立的只读授权](../design/app-command-mode.md#桌面-mcp-只读入口)。

## 对话、个人记忆和同步

- **历史**：普通问答和办理状态按账号明文保存在本机 SQLite。同账号可切换已授权服务直接续聊，包括同步导入的对话。保存时核对账号与修订号，更新关联服务。切换服务重建会话，不复用 `RefStore` 或挂起票据。临时对话离开即清除。
- **个人记忆**：按账号独立开关，默认关闭，使用按账号派生的密钥和 AES-256-GCM 加密。仅当普通对话已开启记忆时，宿主传入 `memoryEnabled: true`。Rust 按 `memory_enabled` 注册 `recall_memory` 和 `manage_memory`。关闭记忆或使用临时对话时，两项工具都不注册。
- **加密同步**：与日程同步分开，默认关闭。使用独立同步密钥在本机加密普通问答、记忆和删除记录，手动合并个人北航云盘快照。卡片摘要、事项关联、密钥、授权、工具返回和模型配置不进快照。停用、仅清除本机、清除本机和云端的区别见[数据与隐私](../site/tech/data-and-privacy.md#怎样清除)。

## 主动建议和提醒

首页比较同一账号两次加载完成的待办，提示近期新增任务或截止时间变化，也可结合下一节课生成草稿。离线恢复不算新增。目标跟进按北京时间、期限和已填进度重新计算；未填进度时不假定从零开始。建议和到时提醒都不在后台请求模型。

目标提醒按账号保存时间、随机标识和前台已提醒日期。目标或开关变化、切号和恢复前台时重新检查。没有需要跟进的目标时取消已安排的通知。系统点击只在当前账号标识匹配时打开跟进页。平台差异见[助手的系统能力](flutter-platforms.md#助手的系统能力)。
