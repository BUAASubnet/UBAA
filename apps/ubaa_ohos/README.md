# UBAA HarmonyOS 宿主

本页供构建和调试 HarmonyOS 宿主的开发者使用。本目录是 HarmonyOS 的 Flutter OH 薄宿主。页面、主题、状态机、错误文案和
遥测合同来自 `../../packages/`；Rust 业务只能经 FRB binding 调用
`ubaa-core::facade`。宿主不得复制 URL、Cookie、路线选择或协议解析逻辑。

## 固定基线

- 仓库：<https://gitcode.com/CPF-Flutter/flutter_flutter.git>
- tag：`3.44.9+ohos-1.0.0`（精确提交见 `../../scripts/tools/versions.env`）
- Dart：`3.12.2`
- 目标架构：`ohos-arm64`
- 构建与目标 API：OpenHarmony API 26

不要对 Flutter OH 执行 `flutter upgrade`。它会切回上游 Flutter channel，
破坏 OHOS 适配；版本切换必须使用固定 tag/commit 并重新验证整个矩阵。

## 工具链与签名边界

- 工具链：DevEco Studio / Command Line Tools `26.0.0.821`、Hvigor `6.26.4`、ohpm `26.0.0.630`、OpenHarmony SDK API 26。工程使用 API26 要求的 `compatibleSdkVersion`/`targetSdkVersion: "26.0.0"` 与 `modelVersion: "6.0.0"`。
- 两种安装布局都受门禁支持：DevEco Studio 的 `Contents/tools/...`，以及 Command Line Tools 根目录的 `tool/...`。
- 没有实体设备时 DevEco 自动签名无法生成 profile。可以用 `UBAA_OHOS_NO_CODESIGN=1` 执行 debug 构建，得到只用于包内容和 arm64 动态库检查的未签名 HAP；该产物不能安装到实体设备，也不能作为发布或验收证据。
- 不能通过改低 API、伪造清单或删除失败代码规避签名要求。

## 共享 package 接入

`pubspec.yaml` 只依赖共享层：

- `ubaa_bindings`：同一 FRB Dart API 与 OHOS arm64 native 构建接线；
- `ubaa_app`：启动、登录、首页 bootstrap 与依赖注入；
- `ubaa_ui`：旧版风格的 Material 3 页面和组件；
- `ubaa_platform`：安全存储、遥测和安全错误投影接口。

`lib/main.dart` 只是 composition root，执行 `RustLib.init` 后，生产入口通过 `AppSession` 与 `LiveBridgeAdapter` 接入单槽 FRB `BridgeClient`，初始化失败时安全显示
`unsupported`，不会回退到 Demo 数据。测试替身只允许在测试代码中显式注入。
HUKS 凭据库与遥测发送器也只在这里组合，不能把平台细节下沉到共享 UI。

本宿主和官方五平台宿主已经依赖同一份生成 Dart API。OHOS 只拥有 runner、
签名、HUKS 适配和必要的平台插件差异。

## 桌面卡片

长按 UBAA 应用图标，在服务卡片中选择要添加的卡片：

- “接下来”：2×2，显示当前或接下来的安排、事项标签、同时发生的其他安排数量和下一项提醒。
- “今天”：2×4，显示当天安排、进行中状态和截止提醒。
- “待办”：2×4，显示近期作业、考试和自己的待办。
- “周课表”：6×4，按节次查看课程，可上下滚动，用底部箭头翻周，点“本周”返回。

卡片使用海盐蓝配色，随系统切换深浅外观。点击一项打开对应内容，点击标题或空白处进入相关页面。
尚未载入安排时，打开 UBAA 载入；提示“需要更新”或“部分课表未载入”时，打开 UBAA 更新。
近期安排需要更新时，已经保存的周课表仍可查看；时间重叠的课程会分别显示。
卡片内容按账号加密保存在本机，退出登录或换号后会清除原账号的卡片内容。

## 工具链预检

脚本是只读检查，不会下载依赖或生成项目：

```sh
cd apps/ubaa_ohos
UBAA_OHOS_FLUTTER_HOME=/absolute/path/to/flutter-ohos-3.44.9 \
UBAA_DEVECO_HOME=/absolute/path/to/DevEco-Studio.app/Contents \
./scripts/check-toolchain.sh
```

