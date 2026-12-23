import { mkdtemp, rm, writeFile } from "node:fs/promises";
import { tmpdir } from "node:os";
import { join } from "node:path";
import { expect, it } from "vitest";
import {
  DEFAULT_BHPAN_SHARE_ID,
  describe,
  describeUpdateManifest,
  type DownloadSource,
  type FetchLike,
  handleDownload,
  type ReleaseManifest,
} from "../src/downloads";
import { createAppServer } from "../src/server";
import { RateLimit } from "../src/environment";
import {
  pool,
  USER_KEY_SECRET,
  defaultLimits,
  contentState,
  startServer,
} from "./runtime";

const version = "2.0.0";
const build = "2004";
const prefix = `https://download.ubaa.top:10443/releases/v${version}/${build}/`;

const manifest: ReleaseManifest = {
  version,
  build,
  assets: [
    "UBAA-2.0.0-android-arm64-v8a.apk",
    "UBAA-2.0.0-android-armeabi-v7a.apk",
    "UBAA-2.0.0-android-x86_64.apk",
    "UBAA-2.0.0-windows-x64.exe",
    "UBAA-2.0.0-macos-arm64.dmg",
    "UBAA-2.0.0-macos-x86_64.dmg",
    "UBAA-2.0.0-linux-x64.tar.gz",
    "UBAA-2.0.0-linux-arm64.tar.gz",
    "licenses.zip",
  ].map((name, index) => ({
    name,
    size: (index + 1) * 1_500_000,
    sha256: String(index).repeat(64).slice(0, 64),
    url: prefix + name,
  })),
};

const source: DownloadSource = {
  version,
  build,
  shareId: DEFAULT_BHPAN_SHARE_ID,
  directory: [],
};

const asset = manifest.assets[0];
const path = `/downloads/v${manifest.version}/${manifest.build}/${asset.name}`;

function upstream({ password = false, status = 200 } = {}) {
  const calls: { url: string; init?: RequestInit }[] = [];
  const send: FetchLike = async (input, init) => {
    const url = String(input);
    calls.push({ url, init });
    if (url.endsWith(`/links/${source.shareId}`)) {
      return Response.json({ password_required: password }, { status });
    }
    if (url.endsWith(`/link/${source.shareId}`)) {
      return new Response(null, {
        status: 302,
        headers: [
          ["Set-Cookie", "INGRESSCOOKIE=synthetic; Path=/"],
          [
            "Set-Cookie",
            `link_token:${source.shareId}=synthetic-token; Path=/`,
          ],
        ],
      });
    }
    throw new Error(`意外的上游请求: ${url}`);
  };
  return { send, calls };
}

it("下载页的安装包和许可证使用动态下载入口并保留备用地址", () => {
  const data = describe(manifest, source);
  for (const item of [...Object.values(data.platforms).flat(), data.licenses]) {
    expect(item.url).toBe(
      `/downloads/v${manifest.version}/${manifest.build}/${item.name}`,
    );
    expect(item.mirrorUrl).toBe(
      manifest.assets.find((a) => a.name === item.name)?.url,
    );
  }
});

it("分享版本与发布清单不同则阻止生成下载元数据", () => {
  expect(() => describe(manifest, { ...source, build: "other" })).toThrow(
    /分享版本/,
  );
});

it("下载路由只申请分享授权，并把下载准备页交给浏览器", async () => {
  const mock = upstream();
  const result = await handleDownload("GET", path, manifest, source, {
    send: mock.send,
  });
  expect(result.status).toBe(200);
  expect(result.headers?.["Content-Type"]).toMatch(/text\/html/);
  expect(result.headers?.["Cache-Control"]).toBe("no-store");
  expect(result.headers?.["Set-Cookie"]).toBeUndefined();
  const html = result.body ?? "";
  const match = html.match(
    /<script id="download-session" type="application\/json">(.*?)<\/script>/s,
  );
  expect(match).not.toBeNull();
  const payload = JSON.parse(match![1]);
  expect(payload.token).toBe("synthetic-token");
  expect(payload.asset).toEqual({ ...asset, directory: [] });
  expect(mock.calls).toHaveLength(2);
});

it("HEAD 不申请分享授权，分享需密码和上游失败时保留备用下载", async () => {
  const failSend: FetchLike = async () => {
    throw new Error("HEAD 不应请求云盘");
  };
  const head = await handleDownload("HEAD", path, manifest, source, {
    send: failSend,
  });
  expect(head.status).toBe(200);
  expect(head.body).toBeUndefined();
  for (const options of [{ password: true }, { status: 403 }]) {
    const mock = upstream(options);
    const result = await handleDownload("GET", path, manifest, source, {
      send: mock.send,
    });
    expect(result.status).toBe(502);
    const html = result.body ?? "";
    expect(html).toContain(asset.url);
    expect(html).not.toContain("synthetic-token");
  }
});

it("未知文件和写方法不触发上游请求", async () => {
  const failSend: FetchLike = async () => {
    throw new Error("不应请求云盘");
  };
  expect(
    (
      await handleDownload("GET", `${path}.unknown`, manifest, source, {
        send: failSend,
      })
    ).status,
  ).toBe(404);
  expect(
    (
      await handleDownload("POST", path, manifest, source, {
        send: failSend,
      })
    ).status,
  ).toBe(405);
});

