import { beforeAll, expect, it, vi } from "vitest";
import { runAggregation } from "../src/aggregate";
import { campusDay } from "../src/campus_time";
import { pool, startServer, USER_KEY_SECRET } from "./runtime";
import {
  createBatch,
  erase,
  migrate,
  postTelemetry,
  relativeDay,
  syntheticKey,
} from "./telemetry_support";

beforeAll(migrate);

const detailTables = [
  "active_days",
  "counter_days",
  "error_days",
  "timing_days",
];

async function detailCounts(installId: string) {
  return Promise.all(
    detailTables.map(async (table) => {
      const result = await pool.query<{ rows: number }>(
        `SELECT COUNT(*) AS rows FROM ${table} WHERE install_id = $1`,
        [installId],
      );
      return result.rows[0]?.rows ?? null;
    }),
  );
}

function minuteCount(minute: number, count = 2) {
  return {
    minute,
    event: "feature_loaded",
    feature: "schedule",
    result: "success",
    count,
  };
}

async function storedMinute(minuteAt: string) {
  const result = await pool.query(
    "SELECT * FROM minute_counts WHERE minute_at = $1",
    [minuteAt],
  );
  return result.rows[0] ?? null;
}

it("功能打开按天和分钟累加，与同批加载分开", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const opened = {
    ...day.counters[0],
    event: "feature_opened",
    route: "none",
    count: 1,
  };
  day.counters.push(opened);
  const days = [
    { ...day, minutes: [{ ...minuteCount(793, 1), event: opened.event }] },
  ];
  for (let batch = 0; batch < 2; batch++) {
    expect(
      (await postTelemetry({ ...payload, days, batch_id: crypto.randomUUID() }))
        .status,
    ).toBe(204);
  }
  const counters = await pool.query(
    "SELECT event, count FROM counter_days WHERE install_id=$1 ORDER BY event",
    [payload.install_id],
  );
  expect(counters.rows).toEqual([
    { event: "feature_loaded", count: 6 },
    { event: "feature_opened", count: 2 },
  ]);
  expect(await storedMinute(`${day.day}T13:13`)).toMatchObject({
    event: "feature_opened",
    count: 2,
  });
});

it("接收健康云打开并写入日与分钟计数", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const opened = {
    event: "feature_opened",
    feature: "health_cloud",
    result: "success",
    count: 1,
  };
  const counter = { ...opened, route: "none" };
  const days = [
    { ...day, counters: [counter], minutes: [{ ...opened, minute: 794 }] },
  ];
  expect(
    (
      await postTelemetry({
        ...payload,
        days: [{ ...day, counters: [{ ...counter, event: "feature_loaded" }] }],
      })
    ).status,
  ).toBe(400);
  expect((await postTelemetry({ ...payload, days })).status).toBe(204);
  const stored = await pool.query(
    "SELECT event, feature, route, result, count FROM counter_days WHERE install_id=$1",
    [payload.install_id],
  );
  expect(stored.rows[0]).toEqual(counter);
  expect(await storedMinute(`${day.day}T13:14`)).toMatchObject(opened);
});

it.each(["顺序", "并发"])("%s重发同一批次只累加一次", async (order) => {
  const payload = createBatch();
  let statuses: number[];
  if (order === "顺序") {
    statuses = [
      (await postTelemetry(payload)).status,
      (await postTelemetry(payload)).status,
    ];
  } else {
    statuses = (
      await Promise.all([postTelemetry(payload), postTelemetry(payload)])
    ).map(({ status }) => status);
  }
  expect(statuses).toEqual([204, 204]);
  const counts = await Promise.all(
    detailTables.slice(1).map(async (table) => {
      const result = await pool.query<{ count: number }>(
        `SELECT count FROM ${table} WHERE install_id = $1`,
        [payload.install_id],
      );
      return result.rows[0]?.count ?? null;
    }),
  );
  expect(counts).toEqual([3, 1, 2]);
  const nonce = await pool.query<{ length: number }>(
    "SELECT LENGTH(nonce) AS length FROM batches WHERE batch_id = $1",
    [payload.batch_id],
  );
  expect(nonce.rows[0]?.length).toBe(36);
});

