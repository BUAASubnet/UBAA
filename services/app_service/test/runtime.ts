import type { Server } from "node:http";
import type { AddressInfo } from "node:net";
import type { BootstrapContent } from "../src/bootstrap";
import { createPool } from "../src/database";
import { BootstrapCache, RateLimit } from "../src/environment";
import { migrateSchema } from "../src/migrations";
import { type AppServerDeps, createAppServer } from "../src/server";

export const pool = createPool(process.env.TEST_DATABASE_URL!);
export const USER_KEY_SECRET = "synthetic-app-service-test";
export const bootstrapCache = new BootstrapCache();
export const contentState: BootstrapContent = {
  channels: null,
  announcements: null,
};

export const defaultLimits = {
  telemetry: new RateLimit(5),
  erase: new RateLimit(3),
  bootstrap: new RateLimit(600),
};

let sharedServer: Server | null = null;
let sharedUrl: string | null = null;

async function listen(server: Server): Promise<string> {
  await new Promise<void>((resolve) => {
    server.listen(0, "127.0.0.1", resolve);
  });
  const { port } = server.address() as AddressInfo;
  return `http://127.0.0.1:${port}`;
}

export async function closeServer(server: Server): Promise<void> {
  server.closeAllConnections();
  await new Promise<void>((resolve, reject) => {
    server.close((error) => (error ? reject(error) : resolve()));
  });
}

export async function getServerUrl(): Promise<string> {
  if (sharedUrl) return sharedUrl;
  sharedServer = createAppServer({
    pool,
    userKeySecret: USER_KEY_SECRET,
    loadContent: async () => contentState,
    limits: defaultLimits,
    bootstrapCache,
  });
  sharedUrl = await listen(sharedServer);
  return sharedUrl;
}

export async function startServer(
  overrides: Partial<AppServerDeps> = {},
): Promise<{ url: string; close: () => Promise<void> }> {
  const server = createAppServer({
    pool,
    userKeySecret: USER_KEY_SECRET,
    loadContent: async () => contentState,
    limits: {
      telemetry: new RateLimit(5),
      erase: new RateLimit(3),
      bootstrap: new RateLimit(600),
    },
    bootstrapCache: new BootstrapCache(),
    ...overrides,
  });
  const url = await listen(server);
  return { url, close: () => closeServer(server) };
}

export async function closeRuntime(): Promise<void> {
  if (sharedServer) {
    await closeServer(sharedServer);
    sharedServer = null;
    sharedUrl = null;
  }
  await pool.end();
}

export async function migrate(): Promise<void> {
  await pool.query("DROP SCHEMA public CASCADE; CREATE SCHEMA public");
  await migrateSchema(pool, new URL("../migrations/", import.meta.url));
  await pool.query(
    "CREATE FUNCTION synthetic_failure() RETURNS trigger LANGUAGE plpgsql AS $$ BEGIN RAISE EXCEPTION '合成数据库故障'; END $$",
  );
}
