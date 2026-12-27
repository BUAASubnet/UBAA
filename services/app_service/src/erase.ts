import type { IncomingMessage } from "node:http";
import type pg from "pg";
import { withTransaction } from "./database";
import type { RateLimiter } from "./environment";
import {
  headerValue,
  type HttpResponse,
  INVALID_PAYLOAD,
  readJson,
} from "./request";
import { validateEraseRequest } from "./schema";

export type EraseDeps = {
  pool: pg.Pool;
  rateLimit: RateLimiter;
  ipRateLimit?: RateLimiter;
};

const DETAIL_TABLES = [
  "active_days",
  "counter_days",
  "error_days",
  "error_samples",
  "timing_days",
];

export async function eraseTelemetry(
  req: IncomingMessage,
  deps: EraseDeps,
): Promise<HttpResponse> {
  if (deps.ipRateLimit) {
    const ip = headerValue(req.headers, "x-real-ip") ?? "unknown";
    if (!deps.ipRateLimit.allow(ip)) {
      return { status: 429 };
    }
  }
  const parsed = await readJson(req);
  if (!parsed.ok) return parsed.response;
  const payload = parsed.value;
  if (!validateEraseRequest(payload)) return INVALID_PAYLOAD;
  const { install_id } = payload;
  if (!deps.rateLimit.allow(install_id)) {
    return { status: 429 };
  }

  await withTransaction(deps.pool, install_id, async (client) => {
    await client.query(
      `
        INSERT INTO erased_installs (install_id, erased_at) VALUES ($1, $2)
        ON CONFLICT (install_id) DO UPDATE SET erased_at = excluded.erased_at
      `,
      [install_id, new Date().toISOString()],
    );
    for (const table of DETAIL_TABLES) {
      await client.query(`DELETE FROM ${table} WHERE install_id = $1`, [
        install_id,
      ]);
    }
  });
  return { status: 204 };
}
