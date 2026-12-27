# 应用签名配置

本手册供配置发布签名的维护者和二次开发者使用，说明各平台的应用标识、签名材料的保存位置、本地配置步骤和 GitHub Actions 的材料映射。

## 何时使用

- 首次在本机或 CI 配置 Android、iOS、macOS、OHOS、Windows 或 Linux 的发布签名。
- 二次开发者需要换成自己的应用标识与密钥。
- 签名或公证失败需要排查。

## 前提

UBAA 2 作为旧版更新发布。Android、iOS、macOS、Linux 和 OHOS 的产品应用标识统一为 `cn.edu.ubaa`。Android 更新必须继续使用原来的应用签名密钥，iOS 更新必须使用原 App Store Connect 应用记录和所属 Team。二次开发者使用自己的应用标识、开发者账号和密钥。

- 平台构建使用现有入口，签名和商店上传使用平台原生工具。
- Android/OHOS 项目构建入口从根 `.env` 或同名进程变量读取签名参数，证书文件保存在 `.sign/`；原生 IDE 保留既有配置方式。
- Apple 等平台使用下文的原生配置入口；Release 工作流负责六平台打包与分发。
- 完整发布验收见[发布手册](flutter-release.md)，命令见[环境与命令](../development/setup-and-commands.md)。

### 先确认应用身份

| 平台 | 官方应用配置 | 二次开发修改位置 |
|---|---|---|
| Android | `cn.edu.ubaa`，延续旧版签名 | [app/build.gradle.kts](../../apps/ubaa_flutter/android/app/build.gradle.kts) 的 `applicationId` |
| iOS / iPadOS | `cn.edu.ubaa`，延续旧应用和 Team | [project.pbxproj](../../apps/ubaa_flutter/ios/Runner.xcodeproj/project.pbxproj) 的 Runner 三个构建配置及测试 target 的 Bundle ID |
| macOS | `cn.edu.ubaa` | [AppInfo.xcconfig](../../apps/ubaa_flutter/macos/Runner/Configs/AppInfo.xcconfig) 的 `PRODUCT_BUNDLE_IDENTIFIER`，同时检查测试 target |
| HarmonyOS / OHOS | `cn.edu.ubaa` | [app.json5](../../apps/ubaa_ohos/ohos/AppScope/app.json5) 的 `bundleName` |
| Linux | `cn.edu.ubaa` | [CMakeLists.txt](../../apps/ubaa_flutter/linux/CMakeLists.txt) 的 `APPLICATION_ID` |
| Windows | 非商店 MSIX Identity Name 采用 `cn.edu.ubaa`，商店包使用 Partner Center 指定的身份 | 建立安装器时配置发布者、包身份或 MSI UpgradeCode，后续更新保持稳定 |

Android 的 `namespace` 是 Kotlin 类和资源的命名空间，允许与 `applicationId` 不同，不需要为了保持旧包名移动 Kotlin 文件。二次开发者还应修改应用显示名称、图标、网站和商店记录。

macOS、Windows、Linux 旧版使用不同的桌面打包工具。正式覆盖升级前，要从实际旧安装包提取 Bundle ID、安装器身份和数据目录，再确定迁移方式；不要把统一后的工程值当作已经核验的旧版身份。OHOS 尚未取得旧版发布包证据，后续发布 Profile 必须匹配统一后的包名。macOS 从先前开发标识切换后，沙盒容器和 Keychain 访问可能变化，需要保留原数据并验证迁移，不能通过删除旧容器解决。

### 材料保存约定

默认在仓库根目录的 `.sign/` 保存本机签名材料及私有配置，整个目录由根 `.gitignore` 排除。仓库外目录也可以使用，不要求统一机器上的绝对路径。在仓库根目录执行以下 macOS/Linux 命令：

```bash
install -d -m 700 ".sign"
install -d -m 700 ".sign/android"
install -d -m 700 ".sign/apple"
install -d -m 700 ".sign/ohos"
install -d -m 700 ".sign/windows"
```

