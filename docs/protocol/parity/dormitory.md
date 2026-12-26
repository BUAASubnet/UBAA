# 宿舍位置与房间电量

## 当前规则

“校园 → 宿舍查询”复用当前路线的 SSO 会话，经北航应用 OAuth 建立公寓系统会话，再读取本人宿舍位置。系统用校区、公寓数字、楼层和房间匹配电表目录，房间末尾的字母用于匹配同数字房间。同类电表不唯一时不猜测。

- 学院路校区的照明表来自 `shsd`，空调表来自 `xylktsd`。两个站点都要核对地址末段与目录中的房间字段是否一致。按来源区分类型，分别在原站点读取详情，避免两个站点的相同 ID 串表。
- 沙河校区的两类电表都来自 `shsd`，按地址末尾的 `[空调]`、`[照明]` 区分，不请求学院路空调目录。

电费页面模板明确把 `remain` 显示为“剩余电量（度）”，把 `price` 显示为电价。应用以万分之一元为单位保存和展示单价，用同一单价估算参考金额并四舍五入到分。例如，剩余 100 度、电价 0.4883 元/度时，参考金额为 48.83 元。`money` 在缴费页面表示支付金额，不能当作余额。

以下是客户端的错误处理规则。异常分支用脱敏 Fixture 验证，未据此推断学校实际返回这些错误。

- 换取公寓 token 和读取学号时，缺少整数 `code` 按响应结构异常处理。HTTP 401 或明确的非零业务码才触发一次公寓会话恢复。
- 公开电表目录和读数接口返回 HTTP 401 时，按访问被拒处理，保留状态码，不触发主会话恢复。WebVPN 网关 302 跳转至 `/login` 仍触发主会话恢复。
- 单表请求超时、服务拒绝访问或读数校验失败时，保留宿舍位置和其他成功读数，并提示哪块表读取失败。学院路一侧目录暂时不可用或解析失败时，仍保留另一侧成功的读数。目录失败且没有可用读数、非法跳转、会话失效和需要切换路线的错误继续向上返回。

### 2026-12-26 学院路分站查询