it("旧批次兼容；分钟计数跨版本累加、按批次去重且删除仅清空明细", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const minuteAt = `${day.day}T23:59`;
  expect((await postTelemetry(payload)).status).toBe(204);
  expect(await storedMinute(minuteAt)).toBeNull();

  const next = {
    ...payload,
    batch_id: crypto.randomUUID(),
    days: [
      { ...day, minutes: [minuteCount(1439, 2)] },
      { ...day, app_version: "2.1.0", minutes: [minuteCount(1439, 3)] },
    ],
  };
  expect(
    (await Promise.all([postTelemetry(next), postTelemetry(next)])).map(
      ({ status }) => status,
    ),
  ).toEqual([204, 204]);
  const stored = {
    minute_at: minuteAt,
    event: "feature_loaded",
    feature: "schedule",
    result: "success",
    platform: "linux",
    channel: "github",
    count: 5,
  };
  expect(await storedMinute(minuteAt)).toEqual(stored);
  expect(await detailCounts(payload.install_id)).toEqual([2, 2, 2, 2]);

  expect((await erase(payload.install_id)).status).toBe(204);
  const rejected = await postTelemetry({
    ...next,
    batch_id: crypto.randomUUID(),
  });
  expect(rejected.status).toBe(410);
  expect(await rejected.json()).toBe("install_erased");
  expect(await detailCounts(payload.install_id)).toEqual([0, 0, 0, 0]);
  expect(await storedMinute(minuteAt)).toEqual(stored);
});

it("同日同版本的纯分钟续批不新增匿名活跃行", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  day.users = [
    { key: await syntheticKey(), cohort_type: "undergrad", cohort_year: 2024 },
  ];
  expect((await postTelemetry(payload)).status).toBe(204);
  const continuation = {
    ...day,
    users: [],
    counters: [],
    errors: [],
    timings: [],
  };
  expect(
    (
      await postTelemetry({
        ...payload,
        batch_id: crypto.randomUUID(),
        days: [{ ...continuation, minutes: [minuteCount(1140)] }],
      })
    ).status,
  ).toBe(204);
  expect(await storedMinute(`${day.day}T19:00`)).toMatchObject({ count: 2 });
  expect(await detailCounts(payload.install_id)).toEqual([1, 1, 1, 1]);

  expect(
    (
      await postTelemetry({
        ...payload,
        batch_id: crypto.randomUUID(),
        days: [{ ...continuation, app_version: "2.1.0" }],
      })
    ).status,
  ).toBe(204);
  expect(await detailCounts(payload.install_id)).toEqual([2, 1, 1, 1]);
});

it("多个日期版本组合各含 512 个分钟键时仍可在一个批次落库", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const minutes = Array.from({ length: 512 }, (_, minute) =>
    minuteCount(minute),
  );
  const secondDay = relativeDay(-1);
  const response = await postTelemetry({
    ...payload,
    days: [
      { ...day, minutes },
      { ...day, day: secondDay, minutes },
    ],
  });
  expect(response.status).toBe(204);
  for (const date of [day.day, secondDay]) {
    const count = await pool.query<{ rows: number }>(
      "SELECT COUNT(*) AS rows FROM minute_counts WHERE minute_at BETWEEN $1 AND $2",
      [`${date}T00:00`, `${date}T08:31`],
    );
    expect(count.rows[0]?.rows).toBe(512);
    expect(await storedMinute(`${date}T00:00`)).toMatchObject({ count: 2 });
    expect(await storedMinute(`${date}T08:31`)).toMatchObject({ count: 2 });
  }
});

it("仅接受校园日期窗口中的条目，窗口两端均包含", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const days = [-8, -7, 0, 1, 2].map((offset) => ({
    ...day,
    day: relativeDay(offset),
    minutes: [minuteCount(780)],
  }));
  expect((await postTelemetry({ ...payload, days })).status).toBe(204);
  const rows = await pool.query<{ day: string }>(
    "SELECT day FROM active_days WHERE install_id = $1 ORDER BY day",
    [payload.install_id],
  );
  expect(rows.rows.map(({ day }) => day)).toEqual([-7, 0, 1].map(relativeDay));
  expect(await detailCounts(payload.install_id)).toEqual([3, 3, 3, 3]);
  for (const offset of [-8, -7, 0, 1, 2]) {
    const stored = await storedMinute(`${relativeDay(offset)}T13:00`);
    if (offset === -8 || offset === 2) expect(stored).toBeNull();
    else expect(stored).toMatchObject({ count: 2 });
  }
});

