# 宿舍位置与房间电量

## 当前规则

“校园 → 宿舍查询”复用当前路线的 SSO 会话，经北航应用 OAuth 建立公寓系统会话，再读取本人宿舍位置。系统按校区选择对应公开电表目录：沙河校区在 `shsd.buaa.edu.cn` 同时提供 `[空调]` 与 `[照明]`；学院路校区在 `shsd.buaa.edu.cn` 提供照明表（无方括号后缀），并在独立主机 `https://xylktsd.buaa.edu.cn` 提供空调表（`room` 为 `<数字>空调`）。系统用校区、楼栋数字（无数字楼名如 `留学生公寓` 支持精确名称/地址前缀回退）、副楼/方位标记（沙河 `B/N/Z` 对应 `北楼/南楼/中楼`、楼名自带 `北楼/南楼/中楼/东/西`）、楼层和房号匹配电表，并核对清洗 `\r`/`\n` 后的 `address` 末段与 `room` 一致（防止上游错录房号串表）；同类电表不唯一时不猜测。

电费页面模板明确把 `remain` 显示为“剩余电量（度）”，把 `price` 显示为电价。应用以万分之一元为单位保存和展示单价，用同一单价估算参考金额并四舍五入到分。例如，剩余 100 度、电价 0.4883 元/度时，参考金额为 48.83 元。`money` 在缴费页面表示支付金额，不能当作余额。

以下是客户端的错误处理规则。异常分支用脱敏 Fixture 验证，未据此推断学校实际返回这些错误。

- 换取公寓 token 和读取学号时，缺少整数 `code` 按响应结构异常处理。HTTP 401 或明确的非零业务码才触发一次公寓会话恢复。
- 公开电表目录和读数接口返回 HTTP 401 时，按访问被拒处理，保留状态码，不触发主会话恢复。WebVPN 网关 302 跳转至 `/login` 仍触发主会话恢复。
- 单表请求超时、服务拒绝访问或读数校验失败时，保留宿舍位置和其他成功读数，并提示哪块表读取失败；电表匹配不唯一、未找到、缺少可匹配字段或单表读取失败时同时附带结构化诊断错误写入本地诊断。目录失败、非法跳转、会话失效和需要切换路线的错误继续向上返回。

### 2026-12-20 新端点来源对照

证据来自当前会话明确授权的 SSO/OAuth 只读抓包、`https://gy.buaa.edu.cn/wxweb/` 公开前端、宿舍缴费公开页面和 Direct 只读请求。原始个人数据、Cookie 与 Token 仅保存在仓库外的本地取证目录，不进入 Fixture 或本文。

