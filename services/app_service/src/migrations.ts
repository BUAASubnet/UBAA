import { readFile } from "node:fs/promises";
import type { Database } from "./database";

export async function migrateSchema(db: Database, directory: URL) {
  await db
    .prepare(
      "CREATE TABLE IF NOT EXISTS schema_versions (name TEXT PRIMARY KEY)",
    )
    .run();
  for (const name of [
    "0001_initial.sql",
    "0002_minute_counts.sql",
    "0003_error_samples.sql",
  ]) {
    if (
      await db
        .prepare("SELECT name FROM schema_versions WHERE name = $1")
        .bind(name)
        .first()
    )
      continue;
    const sql = await readFile(new URL(name, directory), "utf8");
    await db.batch([
      db.prepare(sql),
      db.prepare("INSERT INTO schema_versions VALUES ($1)").bind(name),
    ]);
  }
}
