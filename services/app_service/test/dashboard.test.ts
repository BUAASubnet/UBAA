import { execFileSync } from "node:child_process";
import type { PoolClient } from "pg";
import { afterAll, beforeAll, expect, it } from "vitest";
import { migrate, pool } from "./runtime";

interface DashboardVar {
  name: string;
  type: string;
  query?: string;
  definition?: string;
  allValue?: string;
}

interface PanelTarget {
  refId: string;
  rawSql: string;
  datasource: { uid: string };
}

interface Panel {
  title: string;
  type: string;
  panels?: Panel[];
  targets?: PanelTarget[];
}

interface Dashboard {
  uid: string;
  templating: { list: DashboardVar[] };
  panels: Panel[];
}

const publicDashboard: Dashboard = JSON.parse(
  execFileSync("python3", ["../../scripts/release/app_service_dashboard.py"], {
    encoding: "utf8",
  }),
);
const diagnosticsDashboard: Dashboard = JSON.parse(
  execFileSync(
    "python3",
    ["../../scripts/release/app_service_dashboard.py", "--maintenance"],
    { encoding: "utf8" },
  ),
);

function flattenPanels(dash: Dashboard): Panel[] {
  return dash.panels.flatMap((panel) => [panel, ...(panel.panels ?? [])]);
}

function listSqlEntries(dash: Dashboard): { label: string; rawSql: string }[] {
  const entries: { label: string; rawSql: string }[] = [];
  for (const panel of flattenPanels(dash)) {
    for (const target of panel.targets ?? []) {
      entries.push({ label: `面板:${panel.title}`, rawSql: target.rawSql });
    }
  }
  for (const variable of dash.templating.list) {
    if (variable.type === "query" && variable.query) {
      entries.push({
        label: `变量:${variable.name}`,
        rawSql: variable.query,
      });
    }
  }
  return entries;
}

const publicPanels = flattenPanels(publicDashboard);
const diagnosticsPanels = flattenPanels(diagnosticsDashboard);
const publicSqlEntries = listSqlEntries(publicDashboard);
const diagnosticsSqlEntries = listSqlEntries(diagnosticsDashboard);

const DEFAULT_START = Date.parse("2026-11-01T00:00:00+08:00");
const DEFAULT_END = Date.parse("2026-11-14T23:59:59+08:00");

const EXPANSION_MODES = {
  all: {
    "${platform:sqlstring}": "'__all'",
    "${channel:sqlstring}": "'__all'",
    "${app_version:sqlstring}": "'__all'",
    "${feature:sqlstring}": "'__all'",
    "${event:sqlstring}": "'__all'",
    "${route:sqlstring}": "'__all'",
    "${error_kind:sqlstring}": "'__all'",
    "${error_code:sqlstring}": "'__all'",
  },
  single: {
    "${platform:sqlstring}": "'android'",
    "${channel:sqlstring}": "'github'",
    "${app_version:sqlstring}": "'2.0.0+2008'",
    "${feature:sqlstring}": "'repair'",
    "${event:sqlstring}": "'ui_error_shown'",
    "${route:sqlstring}": "'webvpn'",
    "${error_kind:sqlstring}": "'upstream'",
    "${error_code:sqlstring}": "'business_rejected'",
  },
  multi: {
    "${platform:sqlstring}": "'android','ios'",
    "${channel:sqlstring}": "'github','app_store'",
    "${app_version:sqlstring}": "'2.0.0+2008','2.0.0-beta.1+2007'",
    "${feature:sqlstring}": "'repair','cgyy'",
    "${event:sqlstring}": "'feature_failed','ui_error_shown'",
    "${route:sqlstring}": "'direct','webvpn'",
    "${error_kind:sqlstring}": "'upstream','network'",
    "${error_code:sqlstring}": "'business_rejected','timeout'",
  },
} as const;

type ExpansionMode = keyof typeof EXPANSION_MODES;

function expandSql(
  rawSql: string,
  mode: ExpansionMode,
  startMs = DEFAULT_START,
  endMs = DEFAULT_END,
  overrides: Record<string, string> = {},
): string {
  const vars: Record<string, string> = {
    "$__unixEpochFrom()": String(Math.floor(startMs / 1000)),
    "$__unixEpochTo()": String(Math.floor(endMs / 1000)),
    ...EXPANSION_MODES[mode],
    ...overrides,
  };
  const sql = Object.entries(vars).reduce(
    (acc, [key, value]) => acc.replaceAll(key, value),
    rawSql,
  );
  expect(sql).not.toMatch(/\$\{[^}]+\}|\$__unixEpoch/);
  return sql;
}

function panelSql(
  panels: Panel[],
  title: string,
  mode: ExpansionMode = "all",
  startMs = DEFAULT_START,
  endMs = DEFAULT_END,
  overrides: Record<string, string> = {},
): string {
  const panel = panels.find((item) => item.title === title);
  expect(panel, `缺少面板: ${title}`).toBeDefined();
  return expandSql(panel!.targets![0].rawSql, mode, startMs, endMs, overrides);
}

function varSql(
  dash: Dashboard,
  name: string,
  startMs = DEFAULT_START,
  endMs = DEFAULT_END,
): string {
  const variable = dash.templating.list.find((item) => item.name === name);
  expect(variable?.query, `缺少查询变量: ${name}`).toBeTruthy();
  return expandSql(variable!.query!, "all", startMs, endMs);
}

async function withRole<T>(
  role: "ubaa_grafana" | "ubaa_diagnostics",
  fn: (client: PoolClient) => Promise<T>,
): Promise<T> {
  const client = await pool.connect();
  try {
    await client.query(`SET ROLE ${role}`);
    return await fn(client);
  } finally {
    await client.query("RESET ROLE");
    client.release();
  }
}

