# 架构决策记录

维护者可按主题查找设计取舍和取代关系。当前模块分工见[架构概览](../architecture/overview.md)。

| 记录 | 主题 |
|---|---|
| [0017](0017-agent-v3-architecture.md) | Agent v3、共享校园后端和桌面 MCP 方案 A。取代 0015，修订 0016 的 MCP 授权条款 |
| [0016](0016-single-account-and-unified-desktop-vault.md) | 单账号数据归属、桌面统一安全存储与 Flutter 会话生命周期。Wave 2～3 完成后取代 0012 |
| [0011](0011-network-architecture-v2.md) | 网络架构与状态所有权。取代 0007、0008 |
| [0010](0010-app-service-worker.md) | 应用服务的初期选型。现行部署见[应用服务手册](../runbooks/app-service.md) |
| [0009](0009-minute-telemetry-counts.md) | 登录、功能打开与功能加载的匿名分钟级计数 |
| [0006](0006-explicit-dart-modules.md) | 以显式 Dart 模块替代跨领域 `part` 聚合 |
| [0005](0005-flutter-frb-six-platforms.md) | Flutter 与 FRB 六平台宿主 |
| [0004](0004-verified-http-and-html-parser.md) | HTTP 与 HTML 解析依赖 |
| [0003](0003-url-crypto-cookie-session.md) | URL、WebVPN 加密、Cookie 与会话依赖 |
| [0002](0002-serde-and-injectable-transport.md) | Serde 合同与可注入原始传输 |