Windows 同样可以在仓库根创建 `.sign/`，并限制 NTFS 访问权限。目录使用 `0700`、私钥及含密码的配置文件使用 `0600`（macOS/Linux）。共享示例放在受 Git 跟踪的文档中，真实值只写入本地私有配置。不要把密码、私钥或 Profile 写入提交、命令行参数、截图或普通构建日志。签名密码由签名流程单独读取，普通工具不会从根目录 `.env` 导出签名密码。

项目构建入口中的签名文件路径以仓库根目录为基准，也接受绝对路径。直接使用 Android 原生工具时，`.sign/android/signing.properties` 中的相对路径以配置文件目录为基准，Gradle 属性中的相对路径以 `android/app` 为基准。其他平台通过原生工具引用材料。Apple 签名身份仍需导入 Keychain，磁盘上的 `.p12` 用于导入或备份。

忽略规则不会加密文件，也不会阻止强制暂存或将整个工作目录打包。分享源码、归档工作区或上传 CI artifact 时排除 `.sign/`，不要执行 `git add -f .sign`。`git clean -fdx` 会删除被忽略的文件，清理前单独备份签名材料。Git clone 和新 worktree 不会携带 `.sign/`，其他开发者自行准备材料。

| 平台 | 准备的材料 | 保存位置 |
|---|---|---|
| Android | 原发布 keystore、store password、key alias、key password | `.sign/android/`；密码配置见下一节 |
| iOS | Apple Distribution 证书和对应私钥、Team，以及 `cn.edu.ubaa` 和 `cn.edu.ubaa.widget` 各自的 App Store Profile；两个 Profile 都须包含 App Group `group.cn.edu.ubaa` 并使用同一分发证书 | 本机 Keychain 和 Xcode；CI 使用加密导出的 `.p12` 与密码 |
| macOS 官网分发 | Developer ID Application 证书及私钥、公证认证方式 | Keychain；公证凭据通过 Keychain profile 或 CI secret 管理 |
| OHOS | `.p12`、别名和密码、发布 `.cer`、发布 `.p7b` | `.sign/ohos/`，由 DevEco 导入 |
| Windows 可信签名 | 受信代码签名证书及其私钥访问方式，或签名服务 | 系统证书存储、硬件设备或服务，不要求必须存在可导出的 PFX |
| Linux 可选签名 | GPG 私钥、公钥和备份 | GPG 密钥环 |

保留加密备份并记录证书用途、公开指纹、到期时间和管理人。Android 原密钥丢失会影响自行分发包的后续更新，不能随意重新生成替代；Google Play 的上传密钥和应用签名密钥要分别管理。

## 步骤

### Android：本地配置与 CI 共用平台字段

在根 `.env` 中配置四个字段，或由 CI 注入同名环境变量：

```dotenv
ANDROID_STORE_FILE=.sign/android/release/release.jks
ANDROID_KEY_ALIAS=替换为密钥别名
ANDROID_KEY_PASSWORD='替换为密钥密码'
ANDROID_STORE_PASSWORD='替换为密钥库密码'
```

项目入口先选择进程中的 `ANDROID_*` 整组参数，再选择 `.env` 中的整组参数。进程提供任一字段后，缺失字段不会从 `.env` 补齐。路径相对于仓库根目录，密码和别名按字面解析。Android 四项全部显式留空时保持无签名，并覆盖原本的本机配置。

未配置统一字段时，既有 `UBAA_RELEASE_*` 进程变量、Gradle 属性和 `.sign/android/signing.properties` 继续按原生规则使用。原生 IDE 不自动读取根 `.env`。`ANDROID_SIGNING_PROPERTIES` 可在进程中指定既有 properties 文件，显式路径不存在时失败。

构建入口：

```bash
just flutter-build platform=android-apk mode=release
just flutter-build platform=android-appbundle mode=release
```