async function setupLeastPrivilegeRoles(): Promise<void> {
  await pool.query(`
    DO $$
    BEGIN
      IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ubaa_grafana') THEN
        CREATE ROLE ubaa_grafana NOLOGIN;
      END IF;
      IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'ubaa_diagnostics') THEN
        CREATE ROLE ubaa_diagnostics NOLOGIN;
      END IF;
    END $$;

    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM ubaa_grafana;
    GRANT USAGE ON SCHEMA public TO ubaa_grafana;
    GRANT SELECT ON active_days, counter_days, timing_days, error_days,
                    active_daily, active_monthly, counter_daily, error_daily, timing_daily,
                    minute_counts, batches, erased_installs, job_state
      TO ubaa_grafana;

    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM ubaa_diagnostics;
    GRANT USAGE ON SCHEMA public TO ubaa_diagnostics;
    GRANT SELECT ON active_days, counter_days, error_days, error_samples
      TO ubaa_diagnostics;
  `);
}

async function seedDashboardData(): Promise<void> {
  await pool.query(`
    INSERT INTO batches (batch_id, nonce, received_at) VALUES
      ('b1', 'n1', '2026-11-01T10:00:00Z'),
      ('b2', 'n2', '2026-11-02T10:00:00Z');
    INSERT INTO erased_installs (install_id, erased_at) VALUES
      ('erased-1', '2026-11-01T12:00:00Z');
    INSERT INTO job_state (job, last_success_day) VALUES
      ('aggregate', '2026-11-01');

    INSERT INTO active_days
      (day, install_id, user_key, app_version, platform, channel, cohort_type, cohort_year, surface_mask)
    VALUES
      ('2026-11-01', 'dev-01', 'u-01', '2.0.0+2010', 'android', 'github', 'undergrad', '2023', 1),
      ('2026-11-01', 'dev-02', 'u-02', '2.0.0+2010', 'ios', 'app_store', 'SY', '2024', 1),
      ('2026-11-01', 'dev-03', 'u-03', '2.0.0+2008', 'android', 'github', 'ZY', '2024', 1),
      ('2026-11-01', 'dev-04', 'u-04', '2.0.0+2008', 'ios', 'app_store', 'BY', '2022', 1),
      ('2026-11-01', 'dev-05', 'u-05', '2.0.0-beta.1+2007', 'ohos', 'app_gallery', 'ZB', '2023', 1),
      ('2026-11-01', 'dev-06', 'u-06', '2.0.0-beta.1+2007', 'android', 'github', 'ZC', '2024', 1),
      ('2026-11-01', 'dev-07', 'u-07', '1.10.0+1000', 'macos', 'github', 'ZF', '2023', 2),
      ('2026-11-01', 'dev-08', 'u-08', '1.10.0+1000', 'windows', 'github', 'LJ', '2024', 2),
      ('2026-11-01', 'dev-09', 'u-09', '1.9.0+900', 'linux', 'github', 'LB', '2023', 2),
      ('2026-11-01', 'dev-10', 'u-10', '1.9.0+900', 'android', 'github', 'LS', '2022', 1),
      ('2026-11-01', 'dev-11', '', '1.8.0+800', 'android', 'github', 'unknown', '', 1),
      ('2026-11-01', 'dev-12', 'u-12', '1.8.0+800', 'ios', 'app_store', 'unknown', '', 1),
      ('2026-11-01', 'dev-13', 'u-13', '1.7.0+700', 'android', 'github', 'undergrad', '2023', 1),
      ('2026-11-01', 'dev-14', 'u-14', '1.7.0+700', 'android', 'github', 'undergrad', '2023', 1),
      ('2026-11-01', 'dev-15', 'u-15', '1.6.0+600', 'android', 'github', 'undergrad', '2023', 1),
      ('2026-11-01', 'dev-16', 'u-16', '1.6.0+600', 'android', 'github', 'undergrad', '2023', 1),
      ('2026-11-02', 'dev-17', 'u-17', '1.5.0+500', 'android', 'github', 'undergrad', '2023', 1);

    INSERT INTO counter_days
      (day, install_id, app_version, event, feature, route, result, platform, channel, count)
    VALUES
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'app_started', 'app', 'none', 'success', 'android', 'github', 3),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'auth_succeeded', 'auth', 'direct', 'success', 'android', 'github', 2),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'auth_recovered', 'auth', 'direct', 'success', 'android', 'github', 2),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'auth_recovered', 'auth', 'webvpn', 'failure', 'android', 'github', 1),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'feature_opened', 'repair', 'none', 'success', 'android', 'github', 5),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'feature_loaded', 'repair', 'webvpn', 'success', 'android', 'github', 4),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'feature_loaded', 'course_hub', 'direct', 'partial', 'android', 'github', 3),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'route_fallback', 'schedule', 'webvpn', 'success', 'android', 'github', 3),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'route_fallback', 'schedule', 'webvpn', 'failure', 'android', 'github', 1),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'cache_read', 'agenda', 'none', 'success', 'android', 'github', 5),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'cache_read', 'agenda', 'none', 'partial', 'android', 'github', 2),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'route_resolved', 'repair', 'webvpn', 'success', 'android', 'github', 3),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'route_resolved', 'repair', 'direct', 'success', 'android', 'github', 1),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'route_resolved', 'repair', 'none', 'success', 'android', 'github', 4),
      ('2026-11-01', 'dev-02', '2.0.0+2008', 'write_completed', 'cgyy', 'webvpn', 'success', 'ios', 'app_store', 5),
      ('2026-11-01', 'dev-02', '2.0.0+2008', 'write_completed', 'cgyy', 'webvpn', 'failure', 'ios', 'app_store', 2),
      ('2026-11-01', 'dev-03', '2.0.0+2008', 'write_completed', 'repair', 'direct', 'success', 'android', 'github', 4),
      ('2026-11-01', 'dev-03', '2.0.0+2007', 'write_completed', 'cgyy', 'webvpn', 'failure', 'ios', 'app_store', 9);

    INSERT INTO timing_days
      (day, install_id, app_version, metric, feature, route, bucket, platform, channel, count)
    VALUES
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'cold_start', 'app', 'none', 'lt_500', 'android', 'github', 2),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'first_content', 'app', 'none', 'lt_1000', 'android', 'github', 3),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'auth', 'auth', 'direct', 'lt_2000', 'android', 'github', 2),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'write_commit', 'cgyy', 'webvpn', 'lt_1000', 'android', 'github', 2),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'assistant_turn', 'assistant', 'none', 'lt_2000', 'android', 'github', 4),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'feature_load', 'repair', 'webvpn', 'lt_500', 'android', 'github', 2),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'feature_load', 'repair', 'webvpn', 'lt_1000', 'android', 'github', 2),
      ('2026-11-01', 'dev-02', '2.0.0+2010', 'feature_load', 'repair', 'direct', 'ge_10000', 'ios', 'app_store', 1);

    INSERT INTO active_daily (day, dimension, value, users, devices) VALUES
      ('2026-11-01', 'all', '', 11, 16),
      ('2026-11-02', 'all', '', 1, 1);
    INSERT INTO active_monthly (month, dimension, value, users, devices) VALUES
      ('2026-11', 'all', '', 12, 17);
    INSERT INTO counter_daily (day, app_version, event, feature, route, result, count, devices) VALUES
      ('2026-11-01', '2.0.0+2010', 'feature_loaded', 'course_hub', 'direct', 'partial', 3, 1),
      ('2026-11-01', '2.0.0+2010', 'route_fallback', 'schedule', 'webvpn', 'success', 3, 1),
      ('2026-11-01', '2.0.0+2010', 'auth_recovered', 'auth', 'direct', 'success', 2, 1),
      ('2026-11-01', '2.0.0+2010', 'cache_read', 'agenda', 'none', 'partial', 2, 1);
    INSERT INTO error_daily
      (day, app_version, event, feature, route, error_code, error_kind, retryable, source, count, devices)
    VALUES
      ('2026-11-01', '2.0.0+2010', 'feature_failed', 'course_hub', 'direct', 'timeout', 'network', 1, '', 2, 1),
      ('2026-11-01', '2.0.0+2010', 'crash', 'app', 'none', 'StateError', 'internal', 0, '', 1, 1);
    INSERT INTO timing_daily (day, app_version, metric, feature, route, bucket, count, devices) VALUES
      ('2026-11-01', '2.0.0+2010', 'feature_load', 'repair', 'webvpn', 'lt_500', 2, 1),
      ('2026-11-01', '2.0.0+2010', 'write_commit', 'cgyy', 'webvpn', 'lt_1000', 2, 1),
      ('2026-11-01', '2.0.0+2010', 'assistant_turn', 'assistant', 'none', 'lt_2000', 4, 1);

    INSERT INTO error_days
      (day, install_id, app_version, event, feature, route, error_code, error_kind, retryable, source, platform, channel, count)
    VALUES
      ('2026-11-01', 'dev-01', '2.0.0+2008', 'feature_failed', 'cgyy', 'webvpn', 'business_rejected', 'upstream', 0, 'crates/ubaa_core/src/features/cgyy.rs:10', 'ios', 'app_store', 7),
      ('2026-11-01', 'dev-01', '2.0.0+2008', 'feature_failed', 'cgyy', 'webvpn', 'business_rejected', 'upstream', 1, 'crates/ubaa_core/src/features/cgyy.rs:10', 'ios', 'app_store', 2),
      ('2026-11-01', 'dev-02', '2.0.0+2008', 'feature_failed', 'cgyy', 'webvpn', 'business_rejected', 'upstream', 0, '', 'ios', 'app_store', 3),
      ('2026-11-01', 'dev-03', '2.0.0+2007', 'feature_failed', 'cgyy', 'webvpn', 'business_rejected', 'upstream', 0, '', 'ios', 'app_store', 20),
      ('2026-11-01', 'dev-04', '2.0.0+2008', 'feature_failed', 'cgyy', 'direct', 'business_rejected', 'upstream', 0, '', 'ios', 'app_store', 10),
      ('2026-11-01', 'dev-01', '2.0.0+2008', 'ui_error_shown', 'cgyy', 'webvpn', 'business_rejected', 'upstream', 0, 'crates/ubaa_core/src/features/cgyy.rs:10', 'ios', 'app_store', 7),
      ('2026-11-01', 'dev-01', '2.0.0+2008', 'feature_failed', 'repair', 'webvpn', 'timeout', 'network', 1, 'crates/ubaa_core/src/features/repair.rs:12', 'android', 'github', 4),
      ('2026-11-02', 'dev-02', '2.0.0+2008', 'feature_failed', 'repair', 'webvpn', 'timeout', 'network', 1, 'crates/ubaa_core/src/features/repair.rs:45', 'android', 'github', 3),
      ('2026-11-01', 'dev-01', '2.0.0+2010', 'crash', 'app', 'none', 'StateError', 'internal', 0, 'package:ubaa_app/src/ui/home.dart:88', 'android', 'github', 5),
      ('2026-11-02', 'dev-02', '2.0.0+2010', 'crash', 'app', 'none', 'StateError', 'internal', 0, 'package:ubaa_app/src/ui/home.dart:120', 'android', 'github', 1),
      ('2026-11-01', 'dev-03', '2.0.0-beta.1+2007', 'auth_failed', 'auth', 'direct', 'auth_denied', 'authentication', 0, '', 'ohos', 'app_gallery', 1);

    INSERT INTO error_samples
      (day, install_id, app_version, event, feature, route, error_code, source, diagnostic,
       platform, channel, error_kind, retryable, sample_count, updated_at)
    VALUES
      ('2026-11-01', 'dev-01', '2.0.0+2008', 'feature_failed', 'cgyy', 'webvpn', 'business_rejected',
       'crates/ubaa_core/src/features/cgyy.rs:10',
       '{"source":"crates/ubaa_core/src/features/cgyy.rs:10","stage":"response","reason":"business_rejected","status":200,"response_bytes":512,"response_kind":"json_object","upstream_code":42,"upstream_message":"报名失败，该课程人数已满","json_line":3,"json_column":14,"json_types":{"code":"number","msg":"string"}}',
       'ios', 'app_store', 'upstream', 0, 3, '2026-11-01T12:00:00Z'),
      ('2026-11-01', 'dev-02', '2.0.0+2008', 'feature_failed', 'cgyy', 'webvpn', 'business_rejected',
       'crates/ubaa_core/src/features/cgyy.rs:10',
       '{"source":"crates/ubaa_core/src/features/cgyy.rs:10","stage":"response","reason":"business_rejected","status":200,"response_bytes":512,"response_kind":"json_object","upstream_code":42,"upstream_message":"报名失败，该课程人数已满","json_line":3,"json_column":14,"json_types":{"code":"number","msg":"string"}}',
       'ios', 'app_store', 'upstream', 0, 2, '2026-11-01T13:30:00Z'),
      ('2026-11-02', 'dev-01', '2.0.0+2008', 'feature_failed', 'repair', 'webvpn', 'timeout',
       'crates/ubaa_core/src/features/repair.rs:12',
       '{"source":"crates/ubaa_core/src/features/repair.rs:12","stage":"request","reason":"request_timeout","status":504,"response_bytes":0,"response_kind":"text_or_binary"}',
       'android', 'github', 'network', 1, 4, '2026-11-02T08:15:00Z'),
      ('2026-11-02', 'dev-01', '2.0.0+2008', 'ui_error_shown', 'cgyy', 'webvpn', 'business_rejected',
       'crates/ubaa_core/src/features/cgyy.rs:10',
       '{"source":"crates/ubaa_core/src/features/cgyy.rs:10","stage":"ui","reason":"toast_shown"}',
       'android', 'github', 'upstream', 0, 6, '2026-11-02T09:00:00Z');

    INSERT INTO minute_counts
      (minute_at, event, feature, result, platform, channel, count)
    VALUES
      ('2026-11-01T09:00', 'feature_opened', 'repair', 'success', 'android', 'github', 3),
      ('2026-11-01T09:05', 'auth_started', 'auth', 'success', 'android', 'github', 2),
      ('2026-11-01T09:05', 'auth_succeeded', 'auth', 'success', 'android', 'github', 1),
      ('2026-11-01T09:05', 'auth_failed', 'auth', 'failure', 'android', 'github', 1);
  `);
}

