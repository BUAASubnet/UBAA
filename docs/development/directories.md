# 目录命名

本页供新增或移动目录的贡献者使用，说明目录命名规则和保留原名的例外。

项目自有目录统一用下划线分隔单词，例如 `crates/ubaa_core`、`crates/ubaa_flutter_bridge`、`scripts/live/offline_startup`。新目录也遵循这条规则。文件名、Cargo 包名、发布名称、命令名和外部链接不属于目录命名，不随目录迁移改名。

交付产物按类别写入 Git 忽略的 `dist/<类别>/`，类别名用下划线分隔，例如 `dist/app_service/` 和 `dist/store_screenshots/`。本地运行证据放在 `.ubaa_local/` 的任务子目录，CI 临时签名材料放在 `$RUNNER_TEMP` 的独立子目录并在作业结束时清理。

测试临时文件放在 `target/test_tmp/<测试套件>/<运行>/`。每次运行创建独立目录，并在测试结束时只清理自己的目录。可通过 `UBAA_TEST_TMP` 指定根目录；CI 将其设为 `$RUNNER_TEMP/ubaa_test_tmp`，避免临时文件进入 Rust 缓存。

以下路径保留原名：

- `packages/ubaa_bindings/cargokit/` 是第三方工具源码。
- Android 的 `res/drawable-v21`、`res/mipmap-hdpi` 等资源限定目录由框架识别。

Cargo 包名（如 `ubaa-core`、`ubaa-command`）保持原值。历史证据目录及其原始 JSON、哈希清单不改写。

较早的本地 checkout 如果 CocoaPods 仍使用旧构建脚本，在 `apps/ubaa_flutter/macos` 或 `apps/ubaa_flutter/ios` 执行 `pod install --no-repo-update`，然后重新构建。
