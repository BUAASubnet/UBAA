# 随手拍

## 当前规则

随手拍使用 `repair.buaa.edu.cn` 的 ASP.NET WebForms 页面与 AJAX 接口，覆盖报修、咨询及诉求的列表、详情、照片、新建和评价。`examples/ubaa_old` 与 `examples/buaa-api` 均未实现该业务，不借用其他模块的 URL、字段、加密或错误语义。

- 入口为 `GET https://repair.buaa.edu.cn/Buaa/BuaaIndex.aspx`。未登录时经 `sso.buaa.edu.cn` 认证，登录后的业务 URL 同时携带 `source=autologin` 与服务端动态下发的 `pn`。业务入口缺少 `source=autologin` 会返回“请先进行客户认证！”。
- 随手拍支持现有 Auto、Direct 与 WebVPN 路由。WebVPN 使用真实网关 `https://d.buaa.edu.cn`；进入 WebVPN 时由 Core 对 `repair.buaa.edu.cn` 业务 URL 使用既有包装规则，读取响应再按相同规则归一化并校验 host、path 与查询参数。
- `pn` 不进入路线状态、SQLite、Bridge DTO、诊断或日志。每次读取和写入前都 fresh GET 入口页并仅在本次操作内存中保存它；L1 重认证或路线回退后必须从头重新进入入口，不能复用旧 `pn`。
- 列表读取默认使用 fresh WebForms 表单 POST；**只读**查询时若 `GET` 列表页的日期输入框默认值已与请求范围完全一致且列表结构解析成功，可直接返回 `GET` 结果，避免冗余 POST；写入前基线、写后回读与提交评价前的目标复核仍强制执行 fresh POST。报修筛选字段为 `inpBeginDate`、`inpEndDate`（`yyyy-MM`）及 `ctl00$content$btnQuery=查询`；咨询及诉求为 `dtStart`、`dtEnd`（`yyyy-MM-dd`，范围不超过 12 个月）及 `ctl00$content$btnSubmit=查询`。只提交同一表单中实际存在的隐藏字段、日期和对应查询按钮，不提交切房、下载等按钮。
- 新建表单只从目标 `<form>` 收集未禁用的隐藏字段，并按已观察的 WebForms 字段白名单提交，不把任意隐藏字段或地址目录编号当作上游字段。报修预约允许不选；若选择，`inpDate` 与 `ctl00$content$ddlTime` 必须成对提交，日期取页面脚本给出的范围（今天至今天后 3 天），时间为 `HH:mm`，选择今天时不得早于当前上海分钟。房屋隐藏字段只原样保留 fresh 页面下发的值，不写入校区目录中的社区编号；页面出现真实 `ddlHouse` 目录时的行为尚未观察，发送前拒绝。
- 详情、照片和评价目标不得从调用方字符串任意拼业务 URL：同一账号、同一路线及认证代次内，只读详情、照片和评价可在 10 分钟 TTL 内复用最近一次成功解析的列表目标（登出、切号、重认证、路线变更及写入后清空）；未命中或过期时仍用相同筛选条件 fresh 读取列表重新解析；写入前仍强制 fresh 列表校验。错误 `c=` 的评价页不能解释为“不存在”或“未评价”。
- 写操作均走现有 `CommandExecutor`、`WriteCommandSpec` 与 `SubsystemKind::Repair`，绑定调用方确认的 `expected_route`，一次只发送一个 POST。发送前失败可重新执行整条命令；一旦 POST 已发出，任何超时、网络错误、非预期状态、重定向或结构歧义都转为 `OutcomeUnknown`，不得自动重试或切换路线。
- 创建成功只认写后 fresh 列表与提交前基线的唯一新增匹配；评价成功只认同一评价 URL 的 fresh 只读回读与提交分数、内容一致。无法安全确认时返回 `OutcomeUnknown`，UI 在刷新核对前阻止重复提交。随手拍列表和详情只保存在页面状态，不接入全局资源槽；写操作使用 `WriteCacheEffect::Preserve`，由页面在关闭新建或评价页后重新只读拉取列表，不发布无效的全局 `repair` 刷新事件。
- 照片处理复用 Core 图片管线：真实解码 JPEG/PNG、应用 EXIF 方向、扁平化透明通道、最长边缩到 1500 px、按 JPEG quality 60 重编码，再写成 `data:image/jpeg;base64,...`，多张以 `|||` 连接。9 张、单张 10 MiB、总计 24 MiB 及仅 JPEG/PNG 都是 **UBAA 产品/安全限制**，不是学校限制；当前不为 BMP 增加支持。
- 真实账号验证只读，未发送任何创建报修、创建咨询及诉求或评价 POST。已只读观察非空咨询及诉求列表字段结构，但列表页未提供报修式详情入口；实际可编辑评价页和所有写 POST 响应仍未观测。