beforeAll(async () => {
  await migrate();
  await setupLeastPrivilegeRoles();
  await seedDashboardData();
});

afterAll(async () => {
  await pool.query(`
    REVOKE ALL ON ALL TABLES IN SCHEMA public FROM ubaa_grafana, ubaa_diagnostics;
    REVOKE USAGE ON SCHEMA public FROM ubaa_grafana, ubaa_diagnostics;
    DROP ROLE IF EXISTS ubaa_grafana, ubaa_diagnostics;
  `);
});

it("ubaa_grafana 最小权限角色可执行公开看板全部查询且拒绝 error_samples", async () => {
  await withRole("ubaa_grafana", async (client) => {
    for (const entry of publicSqlEntries) {
      for (const mode of ["all", "single", "multi"] as const) {
        await expect(
          client.query(expandSql(entry.rawSql, mode)),
          `${entry.label} (${mode})`,
        ).resolves.toBeDefined();
      }
    }
    await expect(
      client.query("SELECT * FROM error_samples LIMIT 1"),
    ).rejects.toMatchObject({ code: "42501" });
  });
});

it("ubaa_diagnostics 最小权限角色可执行诊断看板全部查询且拒绝非授权表", async () => {
  await withRole("ubaa_diagnostics", async (client) => {
    for (const entry of diagnosticsSqlEntries) {
      for (const mode of ["all", "single", "multi"] as const) {
        await expect(
          client.query(expandSql(entry.rawSql, mode)),
          `${entry.label} (${mode})`,
        ).resolves.toBeDefined();
      }
    }
    for (const table of [
      "batches",
      "erased_installs",
      "minute_counts",
      "timing_days",
      "job_state",
      "active_daily",
      "active_monthly",
      "counter_daily",
      "error_daily",
      "timing_daily",
    ]) {
      await expect(
        client.query(`SELECT * FROM ${table} LIMIT 1`),
        table,
      ).rejects.toMatchObject({ code: "42501" });
    }
  });
});