it("离线八天且期间升级，拆成八加一个组合后全部落库", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const groups = Array.from({ length: 8 }, (_, i) => ({
    ...day,
    day: `2025-02-0${i + 1}`,
    app_version: "2.1.0-rc.1+15",
  }));
  groups.push({ ...day, day: "2025-02-08", app_version: "2.1.0+16" });
  vi.useFakeTimers({ toFake: ["Date"] });
  vi.setSystemTime(new Date("2025-02-08T04:00:00Z"));
  try {
    const response = await postTelemetry({ ...payload, days: groups });
    expect(response.status).toBe(400);
    expect(await detailCounts(payload.install_id)).toEqual([0, 0, 0, 0]);
    for (const days of [groups.slice(0, 8), groups.slice(8)]) {
      const response = await postTelemetry({
        ...payload,
        batch_id: crypto.randomUUID(),
        days,
      });
      expect(response.status).toBe(204);
    }
  } finally {
    vi.useRealTimers();
  }
  expect(await detailCounts(payload.install_id)).toEqual([9, 9, 9, 9]);
});

it("只落库 HMAC 用户标识，旧版本批次晚到仍保留两个版本并合并入口", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const key = await syntheticKey();
  day.users = [{ key, cohort_type: "undergrad", cohort_year: 2024 }];
  const upgrade = { ...day, app_version: "2.1.0", surfaces: ["command"] };
  expect((await postTelemetry({ ...payload, days: [upgrade] })).status).toBe(
    204,
  );
  const next = { ...day, surfaces: ["command"] };
  expect(
    (await postTelemetry({ ...payload, batch_id: crypto.randomUUID() })).status,
  ).toBe(204);
  expect(
    (
      await postTelemetry({
        ...payload,
        batch_id: crypto.randomUUID(),
        days: [next],
      })
    ).status,
  ).toBe(204);

  const encoder = new TextEncoder();
  const secret = await crypto.subtle.importKey(
    "raw",
    encoder.encode(USER_KEY_SECRET),
    {
      name: "HMAC",
      hash: "SHA-256",
    },
    false,
    ["verify"],
  );
  const rows = await pool.query<{
    app_version: string;
    user_key: string;
    cohort_type: string;
    cohort_year: string;
    surface_mask: number;
  }>(
    "SELECT app_version, user_key, cohort_type, cohort_year, surface_mask FROM active_days WHERE install_id = $1 ORDER BY app_version",
    [payload.install_id],
  );
  const safeRows = [];
  for (const { user_key, ...safe } of rows.rows) {
    const digest = Uint8Array.from(user_key.match(/../g) ?? [], (hex) =>
      Number.parseInt(hex, 16),
    );
    expect(user_key !== key).toBe(true);
    expect(
      await crypto.subtle.verify("HMAC", secret, digest, encoder.encode(key)),
    ).toBe(true);
    safeRows.push(safe);
  }
  expect(safeRows).toEqual([
    {
      app_version: "2.0.0",
      cohort_type: "undergrad",
      cohort_year: "2024",
      surface_mask: 3,
    },
    {
      app_version: "2.1.0",
      cohort_type: "undergrad",
      cohort_year: "2024",
      surface_mask: 2,
    },
  ]);
});

it.each(["上报在先", "删除在先"])("%s均不保留旧安装明细", async (order) => {
  const payload = createBatch();
  if (order === "上报在先") {
    expect((await postTelemetry(payload)).status).toBe(204);
    expect(await detailCounts(payload.install_id)).toEqual([1, 1, 1, 1]);
  }
  expect((await erase(payload.install_id)).status).toBe(204);
  expect((await erase(payload.install_id)).status).toBe(204);
  const rejected = await postTelemetry({
    ...payload,
    batch_id: crypto.randomUUID(),
  });
  expect(rejected.status).toBe(410);
  expect(await rejected.json()).toBe("install_erased");
  expect(await detailCounts(payload.install_id)).toEqual([0, 0, 0, 0]);
});

it.each([
  ["counter_days", 960, "16:00"],
  ["minute_counts", 961, "16:01"],
])(
  "%s 写入失败回滚批次，故障消失后同一批次可以提交",
  async (table, minute, clock) => {
    const batch = createBatch();
    const [day] = batch.days;
    const minuteAt = `${day.day}T${clock}`;
    const payload = {
      ...batch,
      days: [{ ...day, minutes: [minuteCount(minute)] }],
    };
    await pool.query(`CREATE TRIGGER abort_telemetry
      BEFORE INSERT ON ${table}
      FOR EACH ROW EXECUTE FUNCTION synthetic_failure()`);
    try {
      const failed = await postTelemetry(payload);
      expect(failed.status).toBe(500);
      expect(await failed.text()).toBe("");
      const recorded = await pool.query(
        "SELECT 1 FROM batches WHERE batch_id = $1",
        [payload.batch_id],
      );
      expect(recorded.rows).toHaveLength(0);
      expect(await detailCounts(payload.install_id)).toEqual([0, 0, 0, 0]);
      expect(await storedMinute(minuteAt)).toBeNull();
    } finally {
      await pool.query(`DROP TRIGGER abort_telemetry ON ${table}`);
    }
    expect((await postTelemetry(payload)).status).toBe(204);
    expect(await detailCounts(payload.install_id)).toEqual([1, 1, 1, 1]);
    expect(await storedMinute(minuteAt)).toMatchObject({ count: 2 });
  },
);