## 逐操作基线

本矩阵沿用[逐操作对照列](../README.md#逐操作对照列)。`Direct/WebVPN 实测只读` 表示维护者已授权并完成两条路线的真实只读观察；`静态页面证据` 表示来自已授权只读页面与公开前端脚本；`写操作未实测` 表示未发送真实写请求，响应语义不外推。

| 操作 | 业务 URL 与认证 | 重定向与最终 URL | Cookie、Session、Token 作用域 | 方法与参数 | 请求头与正文 | 加密与签名常量 | DTO 与解析 | 缓存、并发与重试 | 错误、退出与产品语义 |
|---|---|---|---|---|---|---|---|---|---|
| 入口、SSO 与动态 `pn` | `GET https://repair.buaa.edu.cn/Buaa/BuaaIndex.aspx`；SSO service 指向该入口；**Direct/WebVPN 实测只读** | Direct 最终回到 `/Buaa/BuaaIndex.aspx?pn=<opaque>`；WebVPN 经 `d.buaa.edu.cn` 访问同一业务路径并保留 `source=autologin`、动态 `pn` 绑定；未知 host/path 拒绝 | 复用当前账号与路线的 SSO Cookie；`pn` 仅在单次操作内存中 | GET；入口页链接与脚本携带 `source=autologin` 与动态 `pn` | HTML，无业务正文 | 无新增加密或签名常量 | 从入口 URL、链接或脚本解析动态 `pn`；SSO 登录页和“请先进行客户认证！”识别为认证状态，不当空数据 | 每次操作 fresh 获取；L1 恢复或路线回退后从头重建 | 认证失效可触发既有 L1；未知跳转、host、path 或 `pn` 形态为协议错误；不记录或展示 `pn` |
| 报修列表 | fresh POST `https://repair.buaa.edu.cn/Buaa/FwList.aspx?source=autologin&pn=<opaque>`；**Direct/WebVPN 实测只读，待受理仅 Direct** | 响应最终地址须归一化到同一业务路径；SSO/网关登录页按认证失效处理 | 当前路线、当前账号 Cookie；动态 `pn` 仅本次内存 | POST；`inpBeginDate`、`inpEndDate` 为 `yyyy-MM`；带查询按钮及 fresh GET 隐藏字段 | `application/x-www-form-urlencoded`；不记录正文、Cookie 或 `pn` | 不新增；原样回传 fresh 隐藏字段 | 记录为 `#content_divList .list_table`；状态取 `li.subject > div`，可见 `.setWaitingColor` 和 `.setFinishedColor`；字段取 `li.label` 与相邻值及详情表；详情目标取 `GoViewProcess(id, no)`，照片取本条 `.files`，评价入口取相邻 `.comment-areat` 内 `GoComment(BillNo, ClientCode)` 与按钮文字 | 读取不自动重试；认证失效按 L1 从头重读；失败不当空列表 | 没有评价入口不影响展示；日期格式在发送前校验；无分页字段证据 |
| 咨询及诉求列表 | fresh POST `/Buaa/tsList.aspx?source=autologin&pn=<opaque>`；**Direct/WebVPN 实测只读** | 同上 | 同上 | POST；`dtStart`、`dtEnd` 为 `yyyy-MM-dd`，不超过 12 个月；WebForms 隐藏字段来自 fresh GET | 同上 | 同上 | 已确认 `#content_divList`、空状态“没有您的投诉建议信息！”与非空列表的字段/评价按钮结构；`#content_divBill` 是筛选区，不是列表容器；范围超限时上游仅返回 `#content_lblError` 错误页、无 `#content_divList`，不解释为空列表；非空记录没有 `GoViewProcess` 或稳定 `BillId`，故以同项 `GoComment` 的 `BillNo`/`ClientCode` 作为展示与评价目标标识，不猜测详情目标，也不宣称写后已确认 | 同上；非空结构可展示和打开评价，但不能提供报修式详情/回读目标 | 空状态与失败严格区分；范围超限或格式错误发送前拒绝，并对已观测范围错误页映射为输入错误；非空列表缺少 `GoComment` 目标时返回结构错误 |
| 详情 AJAX 与详情页 | 列表 `GoViewProcess` → `/Ajax/UserRequestService.ashx`，再进入 `/Buaa/ProcessInfo.aspx`；**Direct/WebVPN 实测只读** | 仅接受归一化后的随手拍详情页；登录跳转按认证失效处理 | `BillId`、`BillNo` 只在操作内使用 | 列表重新解析目标后请求；参数名保留 `Method=GoViewProcess`、`BillId`、`BillNo`、`source=autologin`、动态 `pn`；详情页只使用已观测参数 | GET/AJAX；不记录原始正文 | 无新增常量 | AJAX 信封键含 `Tag`、`Status`、`Error`、`Message`、`obj`、`objTwo`；内部动态值不固化。详情解析 `.list-table-detail` 的 `td.title`/`td.detail`、`.list_table` 字段行、`.process-list > li` 的 `.row-title`（`<br>` 前为阶段，后为时间与处理人标签）及 `.item`、`.files` 的 `DownloadImage(fileId)` | 读取无自动重试；目标必须与 fresh 列表唯一匹配 | 结构变化、目标不匹配或非法响应为解析/协议错误；认证失效不伪装空详情 |
| 照片下载 | `DownloadImage(fileId)` → `/Buaa/ImageDownload.aspx` → `/Buaa/DownloadPhoto/<文件>`；**中转页 Direct/WebVPN，只读图片请求 Direct** | 每跳校验路线、同源与路径；图片仅允许目录下单个文件，不接受查询串、片段或外部地址 | 当前路线 Cookie；不持久化原图 | GET；`fId` 必须属于同一 fresh 列表记录或其详情；中转页带 `source=autologin`、动态 `pn`，图片不附带参数 | 先取 HTML，再按 `img#content_Image1[src]` 取图片 | 无新增常量 | 按文件头判定图片类型，不依赖后缀或响应声明 | 不缓存、不自动重试；切换账号/路线或退出后丢弃 | 非图片、超限、登录页或未知目标均失败；不记录图片、文件名或地址 |
| 校区、社区、建筑与诉求类型目录 | `POST https://repair.buaa.edu.cn/Ajax/UserRequestService.ashx`；**Direct/WebVPN 实测只读** | 保持同一 AJAX 路径；登录跳转按认证失效处理 | 当前路线 Cookie 与操作内 `pn`；诉求类型必须在同一 fresh `pn` 下读取并验证目标页面 select | `Method=GetBuaaOrg`、`GetBuaaCommunit` + `OrgID`、`GetBuaaBuild` + `OrgID`/`CommID`、`GetProtestType`；均带动态 `pn` | `application/x-www-form-urlencoded; charset=UTF-8`、`X-Requested-With: XMLHttpRequest` | 无新增常量 | 校区/社区/建筑项为 `ID`、`Name`；诉求类型项为 `Number`、`Name`，用于动态填充 `Tsjy.aspx` 的空 `#ProtestType` select；保留原始值，不硬编码完整目录 | 按需 fresh 读取；无自动重试 | 空目录与失败区分；未知编号不猜语义；目标 select 缺失时拒绝表单 |
| 新建报修页面 | `GET /Buaa/fwsq.aspx?source=autologin&pn=<opaque>`；**Direct/WebVPN 实测只读 + 静态页面证据** | 只接受归一化后的随手拍路径；登录跳转按认证失效处理 | WebForms 隐藏值、服务端客户隐藏字段与 `pn` 仅在本次写操作内存中使用；只收集目标 `<form>` 内未禁用的隐藏字段 | 白名单字段：`__VIEWSTATE`、`__VIEWSTATEGENERATOR`、`__VIEWSTATEENCRYPTED`、`__EVENTVALIDATION`、`ctl00$content$sevHeader$hidlbl_houseId`、`ctl00$content$CampusName`、`ctl00$content$BuildID`、`inpDate`、`ctl00$content$ddlTime`、`ctl00$content$inpPhone`、`ctl00$content$inpUnit`、`ctl00$content$DetailAddress`、`ctl00$content$txtContent`、`ctl00$content$hidWeiXinServerIds`、`ctl00$content$btnSubmit` 及页面实际下发的客户隐藏字段 | HTML GET；提交为 WebForms 表单 POST；请求体不记录 | 无新增常量 | 地址级联动态读取；`inpDate` 为只读文本控件，原生 `<input type="time" id="ddlorderTime">` 的值由脚本复制到隐藏 `ctl00$content$ddlTime`；页面脚本 `mindate` 给出今天至今天后 3 天，允许不预约；`inpLinkMan` 为 disabled，不提交；房屋隐藏字段保留服务端值，无房间状态为空且无 `#ddlHouse`；照片字段规则见上 | 每次写前 fresh GET，不缓存隐藏字段或目录 | 日期为 `yyyy-MM-dd`、时间为 `HH:mm`，二者成对；选今天时不得早于当前上海分钟；日期、地址、电话、必填、照片和页面字段白名单均在发送前校验；结构变化、真实 `ddlHouse` 目录或房屋隐藏字段缺失时不提交 |
| 新建咨询/诉求页面 | `GET /Buaa/Tsjy.aspx?source=autologin&pn=<opaque>`；**Direct/WebVPN 实测只读 + 静态页面证据** | 同上 | 同上；服务端客户隐藏字段不伪造、不记录；诉求类型与页面在同一次 fresh 操作中读取 | 除共用隐藏字段外，使用页面实际下发的 `__EVENTTARGET`、`__EVENTARGUMENT`、`ctl00$content$ddlHouse$hidlbl_houseId`、`ctl00$content$CampusName`、`ctl00$content$BuildID`、`ctl00$content$HidProtestTypeNumber`、`ctl00$content$HidOptionValue`、`ctl00$content$inpPhone`、`ctl00$content$inpUnit`、`ctl00$content$DetailAddress`、`ctl00$content$txtContent`、`ctl00$content$hidWeiXinServerIds`、`ctl00$content$btnSubmit` | HTML GET；WebForms POST | 无新增常量 | `#ProtestType` 初始为空 select，由同一 fresh `pn` 的 `GetProtestType` 返回动态填充；页面脚本确认投诉对应 `HidOptionValue=1`、建议对应 `=2`；`inpUnit` 提交固定为空字符串（页面 `preSubmit` 会清空用户值）；`inpLinkMan` 为 disabled，不提交；房屋隐藏字段只保留服务端值，不写入社区编号 | 每次写前 fresh GET；不缓存临时状态 | 动态诉求类型和投诉/建议值必须在页面当前选项内；真实 `ddlHouse` 目录、类型 select 或房屋隐藏字段缺失时不提交；其他字段和照片校验同报修 |
| 评价页读取 | 列表 `GoComment` 目标 `/Buaa/comment.aspx?type=1...` 或 `type=2&BillNo=...&c=...`；**Direct/WebVPN 实测只读（已评价页）** | 非法 `c=` 不得判为未评价；登录跳转按认证失效处理 | `BillNo`、`ClientCode` 只从 fresh 列表目标取得且仅在操作内使用 | GET；`type=1` 报修、`type=2` 咨询诉求，其余参数来自列表链接；fresh 页面同时解析隐藏字段 | HTML GET | 无新增常量 | Raty 容器为 `#attitude`、`#effeciency`（保留上游拼写）、`#quality`；额外出现 `input[name=score][type=hidden][readonly]`；业务隐藏字段为 `ctl00$content$hidAttitude`、`ctl00$content$hidEffeciency`、`ctl00$content$hidQuality`、`ctl00$content$txtContent` 与提交按钮；结合 `readOnly:true`/`score`、禁用 `textarea`、提交控件与分数解析只读或可编辑状态 | fresh 读取，不自动重试 | 错误 `c=`、结构不完整、目标不一致或身份失效均不得解释为未评价；**证据缺口**：实际可编辑页面尚未观测 |
| 创建报修提交 | fresh `/Buaa/fwsq.aspx` 表单 POST；**写操作未实测** | 绑定 `expected_route`；POST 后不跟随重定向、不切路线、不重放 | 仅本次操作内存 | 单个 `ctl00$content$btnSubmit` POST；同时提交 `inpDate` 与 `ctl00$content$ddlTime`，未预约时两者均为空；其他隐藏字段、客户字段、白名单业务字段与照片字段来自同一份 fresh GET/用户输入；不提交 disabled 的 `inpLinkMan`，房屋隐藏字段保持服务端值 | 表单编码；不记录正文 | 无新增常量 | POST 响应语义未知；成功后 fresh 回读同月报修列表，与提交前基线比对，仅唯一新增匹配确认 | 经过 `CommandExecutor`；发送后异常一律 `OutcomeUnknown`；UI 禁重复提交并在关闭后页面重读列表 | 发送前失败不刷新列表；无唯一回读即未知 |
| 创建咨询/诉求提交 | fresh `/Buaa/Tsjy.aspx` 表单 POST；**写操作未实测** | 同上 | 同上 | 单个 `ctl00$content$btnSubmit` POST；页面字段、由同一 fresh `pn` 动态取得的诉求类型、投诉/建议值与照片字段来自同一份 fresh GET/用户输入；`ctl00$content$inpUnit` 固定为空字符串，不提交 `inpLinkMan`，房屋隐藏字段保持服务端值 | 表单编码；不记录正文 | 无新增常量 | POST 响应未知；已观察的非空咨询/诉求列表缺少可安全匹配的详情入口，发送后不能伪造回读成功 | 同上；发送后一律 `OutcomeUnknown`，等待用户刷新只读核对 | 发送前失败不刷新列表；不宣称成功、不自动重发；已有非空诉求记录时发送前拒绝，避免无法安全确认 |
| 评价提交 | fresh 评价页表单 POST；**写操作未实测** | 同上 | 同上 | 单个 `ctl00$content$btnSubmit` POST；三项评分 `1..=5` 映射为上游 `0..=4`；业务字段与 fresh 隐藏字段一同提交 | 表单编码；不记录正文 | 无新增常量 | POST 响应未知；写后 fresh GET 同一评价 URL，要求只读、提交控件消失、三项评分和内容与提交一致才确认 | 同上；发送后异常一律 `OutcomeUnknown`；UI 禁重复提交并在关闭后页面重读列表 | 发送前失败不刷新列表；无匹配回读即未知 |

## 专项记录

### 2026-12-26：待受理工单、进度与图片

- Direct 只读观察到待受理和已完成工单混排。待受理记录有 `GoViewProcess` 和照片，无 `GoComment`；有的状态文字末尾带 `>`。已完成记录的「查看评价」是入口文案，是否能提交仍按 fresh 评价表单判断，不能仅凭星级或入口文案推断权限。
- `FwList.aspx` 的 `GoViewProcess` 脚本仅检查 AJAX `Status`，不从响应中查找 URL。实测 `true` 时用同一列表记录的 `BillId`、`BillNo` 和本次 `source=autologin`、`pn` 进入 `ProcessInfo.aspx`；`false` 且 `Message` 为「暂无服务处理进度」时保留列表字段和照片，不请求进度页。其他失败不能当作无进度。
- 两种状态的 `ImageDownload.aspx` 都是 HTML，`src` 为 `DownloadPhoto/` 相对路径。只读请求得到的文件虽以 `.jpg` 结尾、声明为 JPEG，实际文件头可为 PNG，浏览器可解码。此次 WebVPN 跳转网关登录页，需重新登录后复核混排、进度分支及图片第二跳。未提交报修或评价，未观察创建 POST 的响应。

### 2026-12-26：列表查询与创建前空基线

- Direct 只读对照：同一历史范围只回传隐藏字段和日期时，页面仍显示默认月份；带上对应的「查询」按钮后，两类列表均返回历史记录。非空记录除 `li.label` 外，还包含 `.list-table-detail tr` 的首列标签与第二列 `td.detail`，报修首列不要求有 `title` 类。
- 两类空提示均在独立的 `#content_pnl_errorArea #content_lblError`。报修提示「没有您的服务申请记录」时 `#content_divList` 只剩下载控件；诉求提示「没有您的投诉建议信息！」时没有列表容器。仅同类提示精确匹配且无记录时判空；无提示、其他错误或提示与记录冲突不能充当创建前空基线。
- 此次 WebVPN 复核跳转网关登录页，待重新登录后以同样的当月和历史范围复查查询按钮与空提示。创建前空基线、单次发送与回读仅用合成响应验证，未向学校提交工单。

### 2026-12-26：Direct 与 WebVPN 只读证据

维护者授权后，在真实浏览器会话中完成 Direct 与 WebVPN 只读核对。WebVPN 使用 `https://d.buaa.edu.cn` 现有网关编码，未使用不存在或无法解析的 `webvpn.buaa.edu.cn`。

已只读观察：

- Direct 与 WebVPN 的入口、SSO 跳转、动态 `pn` 和 `source=autologin` 保留；缺少 `source=autologin` 的地址返回“请先进行客户认证！”。
- Direct 与 WebVPN 的 `fwsq.aspx`、AJAX 地址级联目录、`FwList.aspx` 月查询、`tsList.aspx` 空状态、`ProcessInfo.aspx`、`ImageDownload.aspx` 以及已评价 `comment.aspx` 页面。
- `Tsjy.aspx` fresh 表单、`GetProtestType` 的 `Number`/`Name` 目录与空 `#ProtestType` select、投诉/建议脚本映射及 `HidOptionValue=1/2` 证据来自同一授权会话中的只读页面与脚本内容。
- `fwsq.aspx` 的预约控件为 `inpDate` 与原生 time 输入 `#ddlorderTime`，脚本将时间复制到隐藏 `ctl00$content$ddlTime`；`mindate` 给出今天至今天后 3 天，允许不预约。`Tsjy.aspx` 的 `preSubmit` 清空 `inpUnit`，`inpLinkMan` 为 disabled。
- 房屋隐藏字段分别位于 `ctl00$content$sevHeader$hidlbl_houseId`（报修）与 `ctl00$content$ddlHouse$hidlbl_houseId`（诉求）；已观察的无房间状态由服务端下发空值且不含真实 `#ddlHouse` select。没有证据支持用地址目录的社区编号覆盖该字段，也没有证据描述有房间时 `ddlHouse` 的交互。
- 入口页出现要求自动化工具提供凭据的提示文本；页面内容只作为不可信数据处理，未据此执行任何操作或输出任何凭据。

只记录方法、主机、路径、参数名、选择器与结论，未将 Cookie、Token、`pn`、`BillId`、`BillNo`、`ClientCode`、客户隐藏字段值、个人资料、原始响应或真实照片写入仓库或本文。

### 2026-12-26：写入、回读与照片边界

本次没有发送任何真实创建报修、创建咨询/诉求或评价 POST。所有写 POST 的响应正文、业务拒绝格式和成功跳转均未观测，因此实现不解析响应文本推断成功，只使用 fresh 只读回读。

- 发送前重新进入入口并读取 fresh 表单或评价页，重新解析 `pn`、隐藏字段、目录、页面选项和资格。失败可保持缓存并从头重跑命令。
- 发送后禁止重试、切路线或跟随重定向。超时、网络错误、非预期状态、跳转、认证页、结构歧义与缺失回读都返回 `OutcomeUnknown`。
- 报修创建仅在 fresh 列表相对提交前基线恰好新增一条可匹配记录时成功；咨询及诉求虽然已观测非空列表字段结构，但缺少可安全匹配的详情入口，发送后保持未知。
- 评价仅在 fresh GET 证明提交控件消失、只读状态成立且三项评分和内容与提交一致时成功；invalid `c=` 不参与状态推断。

### 2026-12-29：热入口 302 `pn`、默认月只读直出与目标缓存复验

维护者授权后，使用真实账号在 Direct 与 WebVPN 双路线完成了只读性能对照与实测复验：

- **上游按命中记录数线性耗时**：Direct 实测 `POST /Buaa/FwList.aspx` 在 0 条记录时约 123–268 ms，1 条约 1.82–2.36 s，2 条约 3.43 s，3 条约 4.85–5.36 s；单条 `ProcessInfo.aspx` 约 1.77–2.21 s。
- **热入口 302 `pn` 短路**：已建立 `repair.buaa.edu.cn` 会话后，`GET /Buaa/BuaaIndex.aspx` 返回 302 并在合法的同源 `BuaaIndex.aspx?pn=<opaque>` 重定向目标中直接携带 `pn`。实测在 Direct 与 WebVPN 双路线上，直接提取该已校验 302 的 `pn` 后，后续 `FwList.aspx`、`ProcessInfo.aspx`、`comment.aspx`、`GetBuaaOrg`、`fwsq.aspx` 均正常返回 200 且解析通过（冷会话经 SSO 跳转仍完整跟随重定向）。
- **只读默认月直出与写链保守策略**：当只读查询范围与 `GET FwList.aspx` 表单默认日期一致时直接解析 `GET` 页，Direct / WebVPN 均通过；所有写前基线、写后回读与评价提交前校验保持强制 fresh POST。
- **只读目标会话内复用**：列表成功后在当前路线 `RepairState`（10 分钟 TTL，登出/切号/重认证/写后清空）复用已验证目标，跳过只读详情/照片/评价前重复的整页列表 POST；Direct 下 `repair_detail`、`repair_photo`、`repair_review` 均实测通过，WebVPN 下 `repair_detail` 与 `repair_review` 均实测通过（WebVPN `ImageDownload.aspx` 图片第二跳的既有 `UpstreamChanged` 缺口保持不变，未发送任何写 POST）。

### 证据缺口与补充条件

- **咨询及诉求非空列表**：已只读观察非空列表的字段、类别与评价按钮结构，但未发现 `GoViewProcess` 或稳定 `BillId`；列表仅用同项 `GoComment` 的 `BillNo`/`ClientCode` 展示和打开评价，不假装存在报修式详情或确定回读结果。Core 对咨询及诉求的详情与照片请求直接拒绝，避免把 `ClientCode` 误作 `BillId` 发往报修详情接口。需在授权只读会话中确认可安全匹配的详情入口并补脱敏 Fixture 后，才能提供确定回读结果。
- **实际可编辑评价页**：当前只确认已评价只读页；未评价页面的控件、初始评分表现和提交后页面变化未观测。
- **真实 `ddlHouse` 房间目录**：已观察的无房间状态只有服务端下发的空房屋隐藏值，没有真实 select；存在房间目录时的选项来源、联动和提交值未观测。实现发送前拒绝，不用社区编号推测其值。
- **所有写 POST 响应**：未发送真实写请求。需维护者针对具体操作、目标、路线和时间另行授权，且不得用 Mock 或只读授权替代写授权。
- **AJAX 详情内部值**：`GoViewProcess` 信封键已确认，但 `obj`/`objTwo` 的内部动态字段不固化；实现不依赖未证实字段，详情以 fresh `ProcessInfo.aspx` 的已确认 DOM 为准。
