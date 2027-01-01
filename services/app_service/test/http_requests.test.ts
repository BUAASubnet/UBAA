import { beforeAll, expect, it } from "vitest";
import { RateLimit } from "../src/environment";
import { APP_SERVICE_SCHEMA_VERSION } from "../src/schema";
import { getServerUrl, pool, startServer } from "./runtime";
import { createBatch, erase, migrate } from "./telemetry_support";

beforeAll(migrate);

async function send(path: string, body: unknown, headers?: HeadersInit) {
  const baseUrl = await getServerUrl();
  return fetch(`${baseUrl}${path}`, {
    method: "POST",
    body: JSON.stringify(body),
    headers: headers ?? { "Content-Type": "application/json" },
  });
}

it("应用服务对未知路径返回空的 404，健康检查忽略查询参数", async () => {
  const baseUrl = await getServerUrl();
  const unknown = await fetch(`${baseUrl}/unknown`);
  expect(unknown.status).toBe(404);
  expect(await unknown.text()).toBe("");
  const health = await fetch(`${baseUrl}/healthz?probe=1`);
  expect(health.status).toBe(200);
  expect(await health.text()).toBe("ok\n");
});

it("RateLimit 淘汰最旧键以保持窗口容量有界", () => {
  const limit = new RateLimit(2, 60_000, 2);
  expect(limit.allow("a")).toBe(true);
  expect(limit.allow("a")).toBe(true);
  expect(limit.allow("a")).toBe(false);
  expect(limit.allow("b")).toBe(true);
  // 插入第三个键 c 后，最旧键 a 被淘汰，重新计数
  expect(limit.allow("c")).toBe(true);
  expect(limit.allow("a")).toBe(true);
});

it("上报接口拒绝未知字段并只返回机器码", async () => {
  const response = await send("/v1/telemetry", {
    ...createBatch(),
    unexpected: "synthetic",
  });
  expect(response.status).toBe(400);
  expect(await response.json()).toBe("invalid_payload");
  expect(response.headers.has("Access-Control-Allow-Origin")).toBe(false);
});

it("对不存在的安装删除也返回 204", async () => {
  const response = await send("/v1/telemetry/erase", {
    schema: APP_SERVICE_SCHEMA_VERSION,
    install_id: crypto.randomUUID(),
  });
  expect(response.status).toBe(204);
  expect(await response.text()).toBe("");
});

it("上报入口拒绝非 JSON 正文", async () => {
  const response = await send(
    "/v1/telemetry",
    {},
    {
      "Content-Type": "text/plain",
    },
  );
  expect(response.status).toBe(415);
});

it("PostgreSQL 初始化应建立批次的 nonce 列和定时任务状态表", async () => {
  const batch = await pool.query<{ name: string }>(
    "SELECT column_name AS name FROM information_schema.columns WHERE table_name = 'batches' AND column_name = 'nonce'",
  );
  const state = await pool.query<{ name: string }>(
    "SELECT column_name AS name FROM information_schema.columns WHERE table_name = 'job_state' AND column_name = 'last_success_day'",
  );
  expect(batch.rows[0]?.name).toBe("nonce");
  expect(state.rows[0]?.name).toBe("last_success_day");
});

it("按 UTF-8 字节限制流式正文，接受恰好 128 KiB", async () => {
  const baseUrl = await getServerUrl();
  const [exact, oversized] = [createBatch(), createBatch()];
  const limit = 128 * 1024;
  const valid = JSON.stringify(exact).padEnd(limit, " ");
  const multibyte = JSON.stringify({ ...oversized, unexpected: "字" }).padEnd(
    limit,
    " ",
  );
  for (const [body, expected] of [
    [valid, 204],
    [multibyte, 413],
  ] as const) {
    const bytes = new TextEncoder().encode(body);
    const response = await fetch(`${baseUrl}/v1/telemetry`, {
      method: "POST",
      headers: { "Content-Type": "application/json; charset=utf-8" },
      body: new ReadableStream({
        start(controller) {
          controller.enqueue(bytes.subarray(0, 4096));
          controller.enqueue(bytes.subarray(4096));
          controller.close();
        },
      }),
      duplex: "half",
    } as RequestInit);
    expect(response.status).toBe(expected);
  }
  const rejected = await pool.query(
    "SELECT 1 FROM batches WHERE batch_id = $1",
    [oversized.batch_id],
  );
  expect(rejected.rows).toHaveLength(0);
});

it("拒绝跨域上报与预检，不提供 CORS", async () => {
  const baseUrl = await getServerUrl();
  const payload = createBatch();
  const crossOrigin = await send("/v1/telemetry", payload, {
    "Content-Type": "application/json",
    Origin: "https://different.invalid",
  });
  expect(crossOrigin.status).toBe(403);
  expect(crossOrigin.headers.has("Access-Control-Allow-Origin")).toBe(false);
  const preflight = await fetch(`${baseUrl}/v1/telemetry`, {
    method: "OPTIONS",
    headers: {
      Origin: "https://different.invalid",
      "Access-Control-Request-Method": "POST",
    },
  });
  expect(preflight.headers.has("Access-Control-Allow-Origin")).toBe(false);
  const stored = await pool.query("SELECT 1 FROM batches WHERE batch_id = $1", [
    payload.batch_id,
  ]);
  expect(stored.rows).toHaveLength(0);
});