没有提供任何字段时，当前入口生成无签名 release；只提供部分字段时失败。构建成功后必须用 Android SDK 的 `apksigner verify --verbose --print-certs` 验证 APK，并与旧正式 APK 的证书比较。AAB 是商店输入，安装验收应使用最终分发 APK。

版本号由根 `version.toml` 同步到宿主 pubspec。正式 `versionCode` 必须高于对应渠道已发布的版本；源码中的旧版 v1.8.2 为 `35`。二次开发首次发布可生成自己的 keystore，之后持续使用相同应用身份。

### iOS：配置 Team、Profile 与导出方式

1. 将有效分发证书和对应私钥导入登录 Keychain；Xcode 的 Manage Certificates 应能看到对应身份。只有 `.cer` 文件而没有私钥时无法本地签名。
2. 打开 `apps/ubaa_flutter/ios/Runner.xcworkspace`。在 Runner → Signing & Capabilities 中选择原应用所属 Team，确认 Bundle ID 为 `cn.edu.ubaa`。测试 target 使用自己的后缀。
3. 可让 Xcode 自动管理匹配的 Profile。手动管理时，在开发者后台选择准确的 App ID、分发证书及分发类型，再下载 Profile。App Store/TestFlight 和 Ad Hoc 使用不同类型的 Profile；Ad Hoc 还需登记设备。
4. 在 Xcode 中 Archive，随后通过 Organizer 的 Distribute App 导出或上传。团队与签名选择产生的本机修改要在提交前审阅，不提交个人身份、证书材料或凭据。

现有 `just flutter-build platform=ios-device mode=release` 明确带有 `--no-codesign`，只用于无签名构建。命令行正式导出可在宿主目录使用 `just flutter build ipa --release --export-options-plist=/项目绝对路径/UBAA2/.sign/apple/ExportOptions.plist`，前提是 Xcode 的 Team/签名已正确配置。ExportOptions 由当前 Xcode Organizer 导出流程生成并复用，避免手写过时的导出字段。

CI 需将 `.p12` 导入临时 Keychain、安装匹配 Profile，并在结束时清理。App Store Connect API 密钥用于上传认证，不能替代签名证书和私钥。官方更新继续使用原商店记录；二次开发者注册自己的 App ID、Team 和商店记录。

### macOS：开发签名与发布签名分别配置

当前 [AppInfo.xcconfig](../../apps/ubaa_flutter/macos/Runner/Configs/AppInfo.xcconfig) 支持被 Git 忽略的 `LocalSigning.xcconfig`。本机开发继续使用既有 Apple Development 身份。官网分发时，在独立发布 checkout 中创建同路径的本机配置：

```xcconfig
// apps/ubaa_flutter/macos/Runner/Configs/LocalSigning.xcconfig
UBAA_CODE_SIGN_STYLE = Manual
DEVELOPMENT_TEAM = 替换为发布Team
CODE_SIGN_IDENTITY = 替换为DeveloperIDApplication证书指纹
ENABLE_HARDENED_RUNTIME = YES
```

以上配置会影响该 checkout 的构建，因此不要覆盖日常开发 checkout 中已经使用的个人配置。构建 Release 后检查主程序、Framework 和 Rust 动态库的签名及权限，再通过 Xcode Organizer 或 `notarytool` 提交公证并装订票据。正式包不得包含 Debug 的调试权限。签名与公证失败时停止分发。

官网 `.app`/`.dmg` 使用 Developer ID Application；签名 `.pkg` 还需 Developer ID Installer。Mac App Store 使用商店分发证书、对应 Profile 和商店能力配置，不能套用 Developer ID 流程。已有 App Store Connect API 密钥能否用于公证，要核对所属 Team、权限和当前工具支持，不能只凭 secret 名称判断。

### OHOS：使用发布证书和发布 Profile

在 DevEco 中生成或导入 `.p12` 密钥及 CSR，向 AppGallery Connect 申请发布证书 `.cer`，为准确的 `bundleName` 申请发布 Profile `.p7b`。调试 Profile 不能代替发布 Profile。

