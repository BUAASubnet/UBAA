import { logError } from "./log";
import type { HttpResponse } from "./request";

export const DEFAULT_BHPAN_SHARE_ID = "AA61B7EDC6F2BC4AF5B040FAF0563AD160";

const BHPAN_ORIGIN = "https://bhpan.buaa.edu.cn";

// 下载页展示的平台与架构；清单缺少其中任何文件、大小或地址时报错。
const PLATFORMS = {
  android: [
    ["android-arm64-v8a.apk", "ARM64（arm64-v8a）", "大多数手机和平板", "APK"],
    [
      "android-armeabi-v7a.apk",
      "ARMv7（armeabi-v7a）",
      "只支持 32 位应用的旧设备",
      "APK",
    ],
    ["android-x86_64.apk", "x86_64", "x86 架构的设备或模拟器", "APK"],
  ],
  windows: [
    ["windows-x64.exe", "x64（Intel / AMD）", "大多数 Windows 电脑", "EXE"],
  ],
  macos: [
    ["macos-arm64.dmg", "Apple Silicon", "“关于本机”显示 M 系列芯片", "DMG"],
    ["macos-x86_64.dmg", "Intel", "“关于本机”显示 Intel 处理器", "DMG"],
  ],
  linux: [
    ["linux-x64.tar.gz", "x64（x86_64）", "uname -m 显示 x86_64", "tar.gz"],
    [
      "linux-arm64.tar.gz",
      "ARM64（aarch64）",
      "uname -m 显示 aarch64",
      "tar.gz",
    ],
  ],
} as const;

export type ReleaseAsset = {
  name: string;
  size: number;
  sha256: string;
  url: string;
};

export type ReleaseManifest = {
  version: string;
  build: string;
  assets: ReleaseAsset[];
};

export type DownloadSource = {
  version: string;
  build: string;
  shareId: string;
  directory?: string[];
};

export type FetchLike = (
  input: string | URL,
  init?: RequestInit,
) => Promise<Response>;

function releasePicker(
  manifest: ReleaseManifest,
  downloadSource: Pick<DownloadSource, "version" | "build">,
) {
  const { version, build } = manifest;
  if (downloadSource.version !== version || downloadSource.build !== build) {
    throw new Error("分享版本与下载清单不符");
  }
  const prefix = `https://download.ubaa.top:10443/releases/v${version}/${build}/`;
  const assets = new Map(manifest.assets.map((asset) => [asset.name, asset]));
  return (name: string) => {
    const asset = assets.get(name);
    if (
      !asset ||
      !Number.isInteger(asset.size) ||
      asset.size <= 0 ||
      asset.url !== prefix + name
    ) {
      throw new Error(`发布清单中的 ${name} 缺失或不完整`);
    }
    return asset;
  };
}

export function describeUpdateManifest(
  manifest: ReleaseManifest,
  source: DownloadSource,
) {
  const { version, build } = manifest;
  if (
    typeof version !== "string" ||
    !/^\d+\.\d+\.\d+$/.test(version) ||
    typeof build !== "string" ||
    !/^\d+$/.test(build) ||
    typeof source.shareId !== "string" ||
    !source.shareId.trim()
  ) {
    throw new Error("发布版本或分享标识无效");
  }
  const pick = releasePicker(manifest, source);
  const assets = Object.values(PLATFORMS)
    .flat()
    .map(([suffix]) => {
      const { name, size, sha256, url } = pick(`UBAA-${version}-${suffix}`);
      if (typeof sha256 !== "string" || !/^[0-9a-f]{64}$/.test(sha256))
        throw new Error("安装包摘要无效");
      return { name, size, sha256, mirror_url: url };
    });
  return {
    schema: 1,
    version,
    build,
    bhpan: { share_id: source.shareId, directory: [`v${version}`, build] },
    assets,
  };
}

export function describe(
  manifest: ReleaseManifest,
  downloadSource: Pick<DownloadSource, "version" | "build"> = {
    version: manifest.version,
    build: manifest.build,
  },
) {
  const { version, build } = manifest;
  const find = releasePicker(manifest, downloadSource);
  const pick = (name: string) => {
    const asset = find(name);
    return {
      name,
      url: `/downloads/v${version}/${build}/${name}`,
      mirrorUrl: asset.url,
      size: `${(asset.size / 1e6).toFixed(1)} MB`,
    };
  };
  const platforms = Object.fromEntries(
    Object.entries(PLATFORMS).map(([platform, rows]) => [
      platform,
      rows.map(([suffix, label, hint, type]) => ({
        ...pick(`UBAA-${version}-${suffix}`),
        label,
        hint,
        type,
      })),
    ]),
  );
  return { version, build, platforms, licenses: pick("licenses.zip") };
}

