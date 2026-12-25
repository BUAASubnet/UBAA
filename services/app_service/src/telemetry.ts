import type { IncomingMessage } from "node:http";
import type pg from "pg";
import { campusDay, shiftDay } from "./campus_time";
import { withTransaction } from "./database";
import type { RateLimiter } from "./environment";
import {
  headerValue,
  type HttpResponse,
  INVALID_PAYLOAD,
  readJson,
} from "./request";
import { validateTelemetryRequest, type TelemetryDay } from "./schema";

export type TelemetryDeps = {
  pool: pg.Pool;
  userKeySecret: string;
  rateLimit: RateLimiter;
  ipRateLimit?: RateLimiter;
};

const CHECK_TOMBSTONE =
  "SELECT EXISTS (SELECT 1 FROM erased_installs WHERE install_id = $1) AS erased";

function acceptedBatch(offset: number) {
  return `NOT EXISTS (SELECT 1 FROM erased_installs WHERE install_id = $${offset + 1})
    AND EXISTS (SELECT 1 FROM batches WHERE batch_id = $${offset + 2} AND nonce = $${offset + 3})`;
}

const INSTALL_ERASED: HttpResponse = {
  status: 410,
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify("install_erased"),
};

function detailUpsertSql(
  table: string,
  key: string[],
  columns: string[],
  update: string,
): string {
  const names = [...key, ...columns];
  return `
    INSERT INTO ${table} (${names.join(", ")})
    SELECT ${names.map((_, index) => `$${index + 1}`).join(", ")}
    WHERE ${acceptedBatch(names.length)}
    ON CONFLICT (${key.join(", ")}) DO UPDATE SET ${update.replaceAll("= count", `= ${table}.count`).replaceAll("= surface_mask", `= ${table}.surface_mask`)}
  `;
}

const KEYED_BY_VERSION = ["day", "install_id", "app_version"];
const EVENT_DIMENSIONS = ["event", "feature", "route"];
const UPDATE_COUNT = "count = count + excluded.count";
const COUNT_COLUMNS = ["platform", "channel", "count"];

const UPSERTS = {
  active: detailUpsertSql(
    "active_days",
    ["day", "install_id", "user_key", "app_version"],
    ["platform", "channel", "cohort_type", "cohort_year", "surface_mask"],
    "surface_mask = surface_mask | excluded.surface_mask",
  ),
  counter: detailUpsertSql(
    "counter_days",
    [...KEYED_BY_VERSION, ...EVENT_DIMENSIONS, "result"],
    COUNT_COLUMNS,
    UPDATE_COUNT,
  ),
  error: detailUpsertSql(
    "error_days",
    [
      ...KEYED_BY_VERSION,
      ...EVENT_DIMENSIONS,
      "error_code",
      "error_kind",
      "retryable",
      "source",
    ],
    COUNT_COLUMNS,
    UPDATE_COUNT,
  ),
  sample: detailUpsertSql(
    "error_samples",
    [...KEYED_BY_VERSION, ...EVENT_DIMENSIONS, "error_code", "source"],
    ["diagnostic"],
    "diagnostic = excluded.diagnostic",
  ),
  timing: detailUpsertSql(
    "timing_days",
    [...KEYED_BY_VERSION, "metric", "feature", "route", "bucket"],
    COUNT_COLUMNS,
    UPDATE_COUNT,
  ),
  // 每个日期版本组合只占一条语句，分钟数组作为一个 JSON 参数传入。
  minute: `
    INSERT INTO minute_counts (minute_at, event, feature, result, platform, channel, count)
    SELECT $1::text || 'T' || lpad(((value->>'minute')::int / 60)::text, 2, '0') || ':' || lpad(((value->>'minute')::int % 60)::text, 2, '0'),
           value->>'event', value->>'feature', value->>'result',
           $2, $3, (value->>'count')::int
    FROM jsonb_array_elements($4::jsonb)
    WHERE ${acceptedBatch(4)}
    ON CONFLICT (minute_at, event, feature, result, platform, channel)
    DO UPDATE SET count = minute_counts.count + excluded.count
  `,
};

async function userKeys(days: TelemetryDay[], secret: string) {
  const keys = new Set(
    days.flatMap(({ users }) => users.map(({ key }) => key)),
  );
  const mapped = new Map<string, string>();
  if (keys.size === 0) return mapped;
  const encoder = new TextEncoder();
  const hmac = await crypto.subtle.importKey(
    "raw",
    encoder.encode(secret),
    { name: "HMAC", hash: "SHA-256" },
    false,
    ["sign"],
  );
  for (const key of keys) {
    const digest = await crypto.subtle.sign("HMAC", hmac, encoder.encode(key));
    mapped.set(
      key,
      Array.from(new Uint8Array(digest), (byte) =>
        byte.toString(16).padStart(2, "0"),
      ).join(""),
    );
  }
  return mapped;
}