| 操作 | 引导与 service | 重定向及最终 URL | Cookie/Session/Token 作用域 | 方法、精确参数 | 头与编码 | 加密/签名 | DTO/解析 | 缓存、并发、重试 | 错误与产品含义 |
|---|---|---|---|---|---|---|---|---|---|
| 公寓 OAuth | `GET app.buaa.edu.cn/uc/api/oauth/index`，参数 `redirect=https://gy.buaa.edu.cn/appsys/buaaCASLogin/oauthLogin`、`appid=200200324171610684`、`state=STATE` | 未登录经应用 CAS 到 `sso.buaa.edu.cn/login`；认证后由 OAuth 返回 `code/state`，请求公寓回调，最终 302 到 `/wxweb/#/buaaCASLogin` | 复用当前路线 SSO Cookie；公寓会话只在 `gy.buaa.edu.cn` | 全部 GET，无正文 | HTML 导航，不转发宿舍或电费数据到 SSO | 无新增；校验回调 `state` | 回调必须同时有非空 `code` 和匹配 `state` | L2 单飞，最多 10 次有界白名单跳转 | 未知主机、路径或回调参数为协议错误 |
| 公寓 token | OAuth 回调建立会话后 `POST /appsys/buaaCASLogin/caslogin` | 最终 URL 保持该 API | 新 token 与学号封装为脱敏 `DormitoryCredential`，仅放当前路线内存 `CredentialState`，不写入 Bridge 或诊断导出 | JSON `{"t":毫秒时间戳}` | `Content-Type: application/json; charset=UTF-8`，Origin/Referer 为公寓站 | 无 | `code=0` 且非空 `token` | 路线内缓存；失效后清理并恢复一次 | 缺 token 或非零业务码为业务认证/协议错误；网关 302 `/login` 或 SSO 200 登录页触发主会话重认证 |
| 当前学号 | 公寓 token 已就绪 | `GET /appsys/sys/user/info`，最终 URL 不变 | 请求头 `token` 仅发公寓域 | 无查询参数、无正文 | JSON Accept | 无 | `code=0`，读取 `user.username` 字符串 | 随 `DormitoryCredential` 在当前路线内存缓存复用 | 非零业务码或 HTTP 401 清理旧凭据；不把学号展示在页面或导出至脱敏诊断 |
| 本人宿舍 | 已取得 `user.username` | `POST /appou/person/search/queryPersonDetailInfoByPersonsn`，最终 URL 不变 | 同一公寓 token 与 Cookie | URL 参数 `t=timestamp=毫秒时间戳`、`personsn`、`accessKey`；正文长度为 0 | 空正文，JSON 响应 | `MD5(personsn + "SQ" + Asia/Shanghai 当前时间 yyyyMMddHHmmss)`；四次独立样本验证 | `code=0`；`personvo.bedCode` 字符串；`dormitoryinfo` 按 `校区-区域-公寓-楼层-房间-床位` 六段解析 | 无离线缓存；不在后台刷新 | 结构变化报错；不保存或展示其他个人字段 |
| 电表目录 | 不需要业务认证 | `GET http://shsd.buaa.edu.cn/PubBuaa/QueryIdData`（沙河空调/照明 + 学院路照明；校外公网返回 302 升级同主机 `https://`，允许最多 1 次严格同主机同路径同参数升级）；`dormitory.campus == "学院路校区"` 时追加 `GET https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData`（学院路空调，直连实测 HTTPS 直接 200） | 公开目录，不发送公寓 token 或 SSO 凭据 | 无参数、无正文 | UTF-8 JSON 数组 | 无 | 每项读取 `id/address/campus/building/floor/room` 并绑定来源主机；`address` 清洗 `\r`/`\n` 且校验末段与 `room` 一致；只保留结构，不提交原始全量目录 | L1 进程内内存 + L2 本地加密 SQLite（30 天 TTL）仅缓存当前宿舍位置对应的唯一双表定位绑定，不保存原始目录或实时余额；命中时跳过全量目录直接查读数，换宿舍、超 30 天或读数返回 4xx/500/地址不一致时自动回源重拉 | 学院路双源单方临时故障或解析失败时保留另一源读数并提示；同类多项不唯一则提示人工核对；跨主机或非同路径 HTTPS 跳转按协议错误处理 |
| 电表读数 | 目录中已唯一匹配 ID | 按候选所属主机请求 `GET http(s)://shsd.buaa.edu.cn/BuaaPay/Meter?id=<id>` 或 `GET https://xylktsd.buaa.edu.cn/BuaaPay/Meter?id=<id>`（`shsd` 目录或首表已升级 HTTPS 时同主机直接复用 `https://`） | 公开只读，不发送认证材料 | `id` 为对应主机目录整数 ID | UTF-8 JSON | 无 | 校验响应 `id` 及清洗 `\r`/`\n` 后的 `address` 与候选一致；读取 `meterNo/remain/price/readingTime` | 最多空调、照明各一次只读请求；不发起购电 | 校内直连 `shsd` HTTPS 实测 TLS EOF、HTTP 返回 200，公网 302 升级 HTTPS 返回 200；`xylktsd` 实测 HTTPS 直连返回 200（`http://` 302 至 `https://`）；不关闭 TLS 校验。读数异常不展示估算值 |