it("公开看板正确执行 SemVer 排序、中文年级、repair 映射与查询变量", async () => {
  const versions = await pool.query<{ 版本: string; 设备: string }>(
    panelSql(publicPanels, "版本分布"),
  );
  expect(versions.rows.map((row) => row["版本"])).toEqual([
    "2.0.0+2010",
    "2.0.0+2008",
    "2.0.0-beta.1+2007",
    "1.10.0+1000",
    "1.9.0+900",
    "1.8.0+800",
    "1.7.0+700",
    "1.6.0+600",
    "1.5.0+500",
  ]);
  expect(versions.rows.map((row) => row["版本"])).not.toContain("其他");

  const versionVar = await pool.query<{ __value: string }>(
    varSql(publicDashboard, "app_version"),
  );
  expect(versionVar.rows.slice(0, 5).map((row) => row.__value)).toEqual([
    "2.0.0+2010",
    "2.0.0+2008",
    "2.0.0-beta.1+2007",
    "1.10.0+1000",
    "1.9.0+900",
  ]);

  const cohorts = await pool.query<{ 年级: string; 用户: string }>(
    panelSql(publicPanels, "用户年级"),
  );
  const cohortNames = cohorts.rows.map((row) => row["年级"]);
  expect(cohortNames).toHaveLength(11);
  expect(cohortNames).toEqual(
    expect.arrayContaining([
      "本科 2023",
      "学硕 2024",
      "专硕 2024",
      "博士 2022",
      "工程博士 2023",
      "非全 2024",
      "强基/专项 2023",
      "留学生 2024",
      "留学生 2023",
      "留学生 2022",
      "未知",
    ]),
  );
  expect(cohortNames).not.toContain("其他");
  const androidCohorts = await pool.query<{ 年级: string }>(
    panelSql(publicPanels, "用户年级", "all", DEFAULT_START, DEFAULT_END, {
      "${platform:sqlstring}": "'android'",
    }),
  );
  expect(androidCohorts.rows.map((row) => row["年级"])).toContain("非全 2024");
  for (const rawCode of ["undergrad", "SY", "ZY", "BY", "ZB", "ZC", "ZF"]) {
    expect(cohortNames.join(",")).not.toContain(rawCode);
  }

  const topErrors = await pool.query<{ 功能: string; 事件: string }>(
    panelSql(
      publicPanels,
      "高频错误 Top 50",
      "single",
      DEFAULT_START,
      DEFAULT_END,
      {
        "${platform:sqlstring}": "'android'",
        "${feature:sqlstring}": "'repair'",
      },
    ),
  );
  expect(topErrors.rows).toHaveLength(1);
  expect(topErrors.rows[0]).toMatchObject({ 功能: "随手拍", 事件: "功能失败" });

  const publicSqlText = publicSqlEntries.map((item) => item.rawSql).join(" ");
  expect(publicSqlText).not.toContain("error_samples");
});

