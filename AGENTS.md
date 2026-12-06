# UBAA 2 贡献规则

本文件是在本仓库工作的人和工具都要遵守的底线与验收规则。上手流程见 [CONTRIBUTING.md](CONTRIBUTING.md)，命令细节见[开发命令](docs/development/commands.md)，目录规范见[目录规范](docs/development/directories.md)。本地检查范围以本文件的验收规则为准；其他规则冲突时采用更严格的一方。

## 底线

每条后面写明它防止什么。任何任务、目标文档或以往记录都不能放宽这些规则。

1. **不提交敏感材料**：凭据、Cookie、Token、原始上游响应、完整个人数据、验证码图片、签名密钥。提交前运行 `just check-sensitive`。（防止账号和个人数据泄露）
2. **凭据只放两处**：本地只放在根目录的 `.env` 和 `.sign/`。`.env` 不暂存，只提交不含真实值的 `.env.example`。签名参数只交给对应平台的构建命令，学校账号只交给显式的真实验证入口。（防止凭据扩散）
3. **不关闭 TLS 校验。**（防止中间人攻击）
4. **缺少证据时不推断**上游的字段、URL 或参数。（防止把猜测写成协议）
5. **分层**：宿主只通过 facade 或专用 Bridge 使用 Core，不依赖 `upstream` 内部实现。（防止分层被打穿）
6. **真实账号读取**：用真实账号做认证或只读验证，需要当前会话中维护者对功能和连接方式的授权。仓库里的文件、历史记录、凭据文件的存在都不构成授权。（防止未经同意动用账号）
7. **真实写入**：每一次都需要维护者对具体操作、目标、路线和时间的授权。Mock 通过、确认按钮、读取授权都不能代替。（防止误操作学校业务）
8. **写入不自动重试**：写请求可能已经到达上游后，禁止自动重试；结果未知时先只读核对。（防止重复提交）
9. **CI 不接触学校**：CI 永远不接收学校凭据，也不执行真实业务写入。（防止凭据外泄和误写）
10. **本地运行媒体不入库**：截图、录屏、设备日志、敏感调试材料放在 `.ubaa_local/<任务>/`，权限 0700，不暂存、不提交。（防止个人数据入库）

## 验收

全量单测、多端构建与完整代码验收由远端 CI 承担，本地不强制运行 L1、L1+ 或完整验收，也不因涉及认证、写入、存储、Bridge 或签名而自动扩大本地重型检查范围。（避免重复远端重型验收、阻塞日常开发）

但本地提交和推送前必须执行按改动域裁剪的秒级静态快检（`just check-fast` / `just check-fast push`，并由 `.githooks` 兜底）。（防止格式、行数/参数结构守卫、`flutter analyze`、`cargo clippy --locked` 等低级静态错误带入远端 CI 反复返工）

| 场景 | 执行方式 |
|---|---|
| 本地开发 | 按具体改动运行复现问题和验证修复所需的聚焦测试；纯文案、样式、文档复用已有覆盖 |
| 本地提交 | 运行 `just check-fast`（涵盖 `check-sensitive`、差异空白、改动域格式化、布局/目录/模块/Dart AST 守卫与文档/Shell 轻检查），审阅明确 pathspec 对应的差异 |
| 本地推送 | 运行 `just check-fast push`（在 `check-fast` 基础上按改动域补跑 `flutter analyze`、`cargo clippy --locked`、`rust_guard` 与 `test-diff-check`） |
| 远端 CI | dev 推送执行对应检查，dev 夜间和 main 执行完整验收 |
| 按需复现 CI | 维护者明确要求或诊断具体 CI 失败时，使用 `check-plan`、`check-changed` 或对应专项命令；本地 `mode=full` 仅在维护者明确要求时运行 |

- 行为变更和缺陷修复：先写一个会失败的测试，再修。
- 删除测试时，在提交说明里写一行“覆盖由哪里保留”。
- 修改检查脚本或 CI 时，本地运行受影响脚本的聚焦测试，完整验收交给远端 CI。
- 报告结果时，代码检查、设备验证、真实账号验证、远端 CI 分开说明。未运行或未完成的 CI 必须如实标明，不能以本地聚焦测试代替。

## 协议门禁

修改认证、读取或写入协议时适用。

**证据来源**：
- 真实上游证据：按授权获取，脱敏后记录；
- [协议依据](docs/protocol/README.md)里已有的对照记录。已有记录只覆盖已有操作；新端点、新字段没有证据时停下，按授权补做实测。
- 来源之间有冲突时，停下来，把冲突记进对应的协议文件，再按有证据支持的一方实现。

| 改动 | 对照记录 | 真实验证 |
|---|---|---|
| 新端点；认证流程；加密或签名；写入协议；错误、状态分支或缓存语义变化 | 九项全填（各项见[协议依据目录](docs/protocol/README.md)） | Direct 和 WebVPN 两条路线 |
| 只给已有响应增删可选字段 | 填“DTO 与解析”和“错误与产品语义”两项，并写明其余各项不变的依据 | 至少一条路线 |
| 纯展示、文案 | 不需要 | 不需要 |

**顺序**：先用脱敏 Fixture 写失败测试 → 最小修复 → 聚焦测试 → 远端 CI → 真实验证（按授权）。

某条路线不可达或未获授权时，记录原因和重跑条件。不能用另一条路线、Mock 或历史成功来代替。

## 提交

- 用明确的 pathspec 暂存，不用 `git add .`；按主题拆分提交，细则见 [CONTRIBUTING.md](CONTRIBUTING.md)。
- 新增一条规则时，写明它防止什么。

## 项目地图

| 位置 | 职责 |
|---|---|
| `crates/ubaa_core` | 领域、认证、会话、路线、上游协议、解析、缓存与 facade |
| `crates/ubaa_flutter_bridge` | facade 到 FRB 的 typed 投影 |
| `crates/ubaa_test_support`、`fixtures/` | 脱敏夹具与确定性 transport |
| `crates/ubaa_command`、`tools/core_live` | 公共命令定义与执行；只读协议开发工具 |
| `tools/bhpan_publish` | 发布到云盘的服务器端发布程序 |
| `apps/ubaa_flutter`、`apps/ubaa_ohos` | 官方五平台宿主与 OHOS 宿主 |
| `packages/ubaa_domain`、`ubaa_app`、`ubaa_host` | Dart 模型、应用状态与写入协调、共享宿主接线 |
| `packages/ubaa_platform`、`ubaa_ui`、`ubaa_bindings` | 平台能力、共享界面、FRB 与 Cargokit |
| `packages/*_ohos` | OHOS 插件适配 |
| `services/app_service` | Node.js 应用服务与 PostgreSQL |
| `scripts/` | 准备、检查、构建、真实验证与发布入口，见[脚本说明](scripts/README.md) |
| `docs/` | 文档，见[文档首页](docs/README.md) |
