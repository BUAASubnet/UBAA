import { existsSync, realpathSync } from "node:fs";
import { readFile } from "node:fs/promises";
import {
  createServer,
  type IncomingMessage,
  type Server,
  type ServerResponse,
} from "node:http";
import type { AddressInfo } from "node:net";
import { resolve } from "node:path";
import { fileURLToPath } from "node:url";
import type pg from "pg";
import { runAggregation } from "./aggregate";
import { type BootstrapContent, handleBootstrap } from "./bootstrap";
import { createPool } from "./database";
import {
  createShareTokenCache,
  DEFAULT_BHPAN_SHARE_ID,
  describe,
  describeUpdateManifest,
  type FetchLike,
  handleDownload,
  type ReleaseManifest,
} from "./downloads";
import { BootstrapCache, RateLimit, type RateLimiter } from "./environment";
import { eraseTelemetry } from "./erase";
import { logError } from "./log";
import { migrateSchema } from "./migrations";
import {
  clientIp,
  INVALID_PAYLOAD,
  headerValue,
  type HttpResponse,
} from "./request";
import { reportTelemetry } from "./telemetry";

export type AppServerDeps = {
  pool: pg.Pool;
  userKeySecret: string;
  loadContent: () => Promise<BootstrapContent>;
  limits: {
    telemetry: RateLimiter;
    telemetryIp?: RateLimiter;
    erase: RateLimiter;
    eraseIp?: RateLimiter;
    bootstrap: RateLimiter;
  };
  bootstrapCache?: BootstrapCache;
  publishedPath?: string;
  shareId?: string;
  fetch?: FetchLike;
};

function sendResponse(res: ServerResponse, response: HttpResponse): void {
  res.writeHead(response.status, response.headers);
  if (response.body !== undefined) {
    res.end(response.body);
  } else {
    res.end();
  }
}

function isEnoent(error: unknown): boolean {
  return (
    typeof error === "object" &&
    error !== null &&
    "code" in error &&
    (error as { code?: unknown }).code === "ENOENT"
  );
}

async function readPublished(deps: AppServerDeps) {
  const publishedPath = deps.publishedPath ?? "/var/lib/ubaa/published.json";

  const manifest = JSON.parse(
    await readFile(publishedPath, "utf8"),
  ) as ReleaseManifest;
  const source = {
    version: manifest.version,
    build: manifest.build,
    shareId: deps.shareId ?? DEFAULT_BHPAN_SHARE_ID,
    directory: [`v${manifest.version}`, String(manifest.build)],
  };
  return { manifest, source };
}

async function handleDownloadsRoute(
  method: string,
  pathname: string,
  deps: AppServerDeps,
  resolveToken: ReturnType<typeof createShareTokenCache>,
): Promise<HttpResponse> {
  try {
    const { manifest, source } = await readPublished(deps);
    if (pathname === "/release-data.json") {
      return {
        status: 200,
        headers: {
          "Content-Type": "application/json",
          "Cache-Control": "no-store",
        },
        body: JSON.stringify(describe(manifest, source)),
      };
    }
    return await handleDownload(method, pathname, manifest, source, {
      send: deps.fetch,
      resolveToken,
    });
  } catch (error) {
    logError("downloads_failed", error, { method, path: pathname });
    return {
      status: isEnoent(error) ? 404 : 500,
      headers: { "Cache-Control": "no-store" },
    };
  }
}

async function handleApiRequest(
  req: IncomingMessage,
  url: URL,
  deps: AppServerDeps,
  bootstrapCache: BootstrapCache,
): Promise<HttpResponse> {
  const method = req.method ?? "GET";
  const pathname = url.pathname;
  const requestOrigin = headerValue(req.headers, "origin");
  if (requestOrigin !== undefined) {
    const host = headerValue(req.headers, "host");
    if (!host || requestOrigin !== `https://${host}`) {
      return { status: 403 };
    }
  }

  try {
    if (method === "POST") {
      if (pathname === "/v1/telemetry") {
        return await reportTelemetry(req, {
          pool: deps.pool,
          userKeySecret: deps.userKeySecret,
          rateLimit: deps.limits.telemetry,
          ipRateLimit: deps.limits.telemetryIp,
        });
      }
      if (pathname === "/v1/telemetry/erase") {
        return await eraseTelemetry(req, {
          pool: deps.pool,
          rateLimit: deps.limits.erase,
          ipRateLimit: deps.limits.eraseIp,
        });
      }
    }
    if (method === "GET" && pathname === "/v1/update/manifest") {
      if (!deps.limits.bootstrap.allow(clientIp(req))) return { status: 429 };
      if (
        req.headers.cookie !== undefined ||
        req.headers.authorization !== undefined
      )
        return INVALID_PAYLOAD;
      try {
        const { manifest, source } = await readPublished(deps);
        return {
          status: 200,
          headers: {
            "Content-Type": "application/json",
            "Cache-Control": "public, max-age=60",
          },
          body: JSON.stringify(describeUpdateManifest(manifest, source)),
        };
      } catch (error) {
        const missing = isEnoent(error);
        if (!missing) logError("update_manifest_failed", error);
        return {
          status: missing ? 404 : 500,
          headers: { "Cache-Control": "no-store" },
        };
      }
    }
    if (method === "GET" && pathname === "/v1/bootstrap") {
      return await handleBootstrap(
        url.searchParams,
        req.headers,
        {
          rateLimit: deps.limits.bootstrap,
          cache: bootstrapCache,
          loadContent: deps.loadContent,
        },
        req.socket?.remoteAddress,
      );
    }
    return { status: 404 };
  } catch (error) {
    // 数据库或运行时错误可能包含输入信息，只记录脱敏元数据。
    logError("request_failed", error, { method, path: pathname });
    return { status: 500 };
  }
}