it("公开看板正确读取预聚合表、可靠性指标、partial 与新耗时分布", async () => {
  const fbRate = await pool.query<{ 回退成功率: number }>(
    panelSql(publicPanels, "回退成功率"),
  );
  expect(fbRate.rows[0]["回退成功率"]).toBeCloseTo(0.75);

  const authRecovered = await pool.query<{ 恢复次数: string }>(
    panelSql(publicPanels, "静默认证恢复次数"),
  );
  expect(Number(authRecovered.rows[0]["恢复次数"])).toBe(2);

  const cachePie = await pool.query<{ 结果: string; 次数: number }>(
    panelSql(publicPanels, "缓存命中与过期降级分布"),
  );
  expect(cachePie.rows).toEqual([
    { 结果: "缓存命中", 次数: 5 },
    { 结果: "过期降级", 次数: 2 },
  ]);

  const startupPerf = await pool.query<Record<string, unknown>>(
    panelSql(publicPanels, "启动、首屏与登录耗时分布"),
  );
  expect(
    startupPerf.rows.find((r) => r["耗时"] === "0.25–0.5s")?.["冷启动"],
  ).toBe(1);
  expect(
    startupPerf.rows.find((r) => r["耗时"] === "0.5–1s")?.["首屏内容"],
  ).toBe(1);
  expect(startupPerf.rows.find((r) => r["耗时"] === "1–2s")?.["登录"]).toBe(1);

  const bizPerf = await pool.query<Record<string, unknown>>(
    panelSql(publicPanels, "业务写入与助手耗时分布"),
  );
  expect(bizPerf.rows.find((r) => r["耗时"] === "0.5–1s")?.["写入提交"]).toBe(
    1,
  );
  expect(bizPerf.rows.find((r) => r["耗时"] === "1–2s")?.["校园助手响应"]).toBe(
    1,
  );

  const longMonthly = await pool.query<{
    月份: string;
    月活用户: number;
    月活设备: number;
  }>(panelSql(publicPanels, "月度活跃趋势（预聚合）"));
  expect(longMonthly.rows).toEqual([
    { 月份: "2026-11", 月活用户: 12, 月活设备: 17 },
  ]);

  const longCounters = await pool.query<Record<string, unknown>>(
    panelSql(publicPanels, "长期事件汇总（预聚合）"),
  );
  expect(Number(longCounters.rows[0]["部分成功"])).toBe(3);
  expect(Number(longCounters.rows[0]["线路回退"])).toBe(3);
  expect(Number(longCounters.rows[0]["认证恢复"])).toBe(2);
  expect(Number(longCounters.rows[0]["缓存读取"])).toBe(2);

  const longErrTiming = await pool.query<Record<string, unknown>>(
    panelSql(publicPanels, "长期错误与耗时汇总（预聚合）"),
  );
  expect(Number(longErrTiming.rows[0]["错误"])).toBe(3);
  expect(Number(longErrTiming.rows[0]["崩溃"])).toBe(1);
  expect(Number(longErrTiming.rows[0]["写入样本"])).toBe(2);
  expect(Number(longErrTiming.rows[0]["助手样本"])).toBe(4);
});

it("维护看板用户可见报错面板不受事件 All 默认排除影响", async () => {
  const uiShown = await pool.query<{ 用户可见报错: string }>(
    panelSql(diagnosticsPanels, "用户可见报错"),
  );
  expect(Number(uiShown.rows[0]["用户可见报错"])).toBe(7);

  const uiTop = await pool.query<{ 功能: string; 曝光次数: number }>(
    panelSql(diagnosticsPanels, "用户可见报错高频排行"),
  );
  expect(uiTop.rows).toHaveLength(1);
  expect(uiTop.rows[0]).toMatchObject({ 功能: "场馆预约", 曝光次数: 7 });
});