it("上报按安装 ID 限流，删除使用独立的安装 ID 限流绑定", async () => {
  const payload = createBatch();
  for (let i = 0; i < 5; i++) {
    expect((await send("/v1/telemetry", payload)).status).toBe(204);
  }
  expect((await send("/v1/telemetry", payload)).status).toBe(429);
  expect((await send("/v1/telemetry", createBatch())).status).toBe(204);
  for (let i = 0; i < 3; i++) {
    expect((await erase(payload.install_id)).status).toBe(204);
  }
  expect((await erase(payload.install_id)).status).toBe(429);
});

it("启动配置按 IP 限流，其他 IP 不受影响", async () => {
  const requests = new Map<string, number>();
  const server = await startServer({
    limits: {
      telemetry: new RateLimit(5),
      erase: new RateLimit(3),
      bootstrap: {
        allow(key: string) {
          const count = (requests.get(key) ?? 0) + 1;
          requests.set(key, count);
          return count <= 2;
        },
      },
    },
  });
  try {
    const bootstrap = (ip: string) =>
      fetch(
        `${server.url}/v1/bootstrap?schema=${APP_SERVICE_SCHEMA_VERSION}&platform=android&channel=github&version=2.0.0`,
        { headers: { "X-Real-IP": ip } },
      );
    expect((await bootstrap("192.0.2.25")).status).toBe(200);
    expect((await bootstrap("192.0.2.25")).status).toBe(200);
    expect((await bootstrap("192.0.2.25")).status).toBe(429);
    expect((await bootstrap("192.0.2.26")).status).toBe(200);
    expect([...requests.entries()]).toEqual([
      ["192.0.2.25", 3],
      ["192.0.2.26", 1],
    ]);
  } finally {
    await server.close();
  }
});

it("遥测上报与擦除在配置 IP 限流时先按 X-Real-IP 限流", async () => {
  const server = await startServer({
    limits: {
      telemetry: new RateLimit(5),
      telemetryIp: new RateLimit(1),
      erase: new RateLimit(3),
      eraseIp: new RateLimit(1),
      bootstrap: new RateLimit(600),
    },
  });
  try {
    const sendTelemetry = () =>
      fetch(`${server.url}/v1/telemetry`, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "X-Real-IP": "198.51.100.1",
        },
        body: JSON.stringify(createBatch()),
      });
    expect((await sendTelemetry()).status).toBe(204);
    expect((await sendTelemetry()).status).toBe(429);

    const sendErase = () =>
      fetch(`${server.url}/v1/telemetry/erase`, {
        method: "POST",
        headers: {
          "Content-Type": "application/json",
          "X-Real-IP": "198.51.100.2",
        },
        body: JSON.stringify({
          schema: APP_SERVICE_SCHEMA_VERSION,
          install_id: crypto.randomUUID(),
        }),
      });
    expect((await sendErase()).status).toBe(204);
    expect((await sendErase()).status).toBe(429);
  } finally {
    await server.close();
  }
});

it("缺失 X-Real-IP 时回退 socket remoteAddress 进行内存限流", async () => {
  const seenKeys: string[] = [];
  const server = await startServer({
    limits: {
      telemetry: new RateLimit(5),
      telemetryIp: {
        allow(key: string) {
          seenKeys.push(key);
          return true;
        },
      },
      erase: new RateLimit(3),
      eraseIp: {
        allow(key: string) {
          seenKeys.push(key);
          return true;
        },
      },
      bootstrap: {
        allow(key: string) {
          seenKeys.push(key);
          return true;
        },
      },
    },
  });
  try {
    expect(
      (
        await fetch(`${server.url}/v1/telemetry`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify(createBatch()),
        })
      ).status,
    ).toBe(204);
    expect(
      (
        await fetch(`${server.url}/v1/telemetry/erase`, {
          method: "POST",
          headers: { "Content-Type": "application/json" },
          body: JSON.stringify({
            schema: APP_SERVICE_SCHEMA_VERSION,
            install_id: crypto.randomUUID(),
          }),
        })
      ).status,
    ).toBe(204);
    expect(
      (
        await fetch(
          `${server.url}/v1/bootstrap?schema=${APP_SERVICE_SCHEMA_VERSION}&platform=android&channel=github&version=2.0.0`,
        )
      ).status,
    ).toBe(200);
    expect(seenKeys).toHaveLength(3);
    for (const key of seenKeys) {
      expect(key).not.toBe("unknown");
      expect(key).toMatch(/127\.0\.0\.1|::1/);
    }
  } finally {
    await server.close();
  }
});