it("预查未命中后删除先提交，迟到的上报返回 410 且不写入", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const days = [{ ...day, minutes: [minuteCount(900)] }];
  let erasedBeforeBatch = false;
  const proxiedPool = new Proxy(pool, {
    get(target, key, receiver) {
      if (key === "connect") {
        return async () => {
          if (!erasedBeforeBatch) {
            erasedBeforeBatch = true;
            expect((await erase(payload.install_id)).status).toBe(204);
          }
          return target.connect();
        };
      }
      const value = Reflect.get(target, key, receiver);
      return typeof value === "function" ? value.bind(target) : value;
    },
  });
  const server = await startServer({ pool: proxiedPool });
  try {
    const rejected = await postTelemetry(
      { ...payload, days },
      undefined,
      server.url,
    );
    expect(erasedBeforeBatch).toBe(true);
    expect(rejected.status).toBe(410);
    expect(await rejected.json()).toBe("install_erased");
    expect(await detailCounts(payload.install_id)).toEqual([0, 0, 0, 0]);
    expect(await storedMinute(`${day.day}T15:00`)).toBeNull();
    const recorded = await pool.query(
      "SELECT 1 FROM batches WHERE batch_id = $1",
      [payload.batch_id],
    );
    expect(recorded.rows).toHaveLength(0);
  } finally {
    await server.close();
  }
});

it("删除中途失败时保留原明细且不写入墓碑", async () => {
  const payload = createBatch();
  expect((await postTelemetry(payload)).status).toBe(204);
  await pool.query(`CREATE TRIGGER step_three_abort_timing
    BEFORE DELETE ON timing_days
    FOR EACH ROW EXECUTE FUNCTION synthetic_failure()`);
  try {
    expect((await erase(payload.install_id)).status).toBe(500);
    expect(await detailCounts(payload.install_id)).toEqual([1, 1, 1, 1]);
    const tombstone = await pool.query(
      "SELECT 1 FROM erased_installs WHERE install_id = $1",
      [payload.install_id],
    );
    expect(tombstone.rows).toHaveLength(0);
  } finally {
    await pool.query("DROP TRIGGER step_three_abort_timing ON timing_days");
  }
  expect((await erase(payload.install_id)).status).toBe(204);
  expect(await detailCounts(payload.install_id)).toEqual([0, 0, 0, 0]);
});

it("没有绑定账号时保留设备活跃，缺失维度写入空字符串", async () => {
  const payload = createBatch();
  expect((await postTelemetry(payload)).status).toBe(204);
  const device = await pool.query(
    "SELECT user_key, cohort_type, cohort_year, surface_mask FROM active_days WHERE install_id = $1",
    [payload.install_id],
  );
  expect(device.rows[0]).toEqual({
    user_key: "",
    cohort_type: "",
    cohort_year: "",
    surface_mask: 1,
  });
  const failure = await pool.query(
    "SELECT source, retryable FROM error_days WHERE install_id = $1",
    [payload.install_id],
  );
  expect(failure.rows[0]).toEqual({ source: "", retryable: 0 });
});

it("校园日期在北京时间午夜切换", () => {
  expect(campusDay(new Date("2026-12-31T15:59:59Z"))).toBe("2026-12-31");
  expect(campusDay(new Date("2026-12-31T16:00:00Z"))).toBe("2027-01-01");
});

it("并发删除与上报完成后不留下安装明细", async () => {
  const payload = createBatch();
  const results = await Promise.all([
    postTelemetry(payload),
    erase(payload.install_id),
  ]);
  expect([204, 410]).toContain(results[0].status);
  expect(results[1].status).toBe(204);
  expect(await detailCounts(payload.install_id)).toEqual([0, 0, 0, 0]);
  expect(
    (await postTelemetry({ ...payload, batch_id: crypto.randomUUID() })).status,
  ).toBe(410);
});

