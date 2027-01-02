# Flutter 六平台版本与验收矩阵

本页供处理平台构建、平台能力和工具链升级的贡献者使用，列出锁定的工具链、各平台目标、平台能力的边界和 FRB 生成规则。各平台的验证结果见[项目现状](../project/status.md#功能与平台)。

“理论支持”不等于 UBAA 已验证。平台只有在具备日期、命令以及产物或设备证据时才算通过，这些结果记录在状态页。

## 1. 锁定工具链

| 组件 | 版本/提交 | 配置入口 | 核对方式 |
|---|---|---|---|
| 官方 Flutter | 见 `scripts/tools/versions.env` | `$UBAA_FLUTTER_HOME` | `flutter --version` |
| Dart | 见 `scripts/tools/versions.env` 与 `pubspec.yaml` | 分别随各自 SDK | 两个 SDK 的 `flutter --version` |
| OHOS Flutter fork | 见 `scripts/tools/versions.env` | `$UBAA_OHOS_FLUTTER_HOME` | fork release note 与 Git 提交 |
| FRB | 2.13.0 | Cargo/pub 锁文件 | Dart/Rust/codegen/macros 必须完全一致 |
| Android SDK / NDK | API 37.2 / Build Tools 37.0.0 / NDK 30.0.16248370 / CMake 4.4.5 | `scripts/tools/versions.env`，宿主与插件共用 | Android Debug 构建 |
| Android 构建插件 | AGP 9.5.3 / Kotlin 2.5.0 / Gradle 9.9.4 | Android Gradle 配置与 wrapper | Gradle 原生构建 |
| Rust | 1.101.0 | `rust-toolchain.toml` | `rustc --version` |
| DevEco/CLI | 26.0.0.821 / Hvigor 6.26.4 / ohpm 26.0.0.630 | `$UBAA_DEVECO_HOME` | `check-toolchain.sh` 双布局预检 |
| OpenHarmony SDK | API 26 / platform 26.0.0 | 上述 DevEco/CLI 的 `sdk` | `check-toolchain.sh` 与 `sdk-pkg.json` |

精确版本以 [`scripts/tools/versions.env`](../../scripts/tools/versions.env) 和锁文件为准，安装步骤见[环境与命令](../development/setup-and-commands.md)。

官方资料：

- Flutter 支持矩阵：https://docs.flutter.dev/reference/supported-platforms
- Flutter 平台通道/插件：https://docs.flutter.dev/platform-integration/platform-channels
- Flutter native binding：https://docs.flutter.dev/platform-integration/bind-native-code
- FRB package：https://pub.dev/packages/flutter_rust_bridge
- FRB 版本一致性：https://cjycode.com/flutter_rust_bridge/guides/miscellaneous/compatibility
- FRB Cargokit：https://cjycode.com/flutter_rust_bridge/manual/integrate/builtin
- FRB HarmonyOS：https://cjycode.com/flutter_rust_bridge/guides/miscellaneous/harmony-os
- CPF-Flutter fork：https://gitcode.com/CPF-Flutter/flutter_flutter
- DevEco 历史版本：https://developer.huawei.com/consumer/cn/deveco-studio/archive/

## 2. 产品目标

| 平台 | 目标系统 | 架构 |
|---|---|---|
| Windows | Windows 10/11 | x64；arm64 后续 |
| macOS | macOS 12+ | arm64；x64 兼容构建 |
| Linux | Ubuntu 22.04/24.04、Debian 12 | x64 |
| Android | API 24+，重点 API29/API35 | arm64-v8a；模拟器 x64 |
| iOS | iOS 15+ | arm64；模拟器 arm64 |
| HarmonyOS | build/target API26，理论 runtime API17+ | arm64-v8a |

版本页面展示的区间只用于选择工具链；UBAA 的承诺以状态页记录的实际通过范围为准。正式分发的产物与渠道见[发布流程](../runbooks/flutter-release.md)。

## 3. OHOS 边界

- 工程 `build-profile.json5` 使用 `compatibleSdkVersion`/`targetSdkVersion` `"26.0.0"`，Hvigor 与工程 `modelVersion` 为 `6.0.0`。
- 根级门禁固定匹配安装中的 hvigor、ohpm、Node 和 SDK，兼容 DevEco Studio 的 `tools/...` 与 Command Line Tools 的 `tool/...` 两种布局。
- 正式构建需要签名配置。没有签名材料或实体设备时，`UBAA_OHOS_NO_CODESIGN=1 just ohos-check mode=debug` 生成并检查 `entry-default-unsigned.hap`，包内 Rust bridge 为 `libs/arm64-v8a/libubaa_bindings.so`。
- 无签名构建只用于包内容与动态库检查，不能作为平台完成、发布或实体设备证据。
- 签名 HAP，以及实体 HarmonyOS 设备上的启动、FRB 调用、私有目录、网络、权限和 HUKS smoke，是发布前的独立条件。缺少证书或设备时记录为 `BLOCKED`，不把无签名包标为平台完成。

无签名检查覆盖：

1. 在不读取或写入签名凭据的前提下，预检匹配的 DevEco/CLI、API26 SDK 和工程配置。
2. 生成 FRB/Cargokit arm64 产物，确认无签名 HAP 包含 `libs/arm64-v8a/libubaa_bindings.so`（或同一 bridge 的兼容命名）且架构为 arm64。
3. 对无签名 HAP 执行包结构、动态库和加载前置的静态检查，保留可复核的命令输出。
4. 记录 `runtimeOS`、`compatibleSdkVersion`、build/target API 和 SDK 组件版本，防止“SDK component missing”类混配。

宿主细节见 [OHOS 宿主说明](../../apps/ubaa_ohos/README.md)。

## 4. 平台能力

### 4.1 共享平台通道

`packages/ubaa_app/lib/platform.dart` 通过 `cn.edu.buaa.ubaa/platform` MethodChannel 暴露稳定边界：

| 方法 | 边界 |
|---|---|
| `permission.request` | 返回固定的权限状态 |
| `photo.capability/pick` | 只传递受限的图片字节、展示名和 MIME |
| `location.capability/current` | 提供受类型与范围约束的位置坐标 |

`createDefaultPlatformCapabilities()` 在宿主启动时探测照片能力，定位默认使用 `UnavailableLocationProvider`。缺少原生 handler 或返回值不符合合同时安全归约为不可用，不回退到明文文件、内存凭据或原始路径。能力的具体实现见 [ubaa_app/platform.dart 说明](../../packages/ubaa_app/README.md)。

### 4.2 安全材料

- 官方宿主锁定 `flutter_secure_storage 11.2.0`。Windows 和 Linux 的适配层分别直接调用 DPAPI 和 Secret Service；OHOS 通过本仓库的 HUKS 插件适配走相同的插件接口。
- 凭据、账号索引和随机业务缓存密钥使用独立命名空间，不枚举或导出已有密钥。
- macOS 使用系统登录钥匙串；锁定 `flutter_secure_storage_darwin 0.4.3`，适配层直接传入 `MacOsOptions(usesDataProtectionKeychain: false, accessibility: null)`，避免误启用需要开发证书的数据保护钥匙串。
- Android 禁止自动备份，iOS 配置 Keychain 权限。

Linux 安全存储的依赖：

- 构建需要 `libsecret-1-dev`（插件要求 libsecret-1 >= 0.18.4）。
- 运行需要 `libsecret-1-0`、可用的 D-Bus 会话和 Secret Service 提供者（例如已解锁的 GNOME Keyring）。
- CI 额外安装 gnome-keyring、dbus-x11、xvfb，只在独立临时 XDG 目录中验证合成材料的写入、重开读回和删除，以及无会话服务时安全失败。构建依赖齐全不代表用户桌面会话已解锁。

### 4.3 照片

照片能力由 [media.dart](../../packages/ubaa_app/lib/src/platform/media.dart) 定义边界：

- [PluginPhotoPicker](../../packages/ubaa_app/lib/src/platform/media/plugin_photo.dart) 使用 image_picker 选择或拍摄照片；[DesktopFilePhotoPicker](../../packages/ubaa_app/lib/src/platform/media/desktop_photo.dart) 使用 file_selector。
- 共享读取校验把图片限制为 10 MiB 内的可解码内容，只把受限的内存字节、展示名与 MIME 交给 Host，不暴露插件路径。
- macOS 只启用用户所选文件的只读访问。
- photos 权限状态表示可以请求系统选择器；所选图片的访问由系统选择结果授予，不代表全量相册授权。原生失败不伪装成取消。
- Android 相机请求沿用插件限制预览尺寸与质量；跨进程遗失的结果只清理，不附回新账号。
- 平台默认能力的选择以 [defaults.dart](../../packages/ubaa_app/lib/src/platform/defaults.dart) 为准；插件注册成功仍需对应平台验收。

### 4.4 宿主入口与写入

- 修改 iOS 启动画面时，参见[启动图资源说明](../../apps/ubaa_flutter/ios/Runner/Assets.xcassets/LaunchImage.imageset/README.md)。
- 两个平台的 `main.dart` 只保留锁定 SDK/FRB 初始化、平台能力工厂和 `runApp` 注入；`packages/ubaa_app/lib/src/host/` 的 `UbaaAppHost` 保留应用级能力和登录入口。`AuthenticatedHost` 为本次会话装配导航、日程、小组件、课表导入、成绩提醒和偏好。扫码、弹窗与平台调用留在宿主，查询目标和业务结果由 `ubaa_app` 统一处理。
- 生产默认通过 `LiveBridgeAdapter` 打开单槽 `BridgeClient`（初始化失败时回落到受限/不可用状态提示）；Demo 或合成适配器只用于显式注入的测试或预览。
- 用户在业务页或助手对话中确认写入后，各入口防重入并调用 `AuthenticatedSession` 写方法，经 Bridge 调用 Core `CommandExecutor` 单阶段执行；平台位置或照片获取期间发生会话失效或页面销毁时，中止后续提交。
- 取消类写入口：Bridge 适配层可以把图书馆状态名和研讨室订单/审核状态投影为展示字段，但共享 UI 只依据 Core 派生的 typed `cancelEligibility/cancelTarget` 开放入口，不按展示状态、中文文案或时间截止规则自行判断。缺失、格式未知或目标不一致时入口默认关闭；Core `CommandExecutor` 负责最终资格、时区、会话和上游错误判定，发后不自动重试或跨路线切换。

### 4.5 通知、后台轮询与课表小组件

- **课表小组件**：Android（`<noBackupFilesDir>/UBAA/schedule-widgets.json`）、iOS（App Group `group.cn.edu.ubaa/schedule-widgets.json`，排除备份并启用 `AfterFirstUnlock` 文件保护）与 HarmonyOS（`<filesDir>/UBAA/schedule-widgets.json` + 文件锁保护的 `home-card-forms.json`）统一使用沙盒原子纯 JSON 快照，不含账号凭据或共享钥匙串。
- **本地定时提醒与防双响**：三端统一通过 `cn.edu.buaa.ubaa/notifications` 通道与无头原生 `NotificationPresenter` 提供 4 渠道通知（`schedule_exam` / `agenda_ddl` / `mail` / `campus_updates`）。Android 使用 `AlarmManager.setAndAllowWhileIdle`（不申请 `EXACT_ALARM`）+ 广播重装；iOS 使用 `UNUserNotificationCenter` Top-64 滚动排期；HarmonyOS 在具备 `PUBLISH_AGENT_REMINDER` ACL 时使用 `reminderAgentManager` Top-30，缺失 ACL 时自动降级为 CalendarKit 事件提醒；UBAA 本地定时提醒激活时自动静音系统日历重叠事件，避免双响。桌面端与纯内存临时模式安全降级为空操作。
- **后台动态轮询与密封授权**：三端独立的 `NotificationGrantStore`（使用平台安全存储保护的独立密钥：AndroidKeyStore / iOS Runner 私有 Keychain / OHOS HUKS）将授权密封到 `accounts/<id>/notification-grant.enc`，由无头原生后台任务直接调用 Rust `BackgroundPollRunner`（不启动 FlutterEngine）；锁屏隐私与免打扰由系统原生通知设置管理（Android 使用 `VISIBILITY_PRIVATE` + 通用 `publicVersion`，iOS 使用 `hiddenPreviewsBodyPlaceholder`）：
  - Android：`WorkManager` `PeriodicWorkRequest`（`BackgroundPollWorker`）通过 JNI 调用 `BridgeRuntime.runBackgroundPoll`（`allowOcr = true`）。
  - iOS：`BGAppRefreshTask`（`cn.edu.ubaa.refresh`，`BackgroundPollManager`）通过静态导出的 C-FFI `ubaa_bg_*` 调用（`allowOcr = true`）。
  - HarmonyOS：`WorkSchedulerExtensionAbility` 通过独立薄 C++ N-API 库 `libubaa_bg_napi.so` 动态加载 `libubaa_flutter_bridge.so` 执行（`allow_ocr = true`，受系统省电分组延迟约束）。

### 助手的系统能力

| 平台 | PPT 页内文字 | 课堂签到二维码 | 桌面 CLI 与 MCP |
|---|---|---|---|
| iOS | Vision 本机识别 | 相机或相册 | 无 |
| macOS | Vision 本机识别 | 选择图片文件 | 有 |
| Android | 确认后发送单页图片 | 相机或相册 | 无 |
| Windows、Linux | 确认后发送单页图片 | 选择图片文件 | 有 |
| HarmonyOS | 确认后发送单页图片 | 系统扫码界面 | 无 |

- `AssistantHostActions` 直接使用主界面的导航和设置回调。课程主页、直播与回放还要有可用的课程目录和播放入口。导出日历需要宿主提供文件保存能力，打开固定外链需要系统处理程序。
- 回放页复用原图下载。Apple 平台通过 `classroom-ocr` 通道调用 Vision，失败不自动改用网络。其他平台须有可用原图和支持图像输入的服务，逐页展示图片和接收方；整节只有一页时禁用外发。文字只在当前回放有效。
- 博雅上下课只使用课程配置的签到点。签到点缺失或配置不完整时，应用和助手都不能提交，也不会改用设备坐标。

## 5. 常用构建命令

```sh
# 在仓库根目录执行
just flutter-codegen
just flutter-check
just flutter-build platform=macos mode=debug
just flutter-build platform=android-apk mode=debug
just flutter-build platform=ios-simulator mode=debug
cargo test --locked -p ubaa_flutter_bridge
cargo clippy --locked -p ubaa_flutter_bridge --all-targets --all-features -- -D warnings
UBAA_OHOS_NO_CODESIGN=1 just ohos-check mode=debug
```

全部命令与检查范围见[环境与命令](../development/setup-and-commands.md)。失败记录只保留安全的错误类别、工具版本和阶段，不保留凭据、个人数据或原始上游响应。

## 6. FRB 生成边界

- 接线说明和历史版本见 [Bindings 说明](../../packages/ubaa_bindings/README.md)和 [Bindings 更新日志](../../packages/ubaa_bindings/CHANGELOG.md)。
- `packages/ubaa_bindings/lib/src/rust/` 与 `crates/ubaa_flutter_bridge/src/frb_generated.rs` 是 FRB 2.13.0 的机械生成输出，禁止手改。
- 生成的 FFI 编解码需要 `unsafe`。仓库只在私有 `frb_generated` 模块上局部允许 `unsafe_code` 与生成噪声，bridge crate 的手写模块保持 `unsafe_code=deny` 和严格 Clippy。
- 本地修改 Bridge API 后运行 `just flutter-codegen` 更新绑定并格式化 `frb_generated.rs`；CI 运行 `just flutter-codegen-check` 校验生成文件与提交一致。

## 7. FFI 依赖

| 依赖 | 固定版本 | 用途 | 许可证 | 平台说明 |
|---|---|---|---|---|
| `flutter_rust_bridge` | `2.13.0` | 生成 Dart/Rust FFI codec 与 runtime | MIT | 六个平台使用同一份生成 Dart API |
| Cargokit | FRB `2.13.0` 随附快照 | 从 Flutter native build 驱动固定的 Rust crate | MIT/Apache-2.0 | Windows 使用 app `CMAKE_SOURCE_DIR` 计算绝对 manifest，避免 plugin junction 的父目录语义差异；OHOS 通过 arm64 HAR/CMake 接线 |

两项依赖都不拥有协议、Cookie、路线或业务 DTO，只负责 FFI 生成与 native library 构建。升级时必须同时更新 Rust crate、Dart package、codegen、Cargokit 快照，并重新取得六平台构建证据，不能只升级其中一处。
