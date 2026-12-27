# Core 边界

本页供修改 `crates/ubaa_core` 的贡献者使用，列出 Core 内部各模块的职责和对外可见范围。整体分层见[架构概览](overview.md)。

## 模块

- `domain`：可序列化 DTO 和值对象，不访问 HTTP 或文件系统。
- `error`：稳定机器码、分类、重试标志和安全消息。
- `ports`：原始请求/响应传输；`ReqwestTransport` 保持 TLS 校验、禁止自动跳转并限制正文大小。传输层不拥有全局 Cookie，跳转规则由已验证的业务协议决定。
- `connection`：Direct/WebVPN 转换、主机白名单、跳转解析、有限网关探测和进程内缓存。
- `session`：持久化端口、Cookie 过滤、禁止跟随链接的文件访问、版本比较交换、原子替换的双槽 `session.json`、旧版迁移和失效策略。
- `upstream`（私有）：冻结 SSO/User Center 地址、HTML 表单解析、交互步骤检测和 JSON 信封解析。
- `internal/runtime`（私有）：路线、传输/存储端口、Cookie jar、时间戳/版本、URL 转换、请求执行、持久化和清理。
- `internal/route_state`（私有）：路线内业务凭据、缓存、代次与并发状态；不反向依赖 feature 实现。
- `auth`：逐路线 CAS 登录、交互步骤拒绝、风险/激活/注销流程和待提交 execution 状态。
- `features/user`：User Center 状态/资料及认证响应分类；`features/*` 按领域承载认证、读取、写入、解析与测试。
- `routing`：纯 `Auto` 软路由引擎（`RoutingEngine`）、`DIRECT_ONLY` 与校外优先 WebVPN 域清单及纯内存 15 分钟域名偏好表。
- `facade`：聚合 `UbaaClient`（组合 `TransportHub`、`RoutingEngine`、`AuthTree`、`Repository` 与 `DualSessionCoordinator`）、`CommandExecutor` 单阶段写入口及稳定宿主委托；`RouteClient` 固定路线，仅供诊断、`core_live` 和测试入口使用。

## 对外可见范围

- 生产宿主只使用 `facade` 及其稳定 DTO 出口。`auth/config/connection/features/ports/session/upstream/internal` 都不是外部 API。
- crate 根的 `domain/error` 只为稳定类型兼容而保留，不开放协议操作。
- `facade::testing` 只在 Core 单元测试或显式启用 Cargo feature `test-support` 时提供最小测试注入；CLI、Flutter bridge 与发布构建不启用该 feature（由 `scripts/tests/facade-test-contract.sh` 校验默认 feature 依赖树与编译边界）。

## 路线与输出

- `facade/routing` 统一编排业务操作的路线解析与客户端调用，底层按需从 `RoutingEngine::select_initial_route` 选择初始路线，业务模块不另选路线。
- 命令的 JSON/human 输出和退出码归公共命令层所有，Core 只返回结构化错误。
- 新增模块沿同一依赖方向提供稳定 DTO，不暴露原始响应、Cookie jar、业务凭据或存储端口。