it.each(["有账号批次在先", "匿名在先"])(
  "%s时日计数合并入口并补全年级",
  async (order) => {
    const batch = createBatch();
    const [day] = batch.days;
    const key = await syntheticKey();
    const named = {
      ...day,
      users: [{ key, cohort_type: "unknown", cohort_year: null }],
      surfaces: ["command"],
    };
    const days = order === "有账号批次在先" ? [named, day] : [day, named];
    for (const entry of days) {
      expect(
        (
          await postTelemetry({
            ...batch,
            batch_id: crypto.randomUUID(),
            days: [entry],
          })
        ).status,
      ).toBe(204);
    }
    const active = async () =>
      (
        await pool.query(
          `SELECT user_key <> '' AS named, surface_mask, cohort_type, cohort_year
           FROM active_days WHERE install_id = $1`,
          [batch.install_id],
        )
      ).rows;
    expect(await active()).toEqual([
      { named: true, surface_mask: 3, cohort_type: "unknown", cohort_year: "" },
    ]);
    day.users = [{ key, cohort_type: "undergrad", cohort_year: 2024 }];
    expect((await postTelemetry(batch)).status).toBe(204);
    expect(await active()).toEqual([
      {
        named: true,
        surface_mask: 3,
        cohort_type: "undergrad",
        cohort_year: "2024",
      },
    ]);
  },
);

it("诊断样本按来源累加，保留最新诊断并随安装删除", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const error = { ...day.errors[0], feature: "repair", count: 2 };
  const source = "crates/ubaa_core/src/features/http.rs:12";
  const other = "crates/ubaa_core/src/features/http.rs:13";
  const diagnostic = { source, stage: "response", status: 503 };
  const first = {
    ...payload,
    days: [{ ...day, errors: [{ ...error, diagnostic }] }],
  };
  expect((await postTelemetry(first)).status).toBe(204);
  expect((await postTelemetry(first)).status).toBe(204);
  const latest = { ...diagnostic, status: 502 };
  const errors = [
    { ...error, diagnostic: latest, count: 3 },
    { ...error, diagnostic: latest, retryable: true, error_kind: "network" },
    { ...error, source: other, diagnostic, count: 4 },
  ];
  expect(
    (
      await postTelemetry({
        ...payload,
        batch_id: crypto.randomUUID(),
        days: [{ ...day, errors }],
      })
    ).status,
  ).toBe(204);
  const rows = await pool.query(
    `SELECT source, diagnostic, platform, channel, error_kind, retryable, sample_count, updated_at
     FROM error_samples WHERE install_id = $1 ORDER BY source`,
    [payload.install_id],
  );
  const common = {
    platform: "linux",
    channel: "github",
    updated_at: expect.stringMatching(/^\d{4}-/),
  };
  expect(rows.rows).toEqual([
    {
      ...common,
      source,
      diagnostic: latest,
      error_kind: "network",
      retryable: 1,
      sample_count: 7,
    },
    {
      ...common,
      source: other,
      diagnostic,
      error_kind: "upstream",
      retryable: 0,
      sample_count: 4,
    },
  ]);
  expect((await erase(payload.install_id)).status).toBe(204);
  const deleted = await pool.query(
    "SELECT diagnostic FROM error_samples WHERE install_id = $1",
    [payload.install_id],
  );
  expect(deleted.rows).toHaveLength(0);
});

it("error.source 为空时 error_days 与 error_samples 统一归一化来源并合并同键计数", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const diagSource = "crates/ubaa_core/src/features/assistant.rs:42";
  const baseError = {
    ...day.errors[0],
    feature: "assistant",
    route: "none",
    error_code: "upstream_timeout",
    error_kind: "network",
    retryable: true,
    source: undefined,
  };
  const errors = [
    { ...baseError, count: 2, diagnostic: { source: diagSource, stage: "a" } },
    { ...baseError, source: diagSource, count: 3 },
  ];
  expect(
    (await postTelemetry({ ...payload, days: [{ ...day, errors }] })).status,
  ).toBe(204);

  const errorDays = await pool.query(
    "SELECT source, count FROM error_days WHERE install_id = $1",
    [payload.install_id],
  );
  expect(errorDays.rows).toEqual([{ source: diagSource, count: 5 }]);

  const errorSamples = await pool.query(
    "SELECT source, sample_count FROM error_samples WHERE install_id = $1",
    [payload.install_id],
  );
  expect(errorSamples.rows).toEqual([{ source: diagSource, sample_count: 2 }]);
});