项目构建在根 `.env` 中配置下列字段，CI 使用同名环境变量：

本机构建使用 DevEco 生成的密文密码，并把配套 `material/` 放在 `.p12` 的同一目录。`release-production` 的 `OHOS_STORE_PASSWORD` 和 `OHOS_KEY_PASSWORD` 保存原始密码；发布脚本在 runner 私有签名目录生成 Hvigor 所需的密文和材料，构建结束后一起清理。密码格式说明见 [Hvigor 签名配置](https://developer.huawei.com/consumer/en/doc/harmonyos-guides-V14/ide-hvigor-build-profile-V14/)。

```dotenv
OHOS_STORE_FILE=.sign/ohos/release.p12
OHOS_STORE_PASSWORD='替换为DevEco密文密钥库密码'
OHOS_KEY_ALIAS=替换为密钥别名
OHOS_KEY_PASSWORD='替换为DevEco密文密钥密码'
OHOS_CERT_FILE=.sign/ohos/release.cer
OHOS_PROFILE_FILE=.sign/ohos/release.p7b
OHOS_SIGN_ALG=SHA256withECDSA
```

六项材料必须成组提供，进程整组优先于 `.env`。文件路径相对于仓库根目录，签名算法默认为 `SHA256withECDSA`，应与实际材料和 SDK 要求一致。Hvigor 将材料注入内存中的 `default` 签名配置，不修改受跟踪的 `build-profile.json5`。锁定的 Flutter OHOS 构建通过 `--no-daemon` 调用 Hvigor，每次构建取得当前进程的材料。

签名 Debug 包使用独立的 `OHOS_DEBUG_STORE_FILE`、`OHOS_DEBUG_STORE_PASSWORD`、`OHOS_DEBUG_KEY_ALIAS`、`OHOS_DEBUG_KEY_PASSWORD`、`OHOS_DEBUG_CERT_FILE`、`OHOS_DEBUG_PROFILE_FILE` 和可选 `OHOS_DEBUG_SIGN_ALG`。Release 与 Debug 不混用材料。

直接使用 DevEco 时，继续在专用发布 checkout 的 Signing Configs 中配置材料，或使用 Git 忽略的 `.sign/ohos/hvigor-signing.json`。后者按模式保存条目，例如 `{"release": {"name": "default", "type": "HarmonyOS", "material": {...}}}`，字段与 DevEco 的 `signingConfigs` 相同。项目入口提供统一签名参数时优先使用这些参数；否则沿用 IDE 本机文件。签名材料及 DevEco 写入的私有配置均不得提交。

配置后执行 `just ohos-check mode=release`。`UBAA_OHOS_NO_CODESIGN=1` 只用于 Debug 内容检查。HAP 的设备安装、HUKS 与版本更新需要实体设备验收；上架还应通过 DevEco 生成渠道要求的发布 APP 包，不能直接把无签名 HAP 当成商店发布包。

### Windows 与 Linux

Windows 普通 EXE/ZIP 可以无签名分发。需要可信发布者签名时，使用证书存储或签名服务对最终 EXE、DLL 和安装器按渠道规则签名，并使用可信时间戳。MSIX 需要有效签名，Manifest 的 Publisher 必须与证书匹配。Microsoft Store 包的 Name 和 Publisher 还必须与 Partner Center 的 Product Identity 一致，不能强行覆盖为通用标识。通过 Microsoft Store 分发 MSIX 时可由商店签名。向商店提交 EXE/MSI 的规则不同，需要开发者自行完成签名。代码签名不保证立即消除 SmartScreen 的信誉提示。

Linux 普通压缩包和 AppImage 不强制代码签名。可以用 GPG 提供可验证的签名，并公开发布公钥和校验摘要。发行版仓库按对应包管理器规则签名。Release 工作流生成 Windows EXE 安装器和 Linux 分架构压缩包。

### GitHub Actions 的材料映射

发布工作流从受保护的 `release-production` 环境读取下列 Secrets。Fork 默认不继承这些配置。工作流把 keystore、证书和 Profile 写入 runner 的私有目录，再把文件路径传给构建工具。

| Secret | 用途 |
|---|---|
| `ANDROID_KEYSTORE_BASE64` | Android keystore，解码后将文件路径传给 `ANDROID_STORE_FILE` |
| `ANDROID_STORE_PASSWORD`、`ANDROID_KEY_ALIAS`、`ANDROID_KEY_PASSWORD` | Android keystore 密码、密钥别名和密钥密码 |
| `IOS_CERTIFICATE_P12_BASE64`、`IOS_CERTIFICATE_PASSWORD` | 导入 Apple 分发证书及私钥 |
| `IOS_PROVISIONING_PROFILE_BASE64` | 主应用 `cn.edu.ubaa` 的 App Store Profile |
| `IOS_WIDGET_PROVISIONING_PROFILE_BASE64` | 课表组件扩展 `cn.edu.ubaa.widget` 的 App Store Profile |
| `APPSTORE_KEY_ID`、`APPSTORE_ISSUER_ID`、`APPSTORE_PRIVATE_KEY` | App Store Connect 上传认证 |
| `MACOS_CERTIFICATE_P12_BASE64`、`MACOS_CERTIFICATE_PASSWORD` | 导入 macOS Developer ID 分发证书及私钥 |
| `OHOS_KEYSTORE_BASE64`、`OHOS_CERTIFICATE_BASE64`、`OHOS_PROFILE_BASE64` | 还原 HarmonyOS 发布签名文件 |
| `OHOS_STORE_PASSWORD`、`OHOS_KEY_ALIAS`、`OHOS_KEY_PASSWORD` | HarmonyOS keystore 原始密码、密钥别名和密钥原始密码 |
| `APPGALLERY_APP_ID`、`APPGALLERY_SERVICE_ACCOUNT_JSON` | AppGallery 应用标识和上传认证 |
| `UBAA_DEPLOY_KEY`、`UBAA_DEPLOY_HOST_KEYS` | 通知服务器分发产物的 SSH 密钥与固定主机公钥 |

仅在可信分支的发布作业读取这些材料。无论构建成功还是失败，都应清理临时文件和 Keychain。发布 artifact 不包含签名材料。Base64 只提供编码。

## 验证

### 配置完成后的检查

签名前按[环境与命令](../development/setup-and-commands.md#检查选择与完成条件)完成对应候选的检查，签名后按[发布流程](flutter-release.md)完成发布验收。重点核对最终包的应用标识、签名证书、版本号、权限，以及旧正式版本覆盖安装后的启动、数据保留和回退行为。

同包名和正确签名仅满足升级身份条件。旧版 Kotlin 与新版 Flutter/Rust 的配置、数据库和凭据格式可能不同，仍需检查数据兼容；首次启动要求重新登录或无法回退的情况必须明确告知用户。不要通过先卸载旧版来替代覆盖升级验收。

## 故障处理

- 只提供了部分签名字段：入口直接失败。补齐整组字段，或全部留空构建无签名包。
- 签名或公证失败：停止分发，核对证书、Profile、Team 与 Bundle ID 是否匹配，不改用其他身份或关闭沙盒绕过。
- 证书与旧正式包不一致：不要分发，Android 原密钥丢失时不能随意重新生成替代。

官方参考：[Android 签名](https://developer.android.com/studio/publish/app-signing)、[Apple Profile](https://developer.apple.com/help/account/provisioning-profiles/create-an-app-store-provisioning-profile)、[Developer ID](https://developer.apple.com/developer-id/)、[MSIX 签名](https://learn.microsoft.com/en-us/windows/msix/package/signing-package-overview)、[AppImage 签名](https://docs.appimage.org/packaging-guide/optional/signatures.html)。