it("维护看板支持 $__all/单值/多值筛选、文件归并及全部 11 项安全诊断样本字段", async () => {
  const errorFilter = {
    "${app_version:sqlstring}": "'2.0.0+2008'",
    "${feature:sqlstring}": "'cgyy'",
    "${route:sqlstring}": "'webvpn'",
    "${error_code:sqlstring}": "'business_rejected'",
  };

  // $__all 默认排除 ui_error_shown，单选 ui_error_shown 时可查看。
  const countsAll = await pool.query<{ 次数: string }>(
    panelSql(
      diagnosticsPanels,
      "错误明细（聚合归并）",
      "all",
      DEFAULT_START,
      DEFAULT_END,
      errorFilter,
    ),
  );
  expect(countsAll.rows.reduce((n, row) => n + Number(row["次数"]), 0)).toBe(
    12,
  );

  const countsUi = await pool.query<{ 次数: string }>(
    panelSql(
      diagnosticsPanels,
      "错误明细（聚合归并）",
      "single",
      DEFAULT_START,
      DEFAULT_END,
      {
        ...errorFilter,
        "${platform:sqlstring}": "'ios'",
        "${channel:sqlstring}": "'app_store'",
      },
    ),
  );
  expect(countsUi.rows.reduce((n, row) => n + Number(row["次数"]), 0)).toBe(7);

  // 同一源文件不同行号按文件归并，保留最高频行号作为精简代表位置。
  const repairDetail = await pool.query<{
    代表位置: string;
    次数: string;
    设备: string;
  }>(
    panelSql(
      diagnosticsPanels,
      "错误明细（聚合归并）",
      "all",
      DEFAULT_START,
      DEFAULT_END,
      {
        "${app_version:sqlstring}": "'2.0.0+2008'",
        "${feature:sqlstring}": "'repair'",
      },
    ),
  );
  expect(repairDetail.rows).toHaveLength(1);
  expect(repairDetail.rows[0]).toMatchObject({
    代表位置: "core/features/repair.rs:12",
  });
  expect(Number(repairDetail.rows[0]["次数"])).toBe(7);
  expect(Number(repairDetail.rows[0]["设备"])).toBe(2);

  const crashes = await pool.query<{
    归并文件: string;
    代表位置: string;
    次数: string;
    设备: string;
  }>(panelSql(diagnosticsPanels, "崩溃与 Panic 排行（按文件归并）"));
  expect(crashes.rows).toHaveLength(1);
  expect(crashes.rows[0]).toMatchObject({
    归并文件: "app/ui/home.dart",
    代表位置: "app/ui/home.dart:88",
  });
  expect(Number(crashes.rows[0]["次数"])).toBe(6);
  expect(Number(crashes.rows[0]["设备"])).toBe(2);

  const writes = await pool.query<{ 成功: string; 失败: string }>(
    panelSql(
      diagnosticsPanels,
      "功能写入结果与成功率",
      "all",
      DEFAULT_START,
      DEFAULT_END,
      errorFilter,
    ),
  );
  expect(writes.rows).toHaveLength(1);
  expect(Number(writes.rows[0]["成功"])).toBe(5);
  expect(Number(writes.rows[0]["失败"])).toBe(2);

  const samples = await pool.query<Record<string, unknown>>(
    panelSql(
      diagnosticsPanels,
      "安全诊断样本（全部 11 项字段）",
      "all",
      DEFAULT_START,
      DEFAULT_END,
      errorFilter,
    ),
  );
  expect(samples.rows).toHaveLength(1);
  expect(samples.rows[0]).toMatchObject({
    平台: "iOS",
    事件: "功能失败",
    功能: "场馆预约",
    线路: "WebVPN",
    报错位置: "core/features/cgyy.rs:10",
    阶段: "response",
    原因: "business_rejected",
    HTTP状态: "200",
    响应类型: "json_object",
    业务码: "42",
    业务提示: "报名失败，该课程人数已满",
    JSON定位: "3:14",
    最近更新: "2026-11-01T13:30:00Z",
  });
  expect(Number(samples.rows[0]["次数"])).toBe(5);
  expect(Number(samples.rows[0]["设备"])).toBe(2);
  expect(Number(samples.rows[0]["字节"])).toBe(512);
  expect(String(samples.rows[0]["JSON类型"])).toContain('"code"');
  expect(samples.rows[0]).not.toHaveProperty("install_id");

  const repairSamples = await pool.query<Record<string, unknown>>(
    panelSql(
      diagnosticsPanels,
      "安全诊断样本（全部 11 项字段）",
      "single",
      DEFAULT_START,
      DEFAULT_END,
      {
        "${event:sqlstring}": "'feature_failed'",
        "${error_kind:sqlstring}": "'network'",
        "${error_code:sqlstring}": "'timeout'",
      },
    ),
  );
  expect(repairSamples.rows).toHaveLength(1);
  expect(repairSamples.rows[0]).toMatchObject({
    平台: "Android",
    功能: "随手拍",
    错误码: "timeout",
    阶段: "request",
    原因: "request_timeout",
    最近更新: "2026-11-02T08:15:00Z",
  });
  expect(Number(repairSamples.rows[0]["次数"])).toBe(4);

  const absent = await pool.query(
    panelSql(
      diagnosticsPanels,
      "安全诊断样本（全部 11 项字段）",
      "all",
      DEFAULT_START,
      DEFAULT_END,
      { ...errorFilter, "${app_version:sqlstring}": "'2.0.0+2007'" },
    ),
  );
  expect(absent.rows).toEqual([]);

  const featureVar = await pool.query<{ __text: string; __value: string }>(
    varSql(diagnosticsDashboard, "feature"),
  );
  expect(featureVar.rows).toContainEqual({
    __text: "随手拍",
    __value: "repair",
  });
});