学校[用电查询页](http://shsd.buaa.edu.cn/PubBuaa)将“学院路照明表及沙河照明空调表”和“学院路空调表”分为两个入口。[学院路空调页](https://xylktsd.buaa.edu.cn/PubBuaa)使用独立目录，购电页只读查询代码使用该站点的 `/BuaaPay/Meter`。本次仅查询当前账号的房间，未发起购电。下表描述学院路的差异，公寓认证和本人宿舍读取沿用原流程。

| 操作 | 引导与 service | 重定向及最终 URL | Cookie/Session/Token 作用域 | 方法、精确参数 | 头与编码 | 加密/签名 | DTO/解析 | 缓存、并发、重试 | 错误与产品含义 |
|---|---|---|---|---|---|---|---|---|---|
| 学院路照明目录 | 用电查询页的学院路照明入口，无 CAS | `http://shsd.buaa.edu.cn/PubBuaa/QueryIdData`，沿用原站点同路径 HTTPS 升级规则 | 公开，不传公寓令牌或 SSO 凭据 | GET，无参数、无正文 | UTF-8 JSON 数组 | 无 | 校区为学院路校区，`room` 是房号，`address` 末段是房号，无方括号标签。按校区、楼号、楼层、房号唯一匹配 | 主动查询一次，无离线缓存 | 只选照明表，多候选不请求详情 |
| 学院路空调目录 | 用电查询页的学院路空调入口，无 CAS | 页面 HTTP 302 至 HTTPS，接口直接请求 `https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData` | 公开，不传公寓令牌或 SSO 凭据 | GET，无参数、无正文 | UTF-8 JSON 数组 | 无 | `id` 为整数，`campus/building/floor/room/address` 为字符串。房间和地址均以“空调”结尾，去掉房间末尾的“空调”后再匹配 | 仅学院路主动查询，独立于照明站点，不缓存 | 备用表不按房号猜测，多个 ID 提示人工核对 |
| 学院路空调读数 | 当前房间唯一匹配的空调目录项，无 CAS | `https://xylktsd.buaa.edu.cn/BuaaPay/Meter?id=<id>`，实测 200 | 公开，不传公寓令牌或 SSO 凭据 | GET，`id` 取本站目录整数 ID，无正文 | UTF-8 JSON 对象 | 无 | 核对 `id/address`，`meterNo/readingTime` 为字符串，`remain/price` 为数值，单位和金额换算沿用原规则 | 仅查唯一候选一次，不跨站查 ID | 失败时保留可用照明读数，不操作订单 |

直连只读复验中，同一账号在修复前能获取宿舍位置但匹配到 0 张表。修复后两个站点的目录和详情均返回 200，Core 返回空调、照明各 1 张。空调表的 ID 与地址和用户在学校页面选择的记录一致。照明表与当前房间的唯一候选一致。未获 WebVPN 真实账号授权，仅做脱敏模拟测试，获得该路线授权后可运行 `just verify-live feature=dormitory route=webvpn` 复验。

### 2026-12-20 新端点来源对照

证据来自当前会话明确授权的 SSO/OAuth 只读抓包、`https://gy.buaa.edu.cn/wxweb/` 公开前端、宿舍缴费公开页面和 Direct 只读请求。原始个人数据、Cookie 与 Token 仅保存在仓库外的本地取证目录，不进入 Fixture 或本文。

| 操作 | 引导与 service | 重定向及最终 URL | Cookie/Session/Token 作用域 | 方法、精确参数 | 头与编码 | 加密/签名 | DTO/解析 | 缓存、并发、重试 | 错误与产品含义 |
|---|---|---|---|---|---|---|---|---|---|
| 公寓 OAuth | `GET app.buaa.edu.cn/uc/api/oauth/index`，参数 `redirect=https://gy.buaa.edu.cn/appsys/buaaCASLogin/oauthLogin`、`appid=200200324171610684`、`state=STATE` | 未登录经应用 CAS 到 `sso.buaa.edu.cn/login`；认证后由 OAuth 返回 `code/state`，请求公寓回调，最终 302 到 `/wxweb/#/buaaCASLogin` | 复用当前路线 SSO Cookie；公寓会话只在 `gy.buaa.edu.cn` | 全部 GET，无正文 | HTML 导航，不转发宿舍或电费数据到 SSO | 无新增；校验回调 `state` | 回调必须同时有非空 `code` 和匹配 `state` | L2 单飞，最多 10 次有界白名单跳转 | 未知主机、路径或回调参数为协议错误 |
| 公寓 token | OAuth 回调建立会话后 `POST /appsys/buaaCASLogin/caslogin` | 最终 URL 保持该 API | 新 token 与学号封装为脱敏 `DormitoryCredential`，仅放当前路线内存 `CredentialState`，不写入 Bridge 或诊断导出 | JSON `{"t":毫秒时间戳}` | `Content-Type: application/json; charset=UTF-8`，Origin/Referer 为公寓站 | 无 | `code=0` 且非空 `token` | 路线内缓存；失效后清理并恢复一次 | 缺 token 或非零业务码为业务认证/协议错误；网关 302 `/login` 或 SSO 200 登录页触发主会话重认证 |
| 当前学号 | 公寓 token 已就绪 | `GET /appsys/sys/user/info`，最终 URL 不变 | 请求头 `token` 仅发公寓域 | 无查询参数、无正文 | JSON Accept | 无 | `code=0`，读取 `user.username` 字符串 | 随 `DormitoryCredential` 在当前路线内存缓存复用 | 非零业务码或 HTTP 401 清理旧凭据；不把学号展示在页面或导出至脱敏诊断 |
| 本人宿舍 | 已取得 `user.username` | `POST /appou/person/search/queryPersonDetailInfoByPersonsn`，最终 URL 不变 | 同一公寓 token 与 Cookie | URL 参数 `t=timestamp=毫秒时间戳`、`personsn`、`accessKey`；正文长度为 0 | 空正文，JSON 响应 | `MD5(personsn + "SQ" + Asia/Shanghai 当前时间 yyyyMMddHHmmss)`；四次独立样本验证 | `code=0`；`personvo.bedCode` 字符串；`dormitoryinfo` 按 `校区-区域-公寓-楼层-房间-床位` 六段解析 | 无离线缓存；不在后台刷新 | 结构变化报错；不保存或展示其他个人字段 |
| 电表目录 | 不需要业务认证 | `GET http://shsd.buaa.edu.cn/PubBuaa/QueryIdData`；校外公网出口会返回 302 升级至同路径 `https://shsd.buaa.edu.cn/PubBuaa/QueryIdData`（允许最多 1 次同主机、同路径、同查询参数 HTTPS 升级） | 公开目录，不发送公寓 token 或 SSO 凭据 | 无参数、无正文 | UTF-8 JSON 数组 | 无 | 每项读取 `id/address/campus/building/floor/room`；只保留结构，不提交原始全量目录 | 每次主动刷新读取；不匹配时不请求详情 | 校区、公寓数字、楼层和房间联合匹配；同类多项则提示人工核对；非同路径 HTTPS 跳转按协议错误处理 |
| 电表读数 | 目录中已唯一匹配 ID | `GET http://shsd.buaa.edu.cn/BuaaPay/Meter?id=<id>`（目录已升级 HTTPS 时直接请求 `https://`；单表返回 302 升级至同路径同参数 HTTPS 时允许最多 1 次升级） | 公开只读，不发送认证材料 | `id` 为目录整数 ID | UTF-8 JSON | 无 | 校验响应 `id/address` 与候选一致；读取 `meterNo/remain/price/readingTime`，地址后缀决定类型 | 最多空调、照明各一次只读请求；不发起购电 | 校内直连 HTTPS 实测 TLS EOF、HTTP 返回 200；校外公网出口 HTTP 返回 302 跳转至有效 `*.buaa.edu.cn` 证书的 HTTPS 并返回 200；不关闭 TLS 校验。读数异常不展示估算值 |

Direct 的 Python 协议链已用授权账号完成 SSO → OAuth → token → 宿舍详情，目录和两类电表详情均返回 200。Core Direct 与 WebVPN 路线均已通过 `core-live feature=dormitory` 真实账号只读验证，认证和快照均为 PASS，快照均返回两类电表。

### 2026-12-26 公网出口电表接口 302 升级 HTTPS 实证

2026-12-26 在非北航校内公网出口（外校校园网直连与 Android 真机）对两个无需认证的公开端点实测：

- `GET http://shsd.buaa.edu.cn/PubBuaa/QueryIdData` 返回 `HTTP/1.1 302 Moved Temporarily`（`Server: none`，137 字节 HTML），`Location: https://shsd.buaa.edu.cn/PubBuaa/QueryIdData`；跟随至 `https://` 后校验 `CN=*.buaa.edu.cn`（GlobalSign）成功并返回 `200 OK` JSON 数组。
- `GET http://shsd.buaa.edu.cn/BuaaPay/Meter?id=<id>` 返回 `HTTP/1.1 302 Moved Temporarily`（`Server: none`，137 字节 HTML），`Location: https://shsd.buaa.edu.cn/BuaaPay/Meter?id=<id>`；跟随至 `https://` 后返回 `200 OK` JSON。
- 校内直连路径同期复测仍为 `http://` 直返 `200 OK`、`https://` 触发 TLS EOF，因此客户端维持以 `http://` 发起请求，并在收到 3xx 时严格校验同主机、同路径、同查询参数升级至 `https://`（最多 1 跳），目录已升级时同一快照内的后续单表请求直接复用 `https://`。