`UBAA_DEVECO_HOME` 也可以指向 Command Line Tools 根目录。脚本会核对固定 Flutter
commit/tag、DevEco/CLI 26、SDK API 26、native SDK、Node、`ohpm`、`hvigor`、`hdc`、JDK 17+ 和 Rust
`aarch64-unknown-linux-ohos` target。任一硬门槛不满足都会非零退出。

## Dart 测试

OHOS 宿主使用独立的 `pubspec.lock`（Dart 3.12.2），必须在本目录下运行测试；
仓库根 workspace 面向官方 Flutter 3.50+，从根运行会因语言版本不同而失败：

```sh
cd apps/ubaa_ohos
just flutter-ohos test --no-pub \
  ../../packages/ubaa_platform/test/contracts/platform_channel_contract_test.dart \
  ../../packages/ubaa_platform/test/schedule_widgets/gateway_test.dart
```

卡片模型、启动通道和存储的 Node 替身测试使用三端共用样例
`fixtures/schedule_widget/snapshot_v2.json`：

```sh
cd apps/ubaa_ohos
UBAA_TYPESCRIPT=/absolute/path/to/typescript/lib/typescript.js \
  node --test test/native/home_card.test.cjs \
    test/native/home_card_channel.test.cjs test/native/home_card_store.test.cjs
```

## 可复现检查与构建

runner 已由锁定 fork 生成。HAP 构建必须先通过根级预检；正式构建需要签名配置：

```sh
cd /absolute/path/to/UBAA
just ohos-check mode=debug
```

无实体设备时的非发布包内容检查：

```sh
UBAA_OHOS_NO_CODESIGN=1 just ohos-check mode=debug
```

该模式只允许 `debug`，并明确输出 `entry-default-unsigned.hap`；正式
`just ohos-check mode=release` 仍必须使用受控签名。

## 在 DevEco 中直接构建

SDK 路径只在根目录 `.env` 手写一次（`UBAA_OHOS_FLUTTER_HOME`、`UBAA_DEVECO_HOME`）。
首次构建或执行 Flutter clean 后，先在本目录运行：

```sh
just flutter-ohos pub get --enforce-lockfile
```

它用锁定的 OHOS Flutter 生成 `ohos/local.properties`（`flutter.sdk`、`hwsdk.dir`），不要手工编辑。
随后在 DevEco 打开 `ohos/` 并同步工程。`hvigorfile.ts` 从 `local.properties` 读取这两个路径，
推出 native SDK（`hwsdk.dir/default/openharmony/native`），作为 CMake 参数只传给 Cargokit 子进程；
不读取 `FLUTTER_ROOT` 等环境变量，也不修改 Hvigor daemon 的环境。文件缺失、缺项或 SDK 失效时，
构建直接失败并提示上述准备命令。当前 Hvigor 会按空格拆分 CMake 参数，因此 SDK 路径不能含空白。

OHOS Flutter 的全局设置 `flutter-ohos config --ohos-sdk` 优先于项目配置写入 `hwsdk.dir`。
`just doctor` 会核对 `local.properties` 与 `.env` 是否一致，不一致时修正全局设置后重新 pub get。

本机签名配置可放在 Git 忽略的 `.sign/ohos/hvigor-signing.json`，按构建模式（`debug`、`release`）提供
签名项，由 `hvigorfile.ts` 只在内存中注入，不改写 `build-profile.json5`。Debug 未配置时保持无签名，
其他模式缺配置会直接失败。材料管理见[应用签名配置](../../docs/runbooks/app-signing.md)。

`ohos/local.properties` 只保存本机绝对路径，始终忽略且不得提交。设备 FRB smoke 使用
`ohos/ohos_device_smoke_main.dart`，只在 `bridgeHello` 返回固定值后输出
`FRB_OHOS_SMOKE_RESULT=PASS`。

构建产物应位于 `build/ohos/hap/`。正式验收还必须完成：

1. DevEco 自动签名或受控发布签名；
2. `flutter devices` 能发现目标设备；
3. `hdc install` 安装并启动 HAP；
4. FRB Rust 调用、凭据能力、错误提示和只读功能 smoke；
5. 检查 HAP 中包含正确架构的 Rust 动态库；
6. 不产生或提交 `local.properties`、签名材料、密码、session 或遥测队列。