it("功能综合明细仅取主动打开计热度、排除健康云加载率与 none 线路", async () => {
  await pool.query(`INSERT INTO counter_days VALUES
    ('2025-03-03','a','2.0.0','feature_opened','schedule','none','success','linux','github',3),
    ('2025-03-03','a','2.0.1','feature_opened','schedule','none','success','linux','github',1),
    ('2025-03-03','b','2.0.0','feature_loaded','schedule','direct','failure','linux','github',6),
    ('2025-03-03','b','2.0.0','feature_loaded','schedule','direct','empty','linux','github',2),
    ('2025-03-03','b','2.0.0','feature_loaded','schedule','direct','partial','linux','github',2),
    ('2025-03-03','c','2.0.0','feature_opened','repair','none','success','android','github',5),
    ('2025-03-03','c','2.0.0','feature_loaded','repair','webvpn','success','android','github',4),
    ('2025-03-03','c','2.0.0','route_resolved','repair','webvpn','success','android','github',3),
    ('2025-03-03','c','2.0.0','route_resolved','repair','direct','success','android','github',1),
    ('2025-03-03','c','2.0.0','route_resolved','repair','none','success','android','github',10),
    ('2025-03-03','d','2.0.0','feature_opened','health_cloud','none','success','ios','app_store',2),
    ('2025-03-03','d','2.0.0','feature_loaded','health_cloud','direct','failure','ios','app_store',9)`);
  const start = Date.parse("2025-03-03T00:00:00+08:00");
  const rows = (
    await pool.query<Record<string, unknown>>(
      panelSql(publicPanels, "功能综合明细", "all", start, start + 86399999),
    )
  ).rows;
  expect(rows[0]).toMatchObject({
    功能: "随手拍",
    使用设备: 1,
    打开次数: 5,
    加载成功率: 1,
    失败次数: 0,
    "经 WebVPN": 0.75,
  });
  expect(rows[1]).toMatchObject({
    功能: "课表",
    使用设备: 1,
    打开次数: 4,
    加载成功率: 0.4,
    部分成功: 2,
    失败次数: 6,
  });
  expect(rows[2]).toMatchObject({
    功能: "健康云",
    使用设备: 1,
    打开次数: 2,
    加载成功率: null,
    部分成功: null,
    失败次数: null,
  });
});

it("整月分钟曲线按小时分桶，补零并保留总量", async () => {
  await pool.query("TRUNCATE minute_counts");
  await pool.query(`INSERT INTO minute_counts
    SELECT to_char(t, 'YYYY-MM-DD"T"HH24:MI'), event, 'schedule', 'success', 'android', 'github', 1
    FROM generate_series('2025-01-01'::timestamp, '2025-01-01 23:59'::timestamp, interval '1 minute') t
    CROSS JOIN (VALUES ('feature_opened'), ('auth_started')) e(event)`);
  const start = Date.parse("2025-01-01T00:00:00+08:00");
  for (const title of ["功能打开时段曲线", "登录时段曲线"]) {
    const { rows } = await pool.query<Record<string, number | Date>>(
      panelSql(publicPanels, title, "all", start, start + 30 * 86400000),
    );
    expect(rows).toHaveLength(721);
    const totals = rows.map((row) =>
      Object.entries(row)
        .filter(([key]) => key !== "time")
        .reduce((sum, [, value]) => sum + Number(value), 0),
    );
    expect(totals.reduce((a, b) => a + b, 0)).toBe(1440);
    expect(totals.slice(24).every((value) => value === 0)).toBe(true);
  }
});

it("分钟曲线跨日分桶与平台和渠道过滤", async () => {
  await pool.query("TRUNCATE minute_counts");
  const start = Date.parse("2025-01-01T23:57:00+08:00");
  for (const [minute, platform, channel, count] of [
    [0, "android", "github", 2],
    [3, "android", "github", 3],
    [4, "ios", "app_store", 7],
  ] as const) {
    const at = new Date(start + (minute + 480) * 60000)
      .toISOString()
      .slice(0, 16);
    await pool.query(
      "INSERT INTO minute_counts VALUES ($1, 'feature_opened', 'repair', 'success', $2, $3, $4)",
      [at, platform, channel, count],
    );
  }
  for (const [duration, bucket] of [
    [300, 1],
    [1440, 5],
    [4320, 10],
    [43200, 60],
    [57600, 1440],
  ]) {
    const end = start + duration * 60000;
    const { rows } = await pool.query<Record<string, number | Date>>(
      panelSql(publicPanels, "功能打开时段曲线", "single", start, end),
    );
    const width = bucket * 60000;
    const first = Math.floor((start + 28800000) / width) * width - 28800000;
    expect(rows.map((row) => Number(row.time))).toEqual(
      Array.from({ length: rows.length }, (_, i) => first + i * width),
    );
    expect(
      rows.reduce(
        (sum, row) =>
          sum +
          Object.entries(row)
            .filter(([key]) => key !== "time")
            .reduce((n, [, v]) => n + Number(v), 0),
        0,
      ),
    ).toBe(5);
  }
});

it("一周使用热力按各星期实际出现天数计算无偏日均", async () => {
  await pool.query("TRUNCATE minute_counts");
  await pool.query(`
    INSERT INTO minute_counts
      (minute_at, event, feature, result, platform, channel, count)
    VALUES
      ('2025-06-02T09:00', 'feature_opened', 'repair', 'success', 'android', 'github', 8),
      ('2025-06-09T09:00', 'feature_opened', 'repair', 'success', 'android', 'github', 12),
      ('2025-06-02T14:00', 'feature_opened', 'repair', 'success', 'android', 'github', 4),
      ('2025-06-03T09:00', 'feature_opened', 'repair', 'success', 'android', 'github', 10)
  `);
  const start = Date.parse("2025-06-02T00:00:00+08:00");
  const end = Date.parse("2025-06-10T23:59:59+08:00");
  const { rows } = await pool.query<Record<string, unknown>>(
    panelSql(publicPanels, "一周使用热力（日均功能打开）", "all", start, end),
  );
  expect(rows.map((row) => row["星期"])).toEqual([
    "周一",
    "周二",
    "周三",
    "周四",
    "周五",
    "周六",
    "周日",
  ]);
  expect(rows[0]["09"]).toBe(10);
  expect(rows[0]["14"]).toBe(2);
  expect(rows[1]["09"]).toBe(10);
  expect(rows[2]["09"]).toBe(0);
});

