# 应用服务合同

## 概念

图形宿主和 App 命令通过 Rust Core 使用独立的 Node.js 应用服务（原生 `node:http` + `pg.Pool` + 运行时 `ajv` Draft 2020-12 校验）：启动配置提供更新和公告，Core 解释学校请求的更新门控，遥测负责使用统计及数据删除。接口和字段以 [JSON Schema](app-service.schema.json)、[Core 客户端](../../crates/ubaa_core/src/app_service/)和[服务端实现](../../services/app_service/src/)为准。部署与保留期见[部署手册](../runbooks/app-service.md)和[隐私政策](../site/tech/privacy-policy.md)。

- **单一 Schema 真源与三端一致性**：
  - 服务端 [`schema.ts`](../../services/app_service/src/schema.ts) 直接加载 `app-service.schema.json` 并用 `ajv` / `ajv-formats` 运行时校验请求与响应（无代码生成编译脚本）。
  - Rust Core [`tests/dimensions.rs`](../../crates/ubaa_core/src/app_service/tests/dimensions.rs) 核对 `Feature::ALL` 与 `ErrorKind::ALL` 与 Schema 枚举严格一致。
  - Dart 侧在 [`bridge/app_service.dart`](../../packages/ubaa_app/lib/src/bridge/app_service.dart) 使用穷尽 `switch` 将 `FeatureId` 映射到 Bridge `Feature`，由编译器保障新增枚举零遗漏。
  - Schema 版本由 `just contract-version-check`（`scripts/check/contract-versions.sh`）核对 `crates/ubaa_core/src/app_service/mod.rs`、`services/app_service/src/schema.ts` 与 `app-service.schema.json` 三处一致。

## 不变量

- **与学校隔离。** 只使用独立 transport 和构建配置的服务地址，不做 Direct/WebVPN 转换、不携带学校凭据、不跨主机跳转。Release 必须校验 HTTPS；非 Release 仅可显式联调本机回环。无有效地址、渠道或版本时整体停用；硬关闭时不显示可用统计开关。普通诊断和主动完整报告均不自动上传。

<a id="3-同意与开关"></a>
<a id="31-状态"></a>

- **宿主确认和统计权限独立。** GUI 在登录或恢复会话前检查本机是否已接受当前政策。用户拒绝时保留账号材料并停留在登录页。确认前，GUI 只重试已标记的数据删除。共享状态分为未询问、已同意和需要重新同意。命令模式不弹窗、不获取启动配置，未同意当前政策时不发送应用服务请求。
- **统计开关由 Core 保存。** 首次同意默认开启统计。政策升级保留安装 ID 和统计开关，旧构建不能覆盖较新的政策版本。SQLite 保留旧列 `basic`。当 `accepted_policy` 为空时，Core 统一返回 `Unasked`。同意时优先保留已有开关值。若开关值为空且原记录为 `basic = 1`，统计保持关闭。同意后将 `basic` 清零。关闭统计会清空待发批次和计数，更新检查和公告仍可使用。
- **政策正文单一来源。** [隐私政策](../site/tech/privacy-policy.md)嵌入 GUI 与命令构建，供离线阅读。收集项目、目的、接收方、存储地点、保留期或用户权利变化须升政策版本；仅修正文案不升版，正文变化仍更新摘要。

<a id="7-用户派生标识与年级"></a>

- **最小统计。** 安装 ID 为随机标识；仅确认了当前账号时可按白名单发送学号派生标识及年级，不上传学号原值。服务器再用私有密钥派生去重键并仅保存服务端结果。未知年级不猜测；无账号只统计设备；分钟级聚合不含安装或用户标识。不得上传原始响应、凭据、私人内容或任意错误文本，不保存 IP 或请求正文。启动配置不带安装或用户标识，公告已读状态留在本机。
- **批次与删除互斥。** 未确认批次与待发计数均属于待发数据；批次冻结后以相同身份重试，重复提交只计一次。删除先持久标记并停止入队和上传，成功后原子清理队列、轮换安装 ID 和清标记；失败保留标记。服务端按安装以事务级 PostgreSQL advisory lock 串行处理上报与删除，对旧 ID 拒收。
- **门控只限制学校请求。** 门控仅在已同意、同渠道且当前版本低于最低版本时生效。本地日程、缓存和导出继续可用。只有有效启动配置可以设置或解除门控；未知状态或请求失败保留原记录。门控防止已知不兼容的学校请求，不用于强制升级。
- **兼容与发布。** 删除或重释响应字段须同步升级客户端、Schema 和服务端校验；兼容扩展只加可选字段或枚举值。先使服务端理解新增白名单维度，再发布会上报该维度的客户端；汇总先计算再清理过期明细。来源取舍见[应用服务对照](../protocol/parity/app-service.md)。

## 直装更新清单

`GET /v1/update/manifest` 只读本机发布清单，与启动配置共用按 `X-Real-IP` 限流的额度。携带 Cookie 或 Authorization 返回 400，超限返回 429。未发布时返回 404，清单损坏或读取失败返回 500，两个错误响应均禁止缓存。

成功返回 200 和 `application/json`，允许公开缓存 60 秒。`schema` 为 1，`version` 为三段数字版本号，`build` 为数字字符串。`bhpan` 提供公开分享标识 `share_id` 和目录 `["v<version>", "<build>"]`。服务端不访问云盘，也不返回临时授权。

`assets` 只列出八个直装包，每项包含文件名 `name`、字节数 `size`、64 位小写十六进制 `sha256` 和备用地址 `mirror_url`（`https://download.ubaa.top:10443/releases/v<version>/<build>/<name>`）。客户端仅在 `version+build` 与启动配置的 `latest_version` 一致时下载，交付前核对整包大小和摘要。

## 错误语义

- 遥测收到成功回执即结束批次（包含重复提交）；已识别的负载拒绝丢弃批次，安装删除回执结束该批次。未识别响应、超时、限流及暂时服务故障按有界策略重试相同批次。具体 HTTP 状态、机器码及重试条件以[服务端路由](../../services/app_service/src/server.ts)和 [Core 上传实现](../../crates/ubaa_core/src/app_service/upload.rs)为准。
- 删除是幂等的；失败或结果未知保持删除标记并停用上传。
- 无效或取不到启动配置不阻断本地功能，也不覆盖最后有效配置。门控状态读失败只记录安全诊断，当次学校请求照常；生效时返回不可重试的 `update_required`，已发批次保留逐项结果，未发项不得发送。