Direct 的 Python 协议链已用授权账号完成 SSO → OAuth → token → 宿舍详情，目录和两类电表详情均返回 200。Core Direct 与 WebVPN 路线均已通过 `core-live feature=dormitory` 真实账号只读验证，认证和快照均为 PASS，快照均返回两类电表。

### 2026-12-26 公网出口电表接口 302 升级 HTTPS 实证

2026-12-26 在非北航校内公网出口（外校校园网直连与 Android 真机）对两个无需认证的公开端点实测：

- `GET http://shsd.buaa.edu.cn/PubBuaa/QueryIdData` 返回 `HTTP/1.1 302 Moved Temporarily`（`Server: none`，137 字节 HTML），`Location: https://shsd.buaa.edu.cn/PubBuaa/QueryIdData`；跟随至 `https://` 后校验 `CN=*.buaa.edu.cn`（GlobalSign）成功并返回 `200 OK` JSON 数组。
- `GET http://shsd.buaa.edu.cn/BuaaPay/Meter?id=<id>` 返回 `HTTP/1.1 302 Moved Temporarily`（`Server: none`，137 字节 HTML），`Location: https://shsd.buaa.edu.cn/BuaaPay/Meter?id=<id>`；跟随至 `https://` 后返回 `200 OK` JSON。
- 校内直连路径同期复测仍为 `http://` 直返 `200 OK`、`https://` 触发 TLS EOF，因此客户端维持以 `http://` 发起请求，并在收到 3xx 时严格校验同主机、同路径、同查询参数升级至 `https://`（最多 1 跳），目录已升级时同一快照内的后续单表请求直接复用 `https://`。

### 2026-12-26 沙河副楼消歧与学院路双源（`shsd` + `xylktsd`）公开目录实证

2026-12-26 拉取公开页面与全量目录完成实证：

- `http://shsd.buaa.edu.cn/PubBuaa` 顶部导航显式区分两个入口：「学院路照明表及沙河照明空调表」（`http://shsd.buaa.edu.cn/PubBuaa`）与「学院路空调表」（`http://xylktsd.buaa.edu.cn/PubBuaa`）；`http://xylktsd.buaa.edu.cn/BuaaPay` 前端同样调用 `/BuaaPay/Meter`。
- `http://shsd.buaa.edu.cn/PubBuaa/QueryIdData`（6,745 条，1,322,463 B）：
  - 沙河校区 4,427 条（1~4 号公寓各分 `北楼/中楼/南楼` 共 12 栋），全部带 `[空调]`（2,221）或 `[照明]`（2,206）；`沙河2号公寓中楼` 2 楼 18 条在后缀前含字面 `\n`（如 `2公寓中楼-2-201\n[空调]`）；按 `(campus, building_num, wing, floor, room, kind)` 0 碰撞。
  - 学院路校区 2,318 条（14 栋，无方括号后缀，全为照明表），其中 `本部南区11东` 与 `本部南区11西` 各楼层房号严格不重叠，按 `(campus, building_num, floor, room)` 0 碰撞。
- `https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData`（`http://` 302 升级至 `https://`，直连 `https://` 直接返回 200，2,126 条，419,220 B）：
  - 全部为 `学院路校区` 12 栋学生公寓空调表（3/5/6/7/9/10/11东/11西/12/16/20/21 号楼），其中 2,087 条学生房满足 `address` 末段与 `room="<纯数字>空调"` 一致（按 `(campus, building_num, floor, room_digits)` 0 碰撞），其余 39 条为值班室/宿管/备用/未知公共表；1 号楼（留学生公寓）与 8 号楼暂无空调表条目。
- 实证补充：PR #188（`oNya685`）已获授权完成学院路真实账号 Direct 只读验证，确认学院路 `campus == "学院路校区"` 且 `https://xylktsd.buaa.edu.cn/PubBuaa/QueryIdData` 与 `/BuaaPay/Meter?id=<id>` 直连返回 200；WebVPN 路线下的 `xylktsd.buaa.edu.cn` 连通性仍待获授权后补测。