it("全失败场景下所有比率返回 0% 且不隐藏失败次数", async () => {
  const day = "2025-04-01";
  const start = Date.parse(`${day}T00:00:00+08:00`);
  const end = start + 86399999;
  await pool.query(
    `INSERT INTO counter_days
       (day, install_id, app_version, event, feature, route, result, platform, channel, count)
     VALUES
       ($1, 'fail-dev', '2.0.0', 'feature_loaded', 'schedule', 'direct', 'failure', 'android', 'github', 5),
       ($1, 'fail-dev', '2.0.0', 'route_fallback', 'schedule', 'webvpn', 'failure', 'android', 'github', 3),
       ($1, 'fail-dev', '2.0.0', 'write_completed', 'cgyy', 'webvpn', 'failure', 'android', 'github', 4)`,
    [day],
  );
  await pool.query(
    `INSERT INTO error_days
       (day, install_id, app_version, event, feature, route, error_code, error_kind, retryable, source, platform, channel, count)
     VALUES
       ($1, 'fail-dev', '2.0.0', 'auth_failed', 'auth', 'direct', 'auth_denied', 'authentication', 0, '', 'android', 'github', 2)`,
    [day],
  );

  const loadRate = await pool.query<{ 成功率: number | null }>(
    panelSql(publicPanels, "加载成功率", "all", start, end),
  );
  expect(loadRate.rows[0]["成功率"]).toBe(0);

  const loginRate = await pool.query<{ 登录成功率: number | null }>(
    panelSql(publicPanels, "登录成功率", "all", start, end),
  );
  expect(loginRate.rows[0]["登录成功率"]).toBe(0);

  const fbRate = await pool.query<{ 回退成功率: number | null }>(
    panelSql(publicPanels, "回退成功率", "all", start, end),
  );
  expect(fbRate.rows[0]["回退成功率"]).toBe(0);

  const featDetail = await pool.query<Record<string, unknown>>(
    panelSql(publicPanels, "功能综合明细", "all", start, end),
  );
  expect(featDetail.rows.find((r) => r["功能"] === "课表")).toMatchObject({
    加载成功率: 0,
    部分成功: 0,
    失败次数: 5,
  });

  const writeRate = await pool.query<{ 写入成功率: number | null }>(
    panelSql(diagnosticsPanels, "写入成功率", "all", start, end),
  );
  expect(writeRate.rows[0]["写入成功率"]).toBe(0);

  const writeTable = await pool.query<Record<string, unknown>>(
    panelSql(diagnosticsPanels, "功能写入结果与成功率", "all", start, end),
  );
  expect(writeTable.rows.find((r) => r["功能"] === "场馆预约")).toMatchObject({
    成功: 0,
    失败: 4,
    成功率: 0,
  });
});

it("全直连场景下 WebVPN 占比返回 0% 而非 NULL", async () => {
  const day = "2025-04-02";
  const start = Date.parse(`${day}T00:00:00+08:00`);
  const end = start + 86399999;
  await pool.query(
    `INSERT INTO counter_days
       (day, install_id, app_version, event, feature, route, result, platform, channel, count)
     VALUES
       ($1, 'direct-dev', '2.0.0', 'route_resolved', 'grades', 'direct', 'success', 'android', 'github', 6)`,
    [day],
  );

  const featDetail = await pool.query<Record<string, unknown>>(
    panelSql(publicPanels, "功能综合明细", "all", start, end),
  );
  expect(featDetail.rows.find((r) => r["功能"] === "成绩")).toMatchObject({
    "经 WebVPN": 0,
  });

  const routeBar = await pool.query<{ 线路: string; 占比: number }>(
    panelSql(publicPanels, "访问线路", "all", start, end),
  );
  expect(routeBar.rows).toEqual([{ 线路: "直连", 占比: 1 }]);
});

it("零登录样本场景下登录成功率返回 NULL 而非 100%", async () => {
  const day = "2025-04-03";
  const start = Date.parse(`${day}T00:00:00+08:00`);
  const end = start + 86399999;
  await pool.query(
    `INSERT INTO counter_days
       (day, install_id, app_version, event, feature, route, result, platform, channel, count)
     VALUES
       ($1, 'noauth-dev', '2.0.0', 'app_started', 'app', 'none', 'success', 'android', 'github', 1)`,
    [day],
  );

  const loginRate = await pool.query<{ 登录成功率: number | null }>(
    panelSql(publicPanels, "登录成功率", "all", start, end),
  );
  expect(loginRate.rows[0]["登录成功率"]).toBeNull();

  const loadRate = await pool.query<{ 成功率: number | null }>(
    panelSql(publicPanels, "加载成功率", "all", start, end),
  );
  expect(loadRate.rows[0]["成功率"]).toBeNull();

  const fbRate = await pool.query<{ 回退成功率: number | null }>(
    panelSql(publicPanels, "回退成功率", "all", start, end),
  );
  expect(fbRate.rows[0]["回退成功率"]).toBeNull();

  const writeRate = await pool.query<{ 写入成功率: number | null }>(
    panelSql(diagnosticsPanels, "写入成功率", "all", start, end),
  );
  expect(writeRate.rows[0]["写入成功率"]).toBeNull();
});
