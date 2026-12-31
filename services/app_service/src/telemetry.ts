import type { IncomingMessage } from "node:http";
import type pg from "pg";
import { campusDay, shiftDay } from "./campus_time";
import { withTransaction } from "./database";
import type { RateLimiter } from "./environment";
import {
  clientIp,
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

const ERROR_DAYS_SOURCE_PATTERN =
  /^(?:package:ubaa_[a-z_]+\/[A-Za-z0-9_/]+\.dart:\d+|(?:crates\/ubaa_[a-z_]+|tools\/[a-z_]+)\/src\/[A-Za-z0-9_/]+\.rs:\d+)$/;

function normalizeErrorSource(
  source: string | undefined,
  diagnostic: { source: string } | undefined,
): string {
  if (source) return source;
  const candidate = diagnostic?.source;
  if (
    candidate &&
    candidate.length <= 128 &&
    ERROR_DAYS_SOURCE_PATTERN.test(candidate)
  ) {
    return candidate;
  }
  return "";
}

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

const ACTIVE_GROUP = "day = $1 AND install_id = $2 AND app_version = $3";

function countUpsert(table: string, dimensions: string) {
  return `
    INSERT INTO ${table} (day, install_id, app_version, platform, channel, ${dimensions}, count)
    SELECT $1, $2, $3, $4, $5, ${dimensions}, count
    FROM jsonb_populate_recordset(NULL::${table}, $6::jsonb)
    WHERE ${acceptedBatch(6)}
    ON CONFLICT (day, install_id, app_version, ${dimensions})
    DO UPDATE SET count = ${table}.count + excluded.count
  `;
}

const UPSERTS = {
  active: `
    INSERT INTO active_days (day, install_id, app_version, surface_mask, platform, channel,
                             user_key, cohort_type, cohort_year)
    SELECT $1, $2, $3, $4::int | COALESCE((
      SELECT surface_mask FROM active_days WHERE ${ACTIVE_GROUP} AND user_key = ''
    ), 0), $5, $6, $7, $8, $9
    WHERE ${acceptedBatch(9)}
      AND ($7::text <> '' OR NOT EXISTS (
        SELECT 1 FROM active_days WHERE ${ACTIVE_GROUP} AND user_key <> ''
      ))
    ON CONFLICT (day, install_id, user_key, app_version) DO UPDATE SET
      surface_mask = active_days.surface_mask | excluded.surface_mask,
      platform = COALESCE(NULLIF(active_days.platform, ''), excluded.platform),
      channel = COALESCE(NULLIF(active_days.channel, ''), excluded.channel),
      cohort_type = CASE WHEN active_days.cohort_type IN ('', 'unknown')
                          AND excluded.cohort_type NOT IN ('', 'unknown')
                         THEN excluded.cohort_type ELSE active_days.cohort_type END,
      cohort_year = CASE WHEN active_days.cohort_year IN ('', 'unknown')
                          AND excluded.cohort_year NOT IN ('', 'unknown')
                         THEN excluded.cohort_year ELSE active_days.cohort_year END
  `,
  updateNamed: `
    UPDATE active_days SET surface_mask = surface_mask | $4,
      platform = COALESCE(NULLIF(platform, ''), $5),
      channel = COALESCE(NULLIF(channel, ''), $6)
    WHERE ${ACTIVE_GROUP} AND user_key <> '' AND ${acceptedBatch(6)}
  `,
  deleteAnonymous: `
    DELETE FROM active_days WHERE ${ACTIVE_GROUP} AND user_key = '' AND ${acceptedBatch(3)}
  `,
  counter: countUpsert("counter_days", "event, feature, route, result"),
  error: countUpsert(
    "error_days",
    "event, feature, route, error_code, error_kind, retryable, source",
  ),
  timing: countUpsert("timing_days", "metric, feature, route, bucket"),
  sample: `
    INSERT INTO error_samples (day, install_id, app_version, platform, channel,
      event, feature, route, error_code, source, diagnostic, error_kind, retryable, sample_count, updated_at)
    SELECT $1, $2, $3, $4, $5, event, feature, route, error_code, source,
           diagnostic, error_kind, retryable, sample_count, $7
    FROM jsonb_populate_recordset(NULL::error_samples, $6::jsonb)
    WHERE ${acceptedBatch(7)}
    ON CONFLICT (day, install_id, app_version, event, feature, route, error_code, source)
    DO UPDATE SET
      diagnostic = CASE WHEN excluded.updated_at >= error_samples.updated_at
                        THEN excluded.diagnostic ELSE error_samples.diagnostic END,
      platform = CASE WHEN excluded.updated_at >= error_samples.updated_at
                      THEN excluded.platform ELSE error_samples.platform END,
      channel = CASE WHEN excluded.updated_at >= error_samples.updated_at
                     THEN excluded.channel ELSE error_samples.channel END,
      error_kind = CASE WHEN excluded.updated_at >= error_samples.updated_at
                        THEN excluded.error_kind ELSE error_samples.error_kind END,
      retryable = CASE WHEN excluded.updated_at >= error_samples.updated_at
                       THEN excluded.retryable ELSE error_samples.retryable END,
      sample_count = error_samples.sample_count + excluded.sample_count,
      updated_at = CASE WHEN excluded.updated_at >= error_samples.updated_at
                        THEN excluded.updated_at ELSE error_samples.updated_at END
  `,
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
    if (!deps.ipRateLimit.allow(clientIp(req))) {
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
  const receivedAt = now.toISOString();
  const nonce = crypto.randomUUID();
  const gate = [install_id, batch_id, nonce];
  const queries: [string, unknown[]][] = [
    [
      `
        INSERT INTO batches (batch_id, nonce, received_at)
        SELECT $1, $2, $3 WHERE NOT EXISTS (SELECT 1 FROM erased_installs WHERE install_id = $4)
        ON CONFLICT (batch_id) DO NOTHING
      `,
      [batch_id, nonce, receivedAt, install_id],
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
    const active = [...dimensions, surfaceMask, platform, channel];
    if (users.length) {
      for (const { key, cohort_type, cohort_year } of users) {
        const userKey = keys.get(key);
        if (userKey === undefined) throw new Error("缺少用户标识转换结果");
        queries.push([
          UPSERTS.active,
          [...active, userKey, cohort_type, cohort_year ?? "", ...gate],
        ]);
      }
      queries.push([UPSERTS.deleteAnonymous, [...dimensions, ...gate]]);
    } else if (!minutes?.length || hasDailyCounts) {
      // 纯分钟续批不改变活跃记录。日计数优先归入已有账号。
      queries.push(
        [UPSERTS.updateNamed, [...active, ...gate]],
        [UPSERTS.active, [...active, "", "", "", ...gate]],
      );
    }

    const detail = [...dimensions, platform, channel];
    if (counters.length) {
      queries.push([
        UPSERTS.counter,
        [...detail, JSON.stringify(counters), ...gate],
      ]);
    }
    if (errors.length) {
      const normalized = errors.map(({ source, retryable, ...error }) => ({
        ...error,
        source: normalizeErrorSource(source, error.diagnostic),
        retryable: Number(retryable),
      }));
      // 同批归一化后若产生相同 error_days 主键，先合并计数避免 ON CONFLICT 同行二次更新。
      const mergedErrors = new Map<string, (typeof normalized)[number]>();
      for (const error of normalized) {
        const key = `${error.event}/${error.feature}/${error.route}/${error.error_code}/${error.error_kind}/${error.retryable}/${error.source}`;
        const existing = mergedErrors.get(key);
        if (existing) {
          existing.count += error.count;
        } else {
          mergedErrors.set(key, { ...error });
        }
      }
      queries.push([
        UPSERTS.error,
        [...detail, JSON.stringify([...mergedErrors.values()]), ...gate],
      ]);

      // 样本键不含分类和重试标记。同批相同来源只写一次，保留最后的诊断。
      const samples = new Map<
        string,
        (typeof normalized)[number] & { sample_count: number }
      >();
      for (const error of normalized) {
        if (!error.diagnostic) continue;
        const source = error.source;
        const key = `${error.event}/${error.feature}/${error.route}/${error.error_code}/${source}`;
        samples.set(key, {
          ...error,
          source,
          sample_count: (samples.get(key)?.sample_count ?? 0) + error.count,
        });
      }
      if (samples.size) {
        queries.push([
          UPSERTS.sample,
          [
            ...detail,
            JSON.stringify([...samples.values()]),
            receivedAt,
            ...gate,
          ],
        ]);
      }
    }
    if (timings.length) {
      queries.push([
        UPSERTS.timing,
        [...detail, JSON.stringify(timings), ...gate],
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
