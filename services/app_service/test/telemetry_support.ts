import { APP_SERVICE_SCHEMA_VERSION } from "../src/schema";
import { getServerUrl, migrate } from "./runtime";

export { migrate };

export async function postTelemetry(
  payload: unknown,
  headers?: HeadersInit,
  baseUrl?: string,
): Promise<Response> {
  const url = baseUrl ?? (await getServerUrl());
  return fetch(`${url}/v1/telemetry`, {
    method: "POST",
    headers: headers ?? { "Content-Type": "application/json" },
    body: JSON.stringify(payload),
  });
}

export async function erase(
  installId: string,
  headers?: HeadersInit,
  baseUrl?: string,
): Promise<Response> {
  const url = baseUrl ?? (await getServerUrl());
  return fetch(`${url}/v1/telemetry/erase`, {
    method: "POST",
    headers: headers ?? { "Content-Type": "application/json" },
    body: JSON.stringify({
      schema: APP_SERVICE_SCHEMA_VERSION,
      install_id: installId,
    }),
  });
}

export function relativeDay(offset: number) {
  return new Date(Date.now() + (offset * 24 + 8) * 3600000)
    .toISOString()
    .slice(0, 10);
}

export function createBatch() {
  return {
    schema: APP_SERVICE_SCHEMA_VERSION,
    batch_id: crypto.randomUUID(),
    install_id: crypto.randomUUID(),
    platform: "linux",
    channel: "github",
    days: [
      {
        day: relativeDay(0),
        app_version: "2.0.0",
        surfaces: ["gui"],
        users: [] as {
          key: string;
          cohort_type: string;
          cohort_year: number | null;
        }[],
        counters: [
          {
            event: "feature_loaded",
            feature: "schedule",
            route: "direct",
            result: "success",
            count: 3,
          },
        ],
        errors: [
          {
            event: "feature_failed",
            feature: "grades",
            route: "webvpn",
            error_code: "parse_error",
            error_kind: "upstream",
            retryable: false,
            count: 1,
          },
        ],
        timings: [
          {
            metric: "feature_load",
            feature: "schedule",
            route: "direct",
            bucket: "lt_1000",
            count: 2,
          },
        ],
      },
    ],
  };
}

export async function syntheticKey() {
  const bytes = new TextEncoder().encode(
    "ubaa-telemetry-user-v1:STEP-THREE-SYNTHETIC",
  );
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest), (byte) =>
    byte.toString(16).padStart(2, "0"),
  ).join("");
}
