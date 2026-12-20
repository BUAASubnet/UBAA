import pg from "pg";

// 汇总计数使用 JavaScript 安全整数；写入计数由 API Schema 限制。
pg.types.setTypeParser(20, (value) => {
  const number = Number(value);
  if (!Number.isSafeInteger(number)) {
    throw new Error("统计计数超出安全整数范围");
  }
  return number;
});

export function createPool(connectionString: string): pg.Pool {
  if (!connectionString) throw new Error("缺少 PostgreSQL 连接配置");
  return new pg.Pool({ connectionString, max: 8 });
}

export async function withTransaction<T>(
  pool: pg.Pool,
  installId: string | undefined,
  fn: (client: pg.PoolClient) => Promise<T>,
): Promise<T> {
  const client = await pool.connect();
  try {
    await client.query("BEGIN");
    // 同一安装的删除和上报串行，避免 MVCC 快照跨过删除墓碑。
    if (installId) {
      await client.query(
        "SELECT pg_advisory_xact_lock(hashtextextended($1, 0))",
        [installId],
      );
    }
    const result = await fn(client);
    await client.query("COMMIT");
    return result;
  } catch (error) {
    try {
      await client.query("ROLLBACK");
    } catch {
      // 避免断连时的回滚错误掩盖原始数据库错误。
    }
    throw error;
  } finally {
    client.release();
  }
}
