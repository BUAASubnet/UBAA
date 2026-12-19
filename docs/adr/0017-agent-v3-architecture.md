# ADR 0017：Agent v3 与桌面 MCP 共享校园后端

状态：已接受。取代 [ADR 0015](0015-agent-v2-runtime-and-tool-protocol.md)，修订 [ADR 0016](0016-single-account-and-unified-desktop-vault.md) 的 MCP 授权条款。单账号归属、桌面 Vault 和会话代次规则继续有效。

## 问题与证据

内置助手和桌面客户端都要查询校园资料。让桌面命令调用助手会引入 Rig、模型配置和个人记忆。分别实现业务查询又会让两个入口对同一份课表、预约或成绩给出不同结论。两者需要复用业务规则，但授权对象和交互方式不同。

## 决定

1. [共享后端](../../crates/ubaa_tools/src/backend/)按强类型请求调用 Core facade。App 通过 `CoreCampusBackend` 借用原账号客户端，读写分别使用 `CampusReadBackend` 和 `CampusWriteBackend`。桌面 MCP 只分派允许的 `ReadQuery` 和本机 `AgendaChange`。`ubaa-tools` 和 `ubaa-cli` 都不依赖 `ubaa-ai` 或 Rig。
2. [Agent v3](../architecture/assistant.md) 在 Rust 管理模型请求、预算、引用、写入和回执。`RefStore` 保存本机对象，`WriteLog` 区分拒绝、成功、失败和结果未知。宿主只采集交互输入并执行界面动作。表单提交即确认，未知结果只读核对。事件、图片和历史卡片经 [Bridge v158](../contracts/flutter-bridge.md#校园助手) 传递。
3. 桌面采用[方案 A](../design/app-command-mode.md#桌面-mcp-方案-a)：本机终端按域批准，`mcp-grant.v3` 绑定数据标识、登录代次和本次授权标识。不继承未发布的旧授权。个人标题另选，空间限定校区。仅 `agenda_write` 允许直接写本机日程，已开启云同步时变更可能随后同步至北航云盘。不给 MCP 校内写入、个人记忆或模型访问权限。

## 取舍与验证

终端授权适用于同一系统账户下能启动服务的程序，不能识别具体客户端。授权期间本机写入无需逐笔弹窗，因此全部只读组合排除写入。撤销或重新授权会使原连接失效，已经交付的结果无法收回。

[标准流测试](../../crates/ubaa_cli/tests/mcp_stdio/)使用合成账号和模拟传输核对工具目录、越权拒绝、在途撤销、排队取消和本机写入。[运行时测试](../../crates/ubaa_runtime/src/tests.rs)核对旧键清理、同范围重授和账号切换。普通 CLI 的 JSON 输出合同独立维护。
