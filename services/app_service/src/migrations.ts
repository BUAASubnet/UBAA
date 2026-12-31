import { readFile } from "node:fs/promises";
import type pg from "pg";
import { withTransaction } from "./database";

export async function migrateSchema(
  pool: pg.Pool,
  directory: URL,
): Promise<void> {
  await pool.query(
    "CREATE TABLE IF NOT EXISTS schema_versions (name TEXT PRIMARY KEY)",
  );
  for (const name of [
    "0001_initial.sql",
    "0002_minute_counts.sql",
    "0003_error_samples.sql",
    "0004_telemetry_refinements.sql",
    "0005_telemetry_improvements.sql",
  ]) {
    const existing = await pool.query(
      "SELECT name FROM schema_versions WHERE name = $1",
      [name],
    );
    if (existing.rows.length > 0) continue;
    const sql = await readFile(new URL(name, directory), "utf8");
    await withTransaction(pool, undefined, async (client) => {
      await client.query(sql);
      await client.query("INSERT INTO schema_versions VALUES ($1)", [name]);
    });
  }
}
