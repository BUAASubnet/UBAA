# 路由策略合同

## 概念

Core `RoutingEngine` 负责纯 `Auto` 软路由决策、校园网网关探测、`RouteHint` 维护及基于纯内存 15 分钟 TTL 的 `DomainRoutes` 回退记录。宿主与常规 CLI 均不暴露路线策略配置或路线切换 UI，仅在诊断深处提供手动重置入口，核心实现以 [Core 配置](../../crates/ubaa_core/src/config.rs)、[路由引擎](../../crates/ubaa_core/src/routing/mod.rs)、[域名表](../../crates/ubaa_core/src/routing/domains.rs)和[路由门面](../../crates/ubaa_core/src/facade/routing.rs)为准；会话隔离见[连接与会话合同](connection-and-session.md)。

## 不变量

- **生产全线纯 `Auto` 软路由。** 生产 App 与常规 CLI 废除显式路线策略选择与 `domain_routes.json` 磁盘持久化；`RouteHint` 以无锁原子变量维护进程内提示（`PreferDirect | PreferWebVpn`）。仅内部诊断工具 `tools/core_live` 与服务器端发布工具 `tools/bhpan_publish` 固定使用明确路线（前者通过内部 `route_pin` 支持固定路线，后者固定 Direct）。网关探测仅在 500ms 预算内对校园网关私网 TCP 地址建连探测，不发送 HTTP/TLS 或认证材料；公网地址、代理假地址和不可达结果不当作校内。

### 校外域名配置

- **直连独占名单（`DIRECT_ONLY_DOMAINS`）。** 以下主机与动态直连传输地址严禁路由至 WebVPN，校外不可达时明确返回提示：
  - `space.lib.buaa.edu.cn`（图书馆借阅；2026-11-23 验证 WebVPN 会将其重定向回未代理地址）；
  - `bhpan.buaa.edu.cn` 及云盘动态预签名对象传输地址；
  - 杭州校区直连域：`10.60.0.100`（杭州网费）、`hzsso.buaa.edu.cn`（杭州 SSO）、`221.12.169.12`（杭州校园卡一卡通）、`hzsm.buaa.edu.cn`（杭州研习间场馆）。
  - *（注：`print.lib.buaa.edu.cn` 保留 WebVPN 能力，不在 `DIRECT_ONLY_DOMAINS` 内。）*
- **校外直接走 WebVPN 名单（`OFF_CAMPUS_WEBVPN_DOMAINS`）。** 当 `RouteHint == PreferWebVpn` 或网关判定为 `OffCampus` 时，[域名表](../../crates/ubaa_core/src/routing/domains.rs)中列出的已知内网域名（`uc.buaa.edu.cn`、`judge.buaa.edu.cn`、`iclass.buaa.edu.cn`、`i.buaa.edu.cn`、`health_cloud`、`icw.buaa.edu.cn`、`chaxun.icw.buaa.edu.cn`）直接选用 WebVPN，避免先试直连超时。名单依据见[认证对照](../protocol/parity/auth-session.md#2026-11-13-校外域名名单)与[当前借阅与续借](../protocol/parity/campus.md#当前借阅与续借)。
- **15 分钟纯内存 `DomainRoutes` 与零字节/69 字节切换红线。** 名单外域名在直连尝试中，仅当遇到以下两种情况之一时才允许切换至 WebVPN：
  1. **零字节建连失败**：`direct_fast_http` 1.5s TCP Connect Timeout、`ECONNREFUSED` 或 DNS 失败（请求负载字节尚未写出）；或
  2. **明确的 69 字节校园网拦截页**（`Direct` 2xx、`body.len() <= 1024` 且去空白等于 `<html><body><h1>请在校园网环境下访问</h1></body></html>`）。
  TCP 负载字节已写出后的读取超时**严禁**切换路线重发。认证或业务读取确认通过 WebVPN 回退可用后（身份就绪即可先行登记，随后读取业务），将 `(domain, now + 900s)` 写入纯内存 `DomainRoutes`；15 分钟后自动过期。
- **网络变化与手动重置。** `on_network_changed` 更新连接池并发起 500ms 后台网关探测，保留健康的在途请求和准备结果。探测为 `Campus` 时切到 `PreferDirect` 并清空 `DomainRoutes`，探测为 `OffCampus` 时切到 `PreferWebVpn`。用户主动下拉刷新探明校园网可达时也清空 `DomainRoutes`。诊断排障入口 `reset_network_routing()` 推进路由代次，重置连接池、清空 `DomainRoutes`、失效探测缓存并重新探测网关。绑定旧路由代次的扫码准备、门锁租约、云盘确认及日程同步确认需要重新取得。
- **写入路线边界。** 非 `DIRECT_ONLY` 写操作仅在 `CommandExecutor` 命令入口级遇到上述零字节建连失败或 69 字节拦截页时整条命令切至 WebVPN 重建执行（含重新获取会话绑定 Token）；严禁在裸 HTTP 层改写已绑定会话 Token 的 POST URL；POST 进入传输层后固定 `retry::never()`，绝不跨路重发。业务缓存按查询内容键存储，不含 `route`。

## 错误语义

- 非 `DIRECT_ONLY` 请求仅在零字节建连失败或 69 字节校园网拦截页触发 WebVPN 回退；认证、权限、业务拒绝、解析错误、HTTP 5xx 与发送后超时均不触发切换。`DIRECT_ONLY` 在校外不可达时直接返回明确的校内网络提示错误，不降级或尝试 WebVPN。

### 校园网限定提示页

- **按发送边界处理校园网限制。** Direct 的成功 HTTP 响应只有匹配精确、短小的“请在校园网环境下访问”单标题页，才归为 `campus_network_required`；普通业务 HTML 与 WebVPN 同页不套用此分支。Auto 读取和命令入口级写前探测按上述规则切换 WebVPN；`DIRECT_ONLY` 或显式 `route_pin` 遇到时直接返回错误。实现以 [路由引擎](../../crates/ubaa_core/src/routing/mod.rs) 与 [Core 路由门面](../../crates/ubaa_core/src/facade/routing.rs) 为准。

依据：2026 年 11 月 20 日北京时间 01:41 的 Android 诊断中，博雅、教务、研讨室和阳光打卡的校外直连接到相同的 HTTP 200、69 字节单标题页，用户确认限制分时段生效。