// 只取得公开发布分享的临时 Token，交给浏览器完成后续下载。
export async function getShareToken(
  send: FetchLike = fetch,
  shareId = DEFAULT_BHPAN_SHARE_ID,
): Promise<string> {
  async function request(path: string, navigation = false) {
    const response = await send(`${BHPAN_ORIGIN}${path}`, {
      method: "GET",
      redirect: "manual",
      signal: AbortSignal.timeout(15000),
    });
    if (!response.ok && !(navigation && response.status === 302)) {
      throw new Error("云盘请求失败");
    }
    return response;
  }
  const info = (await (
    await request(`/api/shared-link/v1/links/${shareId}`)
  ).json()) as { password_required?: unknown };
  if (info.password_required !== false) throw new Error("发布分享需要密码");
  const page = await request(`/link/${shareId}`, true);
  const cookie = page.headers
    .getSetCookie()
    .find((value) => value.startsWith(`link_token:${shareId}=`));
  await page.body?.cancel();
  const token = cookie?.split(";", 1)[0].slice(`link_token:${shareId}=`.length);
  if (!token) throw new Error("分享授权缺失");
  return token;
}

export function createShareTokenCache() {
  const shareTokens = new Map<
    string,
    { expires: number; pending: Promise<string> }
  >();
  return function cachedShareToken(
    send: FetchLike = fetch,
    shareId = DEFAULT_BHPAN_SHARE_ID,
  ): Promise<string> {
    const now = Date.now();
    const cached = shareTokens.get(shareId);
    if (cached && cached.expires > now) return cached.pending;
    const pending = getShareToken(send, shareId).catch((error) => {
      const current = shareTokens.get(shareId);
      if (current?.pending === pending) shareTokens.delete(shareId);
      throw error;
    });
    shareTokens.set(shareId, { expires: now + 60_000, pending });
    return pending;
  };
}

export async function handleDownload(
  method: string,
  pathname: string,
  manifest: ReleaseManifest,
  source: DownloadSource,
  options: {
    send?: FetchLike;
    resolveToken?: typeof getShareToken;
  } = {},
): Promise<HttpResponse> {
  const send = options.send ?? fetch;
  const resolveToken = options.resolveToken ?? getShareToken;
  const prefix = `/downloads/v${manifest.version}/${manifest.build}/`;
  const headers = {
    "Cache-Control": "no-store",
    "Content-Type": "text/html; charset=utf-8",
  };
  if (method !== "GET" && method !== "HEAD") {
    return {
      status: 405,
      headers: { ...headers, Allow: "GET, HEAD" },
    };
  }
  const asset = manifest.assets.find((item) => pathname === prefix + item.name);
  if (!asset) return { status: 404, headers };
  if (method === "HEAD") return { status: 200, headers };
  try {
    if (
      source.version !== manifest.version ||
      source.build !== manifest.build
    ) {
      throw new Error("分享配置与发布版本不符");
    }
    const token = await resolveToken(send, source.shareId);
    return {
      status: 200,
      headers,
      body: downloadPage(
        { ...asset, directory: source.directory ?? [] },
        token,
      ),
    };
  } catch (error) {
    logError("download_token_failed", error);
    return {
      status: 502,
      headers,
      body: downloadPage(asset),
    };
  }
}

function escapeHtml(value: string): string {
  return String(value)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;")
    .replaceAll('"', "&quot;")
    .replaceAll("'", "&#39;");
}

function downloadPage(
  asset: ReleaseAsset & { directory?: string[] },
  token?: string,
): string {
  const payload = token
    ? `<script id="download-session" type="application/json">${JSON.stringify({ token, asset }).replaceAll("<", "\\u003c")}</script><script type="module" src="/download_client.js"></script>`
    : "";
  return `<!doctype html>
<html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"><title>下载 UBAA</title>
<style>body{font-family:system-ui,sans-serif;max-width:640px;margin:12vh auto;padding:0 24px;line-height:1.7;color:#243247;background:#f7f9fc}main{padding:28px;border:1px solid #dbe3ec;border-radius:16px;background:white}h1{font-size:24px;margin-top:0}p{overflow-wrap:anywhere}nav{display:flex;flex-wrap:wrap;gap:20px;margin-top:24px}a{color:#1976d2}#download-link{font-weight:600}</style></head>
<body><main><h1>下载 UBAA</h1><p>${escapeHtml(asset.name)}</p><p id="download-status" role="status">${token ? "正在获取下载地址，请稍候…" : "北航云盘暂时不可用，请重试或使用备用下载。"}</p><a id="download-link" hidden>开始下载</a><nav><a href="">重新尝试</a><a href="${escapeHtml(asset.url)}">备用下载</a><a href="/download">返回下载页</a></nav><noscript><p>使用北航云盘下载需要启用 JavaScript，也可以选择备用下载。</p></noscript></main>${payload}</body></html>`;
}
