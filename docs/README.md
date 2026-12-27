# UBAA 文档

按你的用途查找使用指南、开发资料或维护手册。

## 用户

- 从官网浏览使用指南和公告。[文档站](https://www.ubaa.top)
- 查阅用户指南、公告和下载页的仓库文件。[站点源码](site/)
- 选择适合设备的安装包。[下载安装](https://www.ubaa.top/download)
- 安装应用并完成首次登录。[开始使用](https://www.ubaa.top/guide/start)
- 查阅校园功能和桌面命令模式的用法。[功能总览](https://www.ubaa.top/features/)
- 排查登录、连接或安装问题。[常见问题](https://www.ubaa.top/tech/troubleshooting)
- 了解数据用途、保存方式和删除渠道。[隐私政策](https://www.ubaa.top/tech/privacy-policy)

## 贡献者

- 准备环境、运行 App 并查阅全部命令、CI 范围与目录规范。[环境与命令](development/setup-and-commands.md)
- 查阅工程边界、并发失效防护、文档与提交约定、测试策略及术语表。[工程规范与测试](development/engineering-and-testing.md)
- 按全链路工作流新增或扩展校园功能（Core → 诊断与遥测 → Bridge → UI → 助手/CLI → 测试）。[新增功能指南](development/adding-a-feature.md)
- 了解反馈、日常开发和提交 PR 的要求。[贡献指南](../CONTRIBUTING.md)
- 了解分层和请求流转，并定位代码。[架构概览](architecture/overview.md) · [架构决策记录](adr/README.md)
- 核对助手的工具、权限和数据流。[内置助手架构](architecture/assistant.md) · [用户场景与测试](development/engineering-and-testing.md#助手与共享账号)
- 查阅日程、云盘和命令模式的设计。[产品设计](design/)
- 查阅导航、响应式布局和操作反馈的规格。[Flutter UI 规格](design/flutter-ui-spec.md) · [UI 布局与组件规范](design/ui-layout-and-components.md)
- 查阅功能、平台及验证现状。[项目现状](project/status.md)

## 维护者

- 按功能查阅上游证据、协议差异和决策记录。[协议依据](protocol/README.md)
- 查阅核心与会话、Flutter Bridge 和应用服务的行为合同。[合同](contracts/)
  - [Core 与会话合同](contracts/core-and-session.md)
  - [Flutter Bridge 合同](contracts/flutter-bridge.md)
  - [应用服务合同](contracts/app-service.md)
- 按平台构建、验收和分发安装包。[客户端发布](runbooks/flutter-release.md)
- 核对各平台的签名身份、配置与验收步骤。[应用签名](runbooks/app-signing.md)
- 部署应用服务并维护渠道、公告和数据库。[应用服务部署](runbooks/app-service.md)
- 编辑、预览、部署和排查用户网站。[文档站手册](runbooks/docs-site.md)
- 按授权验证直连与 WebVPN 的真实只读操作。[真实只读验证](runbooks/live-readonly-verification.md)
- 收集并检查脱敏诊断报告。[本地诊断](runbooks/local-diagnostics.md)
- 维护杭州校区的统一认证、空间预约、校园卡和网费，并重新实录上游协议。[杭州校区适配](runbooks/hangzhou-campus.md)
