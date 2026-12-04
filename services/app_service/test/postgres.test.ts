import { readFile } from "node:fs/promises";
import { afterAll, beforeAll, expect, it } from "vitest";
import { Database } from "../src/database";
import { migrateSchema } from "../src/migrations";

const db = new Database(process.env.TEST_DATABASE_URL!);
beforeAll(async () => {
  await db
    .prepare(
      "CREATE TABLE IF NOT EXISTS transaction_probe (id TEXT PRIMARY KEY)",
    )
    .run();
  await db.prepare("DELETE FROM transaction_probe").run();
});
afterAll(() => db.close());
it("批次后半段失败时 PostgreSQL 回滚前半段写入", async () => {
  await expect(
    db.batch([
      db.prepare("INSERT INTO transaction_probe VALUES ($1)").bind("same"),
      db.prepare("INSERT INTO transaction_probe VALUES ($1)").bind("same"),
    ]),
  ).rejects.toThrow();
  expect(
    await db
      .prepare("SELECT COUNT(*)::int AS n FROM transaction_probe")
      .first("n"),
  ).toBe(0);
});

it("从固定 v1 记录迁移并保留已有任务日期", async () => {
  const sample = await readFile(
    new URL("../../../fixtures/app_service/postgres-v1.sql", import.meta.url),
    "utf8",
  );
  await db.prepare("DROP SCHEMA public CASCADE; CREATE SCHEMA public").run();
  await db.prepare(sample).run();
  await migrateSchema(db, new URL("../migrations/", import.meta.url));

  expect(
    await db
      .prepare("SELECT last_success_day FROM job_state WHERE job = $1")
      .bind("synthetic_daily")
      .first("last_success_day"),
  ).toBe("2026-01-01");
  const { results } = await db
    .prepare("SELECT name FROM schema_versions ORDER BY name")
    .all<{ name: string }>();
  expect(results.map(({ name }) => name)).toEqual([
    "0001_initial.sql",
    "0002_minute_counts.sql",
    "0003_error_samples.sql",
  ]);
  expect(
    await db
      .prepare(
        "SELECT to_regclass('minute_counts')::text AS minute_counts, to_regclass('error_samples')::text AS error_samples",
      )
      .first(),
  ).toEqual({
    minute_counts: "minute_counts",
    error_samples: "error_samples",
  });
});