export async function reportTelemetry(
  req: IncomingMessage,
  deps: TelemetryDeps,
): Promise<HttpResponse> {
  if (deps.ipRateLimit) {
    const ip = headerValue(req.headers, "x-real-ip") ?? "unknown";
    if (!deps.ipRateLimit.allow(ip)) {
      return { status: 429 };
    }
  }
  const now = new Date();
  const today = campusDay(now);
  const parsed = await readJson(req);
  if (!parsed.ok) return parsed.response;
  const payload = parsed.value;
  if (!validateTelemetryRequest(payload, Number(today.slice(0, 4)))) {
    return INVALID_PAYLOAD;
  }

  const { install_id, batch_id, platform, channel } = payload;
  if (!deps.rateLimit.allow(install_id)) {
    return { status: 429 };
  }

  const tombstone = await deps.pool.query<{ erased: boolean }>(
    CHECK_TOMBSTONE,
    [install_id],
  );
  if (tombstone.rows[0]?.erased) return INSTALL_ERASED;

  const firstDay = shiftDay(today, -7);
  const lastDay = shiftDay(today, 1);
  const days = payload.days.filter(
    ({ day }) => firstDay <= day && day <= lastDay,
  );
  const keys = await userKeys(days, deps.userKeySecret);
  const nonce = crypto.randomUUID();
  const gate = [install_id, batch_id, nonce];
  const queries: [string, unknown[]][] = [
    [
      `
        INSERT INTO batches (batch_id, nonce, received_at)
        SELECT $1, $2, $3 WHERE NOT EXISTS (SELECT 1 FROM erased_installs WHERE install_id = $4)
        ON CONFLICT (batch_id) DO NOTHING
      `,
      [batch_id, nonce, now.toISOString(), install_id],
    ],
  ];

  for (const {
    day,
    app_version,
    surfaces,
    users,
    counters,
    errors,
    timings,
    minutes,
  } of days) {
    const surfaceMask =
      (surfaces.includes("gui") ? 1 : 0) |
      (surfaces.includes("command") ? 2 : 0);
    const dimensions = [day, install_id, app_version];
    const hasDailyCounts = counters.length || errors.length || timings.length;
    // 纯分钟续批没有新的按天活跃记录。
    if (users.length === 0 && (!minutes?.length || hasDailyCounts)) {
      queries.push([
        UPSERTS.active,
        [
          day,
          install_id,
          "",
          app_version,
          platform,
          channel,
          "",
          "",
          surfaceMask,
          ...gate,
        ],
      ]);
    } else {
      for (const { key, cohort_type, cohort_year } of users) {
        const userKey = keys.get(key);
        if (userKey === undefined) throw new Error("缺少用户标识转换结果");
        queries.push([
          UPSERTS.active,
          [
            day,
            install_id,
            userKey,
            app_version,
            platform,
            channel,
            cohort_type,
            cohort_year ?? "",
            surfaceMask,
            ...gate,
          ],
        ]);
      }
    }
    for (const { event, feature, route, result, count } of counters) {
      queries.push([
        UPSERTS.counter,
        [
          ...dimensions,
          event,
          feature,
          route,
          result,
          platform,
          channel,
          count,
          ...gate,
        ],
      ]);
    }
    for (const {
      event,
      feature,
      route,
      error_code,
      error_kind,
      retryable,
      source,
      diagnostic,
      count,
    } of errors) {
      if (diagnostic) {
        queries.push([
          UPSERTS.sample,
          [
            ...dimensions,
            event,
            feature,
            route,
            error_code,
            source ?? "",
            JSON.stringify(diagnostic),
            ...gate,
          ],
        ]);
      }
      queries.push([
        UPSERTS.error,
        [
          ...dimensions,
          event,
          feature,
          route,
          error_code,
          error_kind,
          Number(retryable),
          source ?? "",
          platform,
          channel,
          count,
          ...gate,
        ],
      ]);
    }
    for (const { metric, feature, route, bucket, count } of timings) {
      queries.push([
        UPSERTS.timing,
        [
          ...dimensions,
          metric,
          feature,
          route,
          bucket,
          platform,
          channel,
          count,
          ...gate,
        ],
      ]);
    }
    if (minutes?.length) {
      queries.push([
        UPSERTS.minute,
        [day, platform, channel, JSON.stringify(minutes), ...gate],
      ]);
    }
  }

  // 事务内读出拒收结果，覆盖预查后到达的删除。
  const erased = await withTransaction(
    deps.pool,
    install_id,
    async (client) => {
      for (const [sql, values] of queries) {
        await client.query(sql, values);
      }
      const check = await client.query<{ erased: boolean }>(CHECK_TOMBSTONE, [
        install_id,
      ]);
      return Boolean(check.rows[0]?.erased);
    },
  );
  if (erased) return INSTALL_ERASED;
  return { status: 204 };
}
