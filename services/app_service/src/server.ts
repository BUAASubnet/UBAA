import { createServer } from "node:http";
import { readFile } from "node:fs/promises";
import { Readable } from "node:stream";
import { pipeline } from "node:stream/promises";
import { Database } from "./database";
import { migrateSchema } from "./migrations";
import { RateLimit, ResponseCache, type Environment } from "./environment";
import app from "./index";

import {
  getShareToken,
  handleDownload,
} from "../../../docs/site/download_worker.js";
import { describe } from "../../../docs/site/download_model.js";

const db = new Database(process.env.DATABASE_URL!);
const secret = process.env.USER_KEY_SECRET;
if (!secret) throw new Error("缺少遥测用户标识密钥");
const configPath = process.env.APP_CONFIG_PATH ?? "/etc/ubaa/content.json";
const env: Environment = {
  DB: db,
  USER_KEY_SECRET: secret,
  TELEMETRY_LIMIT: new RateLimit(5),
  TELEMETRY_IP_LIMIT: new RateLimit(60),
  ERASE_LIMIT: new RateLimit(3),
  ERASE_IP_LIMIT: new RateLimit(20),
  BOOTSTRAP_LIMIT: new RateLimit(600),
  CACHE: new ResponseCache(),
  APP_CONFIG: {
    async get(key) {
      return JSON.parse(await readFile(configPath, "utf8"))[key] ?? null;
    },
  },
};

if (process.argv.includes("--migrate")) {
  await migrateSchema(db, new URL("../../migrations/", import.meta.url));
  await db.close();
} else if (process.argv.includes("--aggregate")) {
  await app.scheduled({ scheduledTime: Date.now(), noRetry() {} }, env);
  await db.close();
} else {
  const server = createServer(async (incoming, outgoing) => {
    try {
      const headers = new Headers();
      for (const [name, value] of Object.entries(incoming.headers)) {
        if (value !== undefined)
          headers.set(name, Array.isArray(value) ? value.join(", ") : value);
      }
      const request = new Request(
        `https://${headers.get("host")}${incoming.url}`,
        {
          method: incoming.method,
          headers,
          body: ["GET", "HEAD"].includes(incoming.method!)
            ? undefined
            : Readable.toWeb(incoming),
          duplex: "half",
        } as RequestInit,
      );
      const response =
        incoming.url === "/healthz"
          ? (await db.prepare("SELECT 1").first(), new Response("ok\n"))
          : incoming.url?.startsWith("/downloads/") ||
              incoming.url === "/release-data.json"
            ? await downloads(request)
            : await app.fetch(request, env);
      outgoing.writeHead(response.status, Object.fromEntries(response.headers));
      if (response.body)
        await pipeline(
          Readable.fromWeb(
            response.body as import("node:stream/web").ReadableStream,
          ),
          outgoing,
        );
      else outgoing.end();
    } catch {
      if (!outgoing.headersSent) {
        outgoing.writeHead(500);
        outgoing.end();
      } else {
        outgoing.destroy();
      }
    }
  });
  server.requestTimeout = 30_000;
  server.listen(Number(process.env.PORT ?? 10080), "127.0.0.1", () => {
    console.log(
      `Ready on http://127.0.0.1:${(server.address() as import("node:net").AddressInfo).port}`,
    );
  });
  process.on("SIGTERM", () =>
    server.close(() => {
      void db.close();
    }),
  );
}

const shareTokens = new Map<
  string,
  { expires: number; pending: Promise<string> }
>();

function cachedShareToken(send = fetch, shareId?: string) {
  const key = shareId ?? "";
  const now = Date.now();
  const cached = shareTokens.get(key);
  if (cached && cached.expires > now) return cached.pending;
  const pending = getShareToken(send, shareId).catch((error) => {
    const current = shareTokens.get(key);
    if (current?.pending === pending) shareTokens.delete(key);
    throw error;
  });
  shareTokens.set(key, { expires: now + 60_000, pending });
  return pending;
}

async function downloads(request: Request): Promise<Response> {
  try {
    const manifest = JSON.parse(
      await readFile("/var/lib/ubaa/published.json", "utf8"),
    );
    const source = {
      version: manifest.version,
      build: manifest.build,
      shareId: "AA61B7EDC6F2BC4AF5B040FAF0563AD160",
      directory: [`v${manifest.version}`, String(manifest.build)],
    };
    if (new URL(request.url).pathname === "/release-data.json")
      return Response.json(describe(manifest, source), {
        headers: { "Cache-Control": "no-store" },
      });
    return await handleDownload(
      request,
      { ASSETS: { fetch: async () => new Response(null, { status: 404 }) } },
      fetch,
      manifest,
      source,
      cachedShareToken,
    );
  } catch {
    return new Response(null, {
      status: 404,
      headers: { "Cache-Control": "no-store" },
    });
  }
}
