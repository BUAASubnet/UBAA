import { describe, expect, it, vi } from "vitest";
import { RateLimit } from "../src/environment";
import fixtures from "../../../fixtures/app_service/telemetry.json";
import {
  isTelemetryBodySizeAllowed,
  validateTelemetryErrorResponse,
  validateTelemetryRequest,
} from "../src/schema";

interface UserFixture {
  key: string | null;
}

interface TelemetryFixture {
  days: { users?: UserFixture[] }[];
}

type MutationTarget = Record<string | number, unknown>;

async function withSyntheticKeys(payload: unknown): Promise<unknown> {
  if (typeof payload !== "object" || payload === null) {
    return payload;
  }
  const data = structuredClone(payload) as TelemetryFixture;
  for (const day of data.days) {
    for (const user of day.users ?? []) {
      if (user.key === null) {
        const bytes = new TextEncoder().encode(
          "ubaa-telemetry-user-v1:STEP-ONE-SYNTHETIC",
        );
        const digest = await crypto.subtle.digest("SHA-256", bytes);
        user.key = Array.from(new Uint8Array(digest), (byte) =>
          byte.toString(16).padStart(2, "0"),
        ).join("");
      }
    }
  }
  return data;
}

describe("遥测载荷", () => {
  it.each(fixtures.cases)("$name", async ({ schema, payload, valid }) => {
    switch (schema) {
      case "telemetryRequest":
        expect(
          validateTelemetryRequest(await withSyntheticKeys(payload), 2026),
        ).toBe(valid);
        break;
      case "telemetryErrorResponse":
        expect(validateTelemetryErrorResponse(payload)).toBe(valid);
        break;
      default:
        throw new Error(`未知 Schema 样例：${schema}`);
    }
  });

  it.each(fixtures.mutations)("$name", async ({ caseIndex, path, value }) => {
    const data = await withSyntheticKeys(fixtures.cases[caseIndex].payload);
    let target = data as MutationTarget;
    for (const key of path.slice(0, -1)) {
      target = target[key] as MutationTarget;
    }
    target[path[path.length - 1]] = value;
    expect(validateTelemetryRequest(data, 2026)).toBe(false);
  });
});

describe("遥测关联约束", () => {
  const base = fixtures.cases[0].payload;
  if (typeof base === "string" || !base) {
    throw new Error("最小遥测夹具必须是遥测请求");
  }

  it("接受校园邮箱计数，拒绝夹带邮件正文", () => {
    const counter = {
      event: "feature_loaded",
      feature: "mail",
      route: "direct",
      result: "success",
      count: 1,
    };
    const valid = (item: unknown) =>
      validateTelemetryRequest(
        { ...base, days: [{ ...base.days[0], counters: [item] }] },
        2026,
      );
    expect(valid(counter)).toBe(true);
    expect(valid({ ...counter, body: "正文" })).toBe(false);
  });

  it.each(fixtures.constraints)("$name", async (fixture) => {
    const [day] = base.days;
    const { kind, payload, bytes, campusYear, valid } = fixture;
    if (kind === "bodyBytes" && bytes !== undefined) {
      const body = JSON.stringify(base).padEnd(bytes, " ");
      expect(
        isTelemetryBodySizeAllowed(new TextEncoder().encode(body).byteLength),
      ).toBe(valid);
    } else if (
      kind === "campusYear" &&
      payload &&
      !Array.isArray(payload) &&
      campusYear !== undefined
    ) {
      const users = [{ ...payload, key: null }];
      const data = await withSyntheticKeys({
        ...base,
        days: [{ ...day, users }],
      });
      expect(validateTelemetryRequest(data, campusYear)).toBe(valid);
    } else if (kind === "dayVersionUnique" && Array.isArray(payload)) {
      const days = payload.map((part) => ({ ...day, ...part }));
      expect(validateTelemetryRequest({ ...base, days }, 2026)).toBe(valid);
    } else {
      throw new Error(`非法约束样例：${kind}`);
    }
  });

  it("正文上限按 UTF-8 字节计算", () => {
    const json = JSON.stringify({ unexpected: "字" });
    const body = json.padEnd(128 * 1024, " ");
    expect(
      isTelemetryBodySizeAllowed(new TextEncoder().encode(body).byteLength),
    ).toBe(false);
  });

  it.each(["counters", "errors", "timings"] as const)(
    "%s 按日期和版本检查重复键，计数不同也拒绝",
    (field) => {
      const full = fixtures.cases[1].payload;
      if (typeof full === "string" || !full)
        throw new Error("缺少完整遥测夹具");
      const item = full.days[0][field][0];
      const day = { ...base.days[0], [field]: [item] };
      const next = { ...day, app_version: "2.0.1" };
      expect(
        validateTelemetryRequest({ ...base, days: [day, next] }, 2026),
      ).toBe(true);
      const duplicate = { ...day, [field]: [item, { ...item, count: 7 }] };
      expect(
        validateTelemetryRequest({ ...base, days: [duplicate] }, 2026),
      ).toBe(false);
    },
  );

  it("分钟条目允许空数组和 512 个不同组合，拒绝 513 项或不同计数的重复键", () => {
    const [day] = base.days;
    const minutes = Array.from({ length: 512 }, (_, minute) => ({
      minute,
      event: "feature_loaded",
      feature: "schedule",
      result: "success",
      count: 1,
    }));
    const valid = (items: typeof minutes) =>
      validateTelemetryRequest(
        { ...base, days: [{ ...day, minutes: items }] },
        2026,
      );
    expect(valid([])).toBe(true);
    expect(valid(minutes)).toBe(true);
    expect(valid([...minutes, { ...minutes[0], minute: 512 }])).toBe(false);
    expect(valid([minutes[0], { ...minutes[0], count: 2 }])).toBe(false);
  });
});

it("限流窗口满时清理过期项，保留仍在限流的安装", () => {
  vi.useFakeTimers({ toFake: ["Date"] });
  try {
    const limit = new RateLimit(1, 60_000, 2);
    vi.setSystemTime(0);
    expect(limit.allow("first")).toBe(true);
    vi.setSystemTime(30_000);
    expect(limit.allow("second")).toBe(true);
    vi.setSystemTime(60_000);
    expect(limit.allow("third")).toBe(true);
    expect(limit.allow("second")).toBe(false);
    vi.setSystemTime(90_000);
    expect(limit.allow("second")).toBe(true);
    expect(limit.allow("third")).toBe(false);
  } finally {
    vi.useRealTimers();
  }
});