it("error_samples 时间守卫防止晚到的旧批次覆盖最新样本，同时累加计数", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const source = "crates/ubaa_core/src/features/agenda.rs:88";
  const baseError = {
    ...day.errors[0],
    feature: "agenda",
    route: "direct",
    error_code: "bad_status",
    source,
  };
  const newerDiagnostic = { source, stage: "response", status: 502 };
  const olderDiagnostic = { source, stage: "request", status: 504 };

  vi.useFakeTimers({ toFake: ["Date"] });
  try {
    vi.setSystemTime(new Date("2026-12-01T10:00:00.000Z"));
    expect(
      (
        await postTelemetry({
          ...payload,
          platform: "ios",
          channel: "app_store",
          days: [
            {
              ...day,
              day: "2026-12-01",
              errors: [
                {
                  ...baseError,
                  error_kind: "upstream",
                  retryable: false,
                  count: 2,
                  diagnostic: newerDiagnostic,
                },
              ],
            },
          ],
        })
      ).status,
    ).toBe(204);

    // 模拟 7 天内晚到但时间戳更早的旧批次
    vi.setSystemTime(new Date("2026-12-01T08:00:00.000Z"));
    expect(
      (
        await postTelemetry({
          ...payload,
          batch_id: crypto.randomUUID(),
          platform: "android",
          channel: "github",
          days: [
            {
              ...day,
              day: "2026-12-01",
              errors: [
                {
                  ...baseError,
                  error_kind: "network",
                  retryable: true,
                  count: 5,
                  diagnostic: olderDiagnostic,
                },
              ],
            },
          ],
        })
      ).status,
    ).toBe(204);
  } finally {
    vi.useRealTimers();
  }

  const rows = await pool.query(
    `SELECT diagnostic, platform, channel, error_kind, retryable, sample_count, updated_at
     FROM error_samples WHERE install_id = $1`,
    [payload.install_id],
  );
  expect(rows.rows).toEqual([
    {
      diagnostic: newerDiagnostic,
      platform: "ios",
      channel: "app_store",
      error_kind: "upstream",
      retryable: 0,
      sample_count: 7,
      updated_at: "2026-12-01T10:00:00.000Z",
    },
  ]);
});

it("汇总锁被占用时跳过，释放后仅汇总北京时间昨天及以前的数据", async () => {
  const payload = createBatch();
  const [day] = payload.days;
  const version = "2.0.0+43210";
  const key = await syntheticKey();
  const days = [-1, 0, 1].map((offset) => ({
    ...day,
    day: relativeDay(offset),
    app_version: version,
    users:
      offset === -1 ? [] : [{ key, cohort_type: "unknown", cohort_year: null }],
  }));
  expect((await postTelemetry({ ...payload, days })).status).toBe(204);
  const active = async () =>
    (
      await pool.query(
        "SELECT day FROM active_daily WHERE dimension = 'app_version' AND value = $1 ORDER BY day",
        [version],
      )
    ).rows;
  await pool.query(
    "INSERT INTO active_daily (day, dimension, value, users, devices) VALUES ($1, 'app_version', $2, 1, 1)",
    [day.day, version],
  );
  const client = await pool.connect();
  const scheduled = Date.parse(`${day.day}T00:00:00+08:00`);
  try {
    await client.query(
      "SELECT pg_advisory_lock(hashtextextended('ubaa:aggregate', 0))",
    );
    await runAggregation(pool, scheduled);
    expect(await active()).toEqual([{ day: day.day }]);
  } finally {
    await client.query(
      "SELECT pg_advisory_unlock(hashtextextended('ubaa:aggregate', 0))",
    );
    client.release();
  }
  await runAggregation(pool, scheduled);
  const yesterday = days[0].day;
  expect(await active()).toEqual([{ day: yesterday }]);
  for (const table of ["counter_daily", "error_daily", "timing_daily"]) {
    const result = await pool.query(
      `SELECT day FROM ${table} WHERE app_version = $1`,
      [version],
    );
    expect(result.rows).toEqual([{ day: yesterday }]);
  }
  const monthly = await pool.query(
    "SELECT month, users, devices FROM active_monthly WHERE dimension = 'app_version' AND value = $1",
    [version],
  );
  expect(monthly.rows).toEqual([
    { month: yesterday.slice(0, 7), users: 0, devices: 1 },
  ]);
});