it("下载页对正文中的资源名与备用地址执行 HTML 转义", async () => {
  const customManifest: ReleaseManifest = {
    version: "2.0.0",
    build: "99",
    assets: [
      {
        name: "pkg&'test'.apk",
        size: 4,
        sha256: "0".repeat(64),
        url: 'https://example.invalid/a"b<c>?d=1&e=2',
      },
    ],
  };
  const customSource: DownloadSource = {
    version: "2.0.0",
    build: "99",
    shareId: source.shareId,
    directory: [],
  };
  const response = await handleDownload(
    "GET",
    `/downloads/v2.0.0/99/${customManifest.assets[0].name}`,
    customManifest,
    customSource,
    { send: upstream().send },
  );
  expect(response.status).toBe(200);
  const html = response.body ?? "";
  expect(html).toContain("<p>pkg&amp;&#39;test&#39;.apk</p>");
  expect(html).toContain(
    'href="https://example.invalid/a&quot;b&lt;c&gt;?d=1&amp;e=2"',
  );
});

it("HTTP 路由区分清单缺失 404 与损坏 500，并忽略 /release-data.json 查询参数", async () => {
  const dir = await mkdtemp(join(tmpdir(), "ubaa-downloads-"));
  const publishedPath = join(dir, "published.json");
  const server = await startServer({
    publishedPath,
    fetch: upstream().send,
  });
  try {
    const missing = await fetch(`${server.url}/release-data.json`);
    expect(missing.status).toBe(404);
    expect(missing.headers.get("Cache-Control")).toBe("no-store");

    await writeFile(publishedPath, "{broken", "utf8");
    const corrupt = await fetch(`${server.url}/release-data.json`);
    expect(corrupt.status).toBe(500);
    expect(corrupt.headers.get("Cache-Control")).toBe("no-store");

    await writeFile(publishedPath, JSON.stringify(manifest), "utf8");
    const ok = await fetch(`${server.url}/release-data.json?t=1`);
    expect(ok.status).toBe(200);
    expect(ok.headers.get("Cache-Control")).toBe("no-store");
    expect(await ok.json()).toMatchObject({ version, build });
  } finally {
    await server.close();
    await rm(dir, { recursive: true, force: true });
  }
});

it("更新清单只投影八个直装包，逐项校验发布信息", () => {
  const assets = manifest.assets.slice(0, 8);
  expect(describeUpdateManifest({ ...manifest, assets }, source)).toEqual({
    schema: 1,
    version,
    build,
    bhpan: { share_id: source.shareId, directory: [`v${version}`, build] },
    assets: assets.map(({ name, size, sha256, url }) => ({
      name,
      size,
      sha256,
      mirror_url: url,
    })),
  });
  for (const change of [
    { version: "2.0" },
    { build: "a" },
    { shareId: "  " },
  ]) {
    expect(() =>
      describeUpdateManifest(manifest, { ...source, ...change }),
    ).toThrow();
  }
  for (const change of [
    { size: 0 },
    { size: 1.5 },
    { sha256: "A".repeat(64) },
    { url: prefix + "other" },
  ]) {
    expect(() =>
      describeUpdateManifest(
        { ...manifest, assets: [{ ...asset, ...change }, ...assets.slice(1)] },
        source,
      ),
    ).toThrow();
  }
  expect(() =>
    describeUpdateManifest({ ...manifest, assets: assets.slice(1) }, source),
  ).toThrow();
});

it("只读更新接口拒绝认证头、区分缺失和损坏、成功时只缓存公开字段", async () => {
  const dir = await mkdtemp(join(tmpdir(), "ubaa-update-"));
  const publishedPath = join(dir, "published.json");
  const mock = upstream();
  const server = createAppServer({
    pool,
    userKeySecret: USER_KEY_SECRET,
    loadContent: async () => contentState,
    limits: { ...defaultLimits, bootstrap: new RateLimit(1) },
    publishedPath,
    fetch: mock.send,
  });
  // 直接触发原生 HTTP 请求事件，无需监听端口。
  let ip = 0;
  function get(headers: Record<string, string> = {}) {
    return new Promise<Response>((resolve) => {
      let init: ResponseInit;
      server.emit(
        "request",
        {
          url: "/v1/update/manifest",
          method: "GET",
          headers: { "x-real-ip": String(++ip), ...headers },
        },
        {
          writeHead(status: number, headers: Record<string, string>) {
            init = { status, headers };
          },
          end(body?: string) {
            resolve(new Response(body, init));
          },
        },
      );
    });
  }
  try {
    for (const key of ["cookie", "authorization"]) {
      expect((await get({ [key]: "synthetic" })).status).toBe(400);
    }
    expect((await get({ "x-real-ip": "1" })).status).toBe(429);
    const missing = await get();
    expect(missing.status).toBe(404);
    expect(missing.headers.get("Cache-Control")).toBe("no-store");
    await writeFile(publishedPath, "{broken");
    expect((await get()).status).toBe(500);
    await writeFile(
      publishedPath,
      JSON.stringify({ ...manifest, token: "synthetic-token" }),
    );
    const ok = await get();
    expect(ok.status).toBe(200);
    expect(ok.headers.get("Cache-Control")).toBe("public, max-age=60");
    expect(ok.headers.get("Content-Type")).toBe("application/json");
    expect(ok.headers.has("set-cookie")).toBe(false);
    expect(await ok.json()).toEqual(describeUpdateManifest(manifest, source));
    expect(mock.calls).toHaveLength(0);
  } finally {
    await rm(dir, { recursive: true, force: true });
  }
});
