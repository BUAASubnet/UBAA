---
description: 下载 UBAA：App Store 与 AppGallery 链接，Android、Windows、macOS、Linux 安装包（桌面包自带 ubaa-cli 与 MCP），以及系统要求与安装说明。
---

<script setup>
import { provide, ref } from 'vue'
import { useRelease } from './components/use_release.js'
const { release, loading } = useRelease()
provide('release', release)
provide('releaseLoading', loading)
import DownloadSuggest from './components/DownloadSuggest.vue'
import DownloadOptions from './components/DownloadOptions.vue'
import PlatformGrid from './components/PlatformGrid.vue'

const useBhpan = ref(true)
provide('useBhpan', useBhpan)
</script>

# 下载 UBAA

<p v-if="release">当前版本 v{{ release.version }}（构建 {{ release.build }}）。桌面安装包内置 <code>ubaa-cli</code>，支持命令行脚本与本机 MCP 接入。</p>
<p v-else-if="loading" role="status">正在加载下载信息…</p>
<p v-else>安装包尚未发布或发布信息暂时不可用，请稍后重试。</p>

<label v-if="release" class="download-source-toggle">
  <input v-model="useBhpan" type="checkbox" role="switch" />
  使用北航云盘下载
</label>
<p v-if="release" class="download-source-note">{{ useBhpan ? '当前使用北航云盘。下载异常时可关闭开关改用备用源。' : '当前使用备用下载。开启开关可切回北航云盘。' }}</p>

<DownloadSuggest />

<PlatformGrid />

安装后请查看[快速上手](/guide/start)。

## Android {#android}

需要 Android 7.0 及以上。一般手机和平板选 **ARM64**。

<DownloadOptions platform="android" />

打开 APK 并按系统提示允许对应应用安装未知来源安装包。

## Windows {#windows}

需要 64 位 Windows 10 或 11。安装目录同时包含图形应用与 `ubaa-cli.exe`（见 [CLI 与 MCP](/cli/)）。

<DownloadOptions platform="windows" />

- 安装到当前用户目录，无需管理员权限；升级时直接运行新安装包覆盖即可。
- 安装包暂未代码签名，若 SmartScreen 提示“Windows 已保护你的电脑”，确认来源为本页后选“更多信息”→“仍要运行”。

## macOS {#macos}

需要 macOS 12 及以上。M 系列芯片选 **Apple Silicon**，Intel 处理器选 **Intel**。已签名并经 Apple 公证，`ubaa-cli` 位于 `UBAA.app/Contents/MacOS/ubaa-cli`（见 [CLI 与 MCP](/cli/)）。

<DownloadOptions platform="macos" />

打开 DMG，将 `UBAA` 拖入“应用程序”文件夹即可使用。

## Linux {#linux}

运行 `uname -m` 确认架构。构建环境为 Ubuntu 24.04，需要 GTK 3。

<DownloadOptions platform="linux" />

- 解压后保留完整 `bundle` 目录：`UBAA` 为图形应用，`ubaa-cli` 为命令行与 MCP 程序（见 [CLI 与 MCP](/cli/)）。
- 图形应用播放视频依赖系统 `libmpv` 与 `libepoxy`，Ubuntu 24.04 可执行 `sudo apt install libmpv2 libepoxy0`。
- 应用默认凭据存储（多账号持久化）与 `ubaa-cli` 凭据存储依赖已解锁的 Secret Service（如 GNOME Keyring）；不可用时应用将降级为纯内存临时模式。

## iOS {#ios}

需要 iOS 15 及以上（桌面小组件需 iOS 17+），适配 iPhone 与 iPad。

<DownloadOptions platform="ios" />

## HarmonyOS {#ohos}

通过华为应用市场（AppGallery）分发，支持桌面小组件。

<DownloadOptions platform="ohos" />

## 其他下载

- <span v-if="release"><a :href="useBhpan ? release.licenses.url : release.licenses.mirrorUrl" target="_self">第三方软件许可证</a>（{{ release.licenses.size }}）随安装包一同提供。</span><span v-else>第三方软件许可证随安装包一同提供。</span>
- 历史版本与发布记录见 [GitHub Releases](https://github.com/BUAASubnet/UBAA/releases)。
- 安装或运行异常见[常见问题](/tech/troubleshooting)。

<style scoped>
.download-source-toggle { display: inline-flex; align-items: center; gap: 0.5rem; cursor: pointer; font-weight: 600; }
.download-source-toggle input { appearance: none; position: relative; width: 2.5rem; height: 1.5rem; margin: 0; border: 1px solid var(--vp-c-divider); border-radius: 1rem; background: var(--vp-c-default-3); cursor: pointer; transition: background 0.2s; }
.download-source-toggle input::after { content: ''; position: absolute; top: 3px; left: 3px; width: 1rem; height: 1rem; border-radius: 50%; background: var(--vp-c-white); box-shadow: 0 1px 3px #0003; transition: transform 0.2s; }
.download-source-toggle input:checked { background: var(--vp-c-brand-1); }
.download-source-toggle input:checked::after { transform: translateX(1rem); }
.download-source-toggle input:focus-visible { outline: 2px solid var(--vp-c-brand-1); outline-offset: 3px; }
.download-source-note { margin-top: 0.5rem; color: var(--vp-c-text-2); font-size: 0.875rem; }
</style>
