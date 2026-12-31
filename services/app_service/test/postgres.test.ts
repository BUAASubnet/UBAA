import { readFile } from "node:fs/promises";
import { afterAll, beforeAll, expect, it } from "vitest";
import { createPool, withTransaction } from "../src/database";
import { migrateSchema } from "../src/migrations";

const pool = createPool(process.env.TEST_DATABASE_URL!);

beforeAll(async () => {
  await pool.query(
    "CREATE TABLE IF NOT EXISTS transaction_probe (id TEXT PRIMARY KEY)",
  );
  await pool.query("DELETE FROM transaction_probe");
});

afterAll(() => pool.end());

it("批次后半段失败时 PostgreSQL 回滚前半段写入", async () => {
  await expect(
    withTransaction(pool, undefined, async (client) => {
      await client.query("INSERT INTO transaction_probe VALUES ($1)", ["same"]);
      await client.query("INSERT INTO transaction_probe VALUES ($1)", ["same"]);
    }),
  ).rejects.toThrow();
  const result = await pool.query<{ n: number }>(
    "SELECT COUNT(*)::int AS n FROM transaction_probe",
  );
  expect(result.rows[0]?.n).toBe(0);
});

it("从固定 v1 记录迁移并保留已有任务日期", async () => {
  const sample = await readFile(
    new URL("../../../fixtures/app_service/postgres-v1.sql", import.meta.url),
    "utf8",
  );
  await pool.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public");
  await pool.query(sample);
  await migrateSchema(pool, new URL("../migrations/", import.meta.url));

  const jobState = await pool.query<{ last_success_day: string }>(
    "SELECT last_success_day FROM job_state WHERE job = $1",
    ["synthetic_daily"],
  );
  expect(jobState.rows[0]?.last_success_day).toBe("2026-01-01");
  const versions = await pool.query<{ name: string }>(
    "SELECT name FROM schema_versions ORDER BY name",
  );
  expect(versions.rows.map(({ name }) => name)).toEqual([
    "0001_initial.sql",
    "0002_minute_counts.sql",
    "0003_error_samples.sql",
    "0004_telemetry_refinements.sql",
    "0005_telemetry_improvements.sql",
  ]);
  const tables = await pool.query(
    "SELECT to_regclass('minute_counts')::text AS minute_counts, to_regclass('error_samples')::text AS error_samples, to_regclass('minute_counts_event_time')::text AS minute_counts_event_time, to_regclass('counter_days_day_event_feature')::text AS counter_days_day_event_feature, to_regclass('error_days_day_event_feature_code')::text AS error_days_day_event_feature_code, to_regclass('timing_days_day_metric_feature')::text AS timing_days_day_metric_feature, to_regclass('active_days_day_platform_channel_version')::text AS active_days_day_platform_channel_version",
  );
  expect(tables.rows[0]).toEqual({
    minute_counts: "minute_counts",
    error_samples: "error_samples",
    minute_counts_event_time: "minute_counts_event_time",
    counter_days_day_event_feature: "counter_days_day_event_feature",
    error_days_day_event_feature_code: "error_days_day_event_feature_code",
    timing_days_day_metric_feature: "timing_days_day_metric_feature",
    active_days_day_platform_channel_version:
      "active_days_day_platform_channel_version",
  });
  const sampleColumns = await pool.query<{ column_name: string }>(
    `SELECT column_name FROM information_schema.columns
     WHERE table_schema = 'public' AND table_name = 'error_samples'
       AND column_name = ANY($1)
     ORDER BY column_name`,
    [
      [
        "channel",
        "error_kind",
        "platform",
        "retryable",
        "sample_count",
        "updated_at",
      ],
    ],
  );
  expect(sampleColumns.rows.map(({ column_name }) => column_name)).toEqual([
    "channel",
    "error_kind",
    "platform",
    "retryable",
    "sample_count",
    "updated_at",
  ]);
});