export function createAppServer(deps: AppServerDeps): Server {
  const bootstrapCache = deps.bootstrapCache ?? new BootstrapCache();
  const resolveToken = createShareTokenCache();
  const server = createServer(async (req, res) => {
    const method = req.method ?? "GET";
    let pathname = "/";
    try {
      const url = new URL(req.url ?? "/", "http://127.0.0.1");
      pathname = url.pathname;
      let response: HttpResponse;
      if (pathname === "/healthz") {
        await deps.pool.query("SELECT 1");
        response = {
          status: 200,
          headers: { "Content-Type": "text/plain; charset=utf-8" },
          body: "ok\n",
        };
      } else if (
        pathname === "/release-data.json" ||
        pathname.startsWith("/downloads/")
      ) {
        response = await handleDownloadsRoute(
          method,
          pathname,
          deps,
          resolveToken,
        );
      } else {
        response = await handleApiRequest(req, url, deps, bootstrapCache);
      }
      sendResponse(res, response);
    } catch (error) {
      logError("http_handler_failed", error, { method, path: pathname });
      if (!res.headersSent) {
        res.writeHead(500);
        res.end();
      } else {
        res.destroy();
      }
    }
  });
  server.requestTimeout = 30_000;
  return server;
}

function resolveMigrationsDir(): URL {
  const built = new URL("../../migrations/", import.meta.url);
  if (existsSync(built)) return built;
  return new URL("../migrations/", import.meta.url);
}

async function main(): Promise<void> {
  const pool = createPool(process.env.DATABASE_URL ?? "");
  const secret = process.env.USER_KEY_SECRET;
  if (!secret) throw new Error("缺少遥测用户标识密钥");
  const configPath = process.env.APP_CONFIG_PATH ?? "/etc/ubaa/content.json";

  if (process.argv.includes("--migrate")) {
    await migrateSchema(pool, resolveMigrationsDir());
    await pool.end();
    return;
  }
  if (process.argv.includes("--aggregate")) {
    await runAggregation(pool, Date.now());
    await pool.end();
    return;
  }

  const server = createAppServer({
    pool,
    userKeySecret: secret,
    loadContent: async () => {
      const parsed = JSON.parse(await readFile(configPath, "utf8")) as Record<
        string,
        unknown
      >;
      return {
        channels: parsed.channels ?? null,
        announcements: parsed.announcements ?? null,
      };
    },
    publishedPath:
      process.env.PUBLISHED_MANIFEST_PATH ?? "/var/lib/ubaa/published.json",
    shareId: process.env.BHPAN_SHARE_ID || DEFAULT_BHPAN_SHARE_ID,
    limits: {
      telemetry: new RateLimit(5),
      telemetryIp: new RateLimit(300),
      erase: new RateLimit(3),
      eraseIp: new RateLimit(60),
      bootstrap: new RateLimit(600),
    },
  });
  server.listen(Number(process.env.PORT ?? 10080), "127.0.0.1", () => {
    console.log(
      `Ready on http://127.0.0.1:${(server.address() as AddressInfo).port}`,
    );
  });
  process.on("SIGTERM", () =>
    server.close(() => {
      void pool.end();
    }),
  );
}

function isDirectEntry(): boolean {
  if (!process.argv[1]) return false;
  try {
    return (
      realpathSync(resolve(process.argv[1])) ===
      realpathSync(fileURLToPath(import.meta.url))
    );
  } catch {
    return resolve(process.argv[1]) === fileURLToPath(import.meta.url);
  }
}

if (isDirectEntry()) {
  await main();
}
