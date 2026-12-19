# 架构决策记录

维护者可按主题查找设计取舍和取代关系。当前模块分工见[架构概览](../architecture/overview.md)。

| 记录 | 主题 |
|---|---|
| [0017](0017-agent-v3-architecture.md) | Agent v3、共享校园后端和桌面 MCP 方案 A。取代 0015，修订 0016 的 MCP 授权条款 |
| [0016](0016-single-account-and-unified-desktop-vault.md) | 单账号数据归属、桌面统一安全存储与 Flutter 会话生命周期。Wave 2～3 完成后取代 0012 |
| [0015](0015-agent-v2-runtime-and-tool-protocol.md) | 领域无关的校园 Agent v2 运行时与统一工具协议。取代 0014，已由 0017 取代 |
| [0014](0014-assistant-task-and-permissions.md) | 由 Rust 管理助手任务，按模型配置授权校园数据与操作。取代 0013，已由 0015 取代 |
| [0013](0013-assistant-authority-and-data.md) | 由应用确定助手的执行权限，按账号保存对话。已由 0014 取代 |
| [0012](0012-shared-runtime-and-desktop-entry.md) | 共享账号运行时，分开桌面命令和 MCP 授权。将由 0016 取代 |
| [0011](0011-network-architecture-v2.md) | 网络架构与状态所有权。取代 0007、0008 |
| [0010](0010-app-service-worker.md) | 应用服务的初期选型。现行部署见[应用服务手册](../runbooks/app-service.md) |
| [0009](0009-minute-telemetry-counts.md) | 登录、功能打开与功能加载的匿名分钟级计数 |
| [0008](0008-internal-state-ownership.md) | 应用活动、恢复结果与内部流程状态的所有权。已由 0011 取代 |
| [0007](0007-operation-scopes-and-verification.md) | 操作作用域、状态提交与验证。已由 0011 取代 |
| [0006](0006-explicit-dart-modules.md) | 以显式 Dart 模块替代跨领域 `part` 聚合 |
| [0005](0005-flutter-frb-six-platforms.md) | Flutter 与 FRB 六平台宿主 |
| [0004](0004-verified-http-and-html-parser.md) | HTTP 与 HTML 解析依赖 |
| [0003](0003-url-crypto-cookie-session.md) | URL、WebVPN 加密、Cookie 与会话依赖 |
| [0002](0002-serde-and-injectable-transport.md) | Serde 合同与可注入原始传输 |
