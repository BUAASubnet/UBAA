import type { IncomingHttpHeaders, IncomingMessage } from "node:http";
import { isTelemetryBodySizeAllowed } from "./schema";

export type HttpResponse = {
  status: number;
  headers?: Record<string, string>;
  body?: string;
};

export const INVALID_PAYLOAD: HttpResponse = {
  status: 400,
  headers: { "Content-Type": "application/json" },
  body: JSON.stringify("invalid_payload"),
};

export function headerValue(
  headers: IncomingHttpHeaders,
  name: string,
): string | undefined {
  const value = headers[name.toLowerCase()];
  if (value === undefined) return undefined;
  return Array.isArray(value) ? value.join(", ") : value;
}

/** 仅用于进程内内存限流，禁止写入日志或落库。 */
export function clientIp(req: IncomingMessage): string {
  const realIp = headerValue(req.headers, "x-real-ip")?.trim();
  return realIp || req.socket?.remoteAddress || "unknown";
}

export type JsonResult =
  { ok: true; value: unknown } | { ok: false; response: HttpResponse };

export async function readJson(req: IncomingMessage): Promise<JsonResult> {
  const type = headerValue(req.headers, "content-type")?.split(";", 1)[0];
  if (type?.trim().toLowerCase() !== "application/json") {
    return { ok: false, response: { status: 415 } };
  }
  if (
    req.headers.cookie !== undefined ||
    req.headers.authorization !== undefined
  ) {
    return { ok: false, response: INVALID_PAYLOAD };
  }
  const rawLength = headerValue(req.headers, "content-length");
  if (
    rawLength !== undefined &&
    !isTelemetryBodySizeAllowed(Number(rawLength))
  ) {
    return {
      ok: false,
      response: { status: 413, headers: { Connection: "close" } },
    };
  }

  const chunks: Uint8Array[] = [];
  let size = 0;
  for await (const chunk of req) {
    const bytes =
      typeof chunk === "string" ? Buffer.from(chunk) : (chunk as Uint8Array);
    size += bytes.byteLength;
    if (!isTelemetryBodySizeAllowed(size)) {
      return {
        ok: false,
        response: { status: 413, headers: { Connection: "close" } },
      };
    }
    chunks.push(bytes);
  }
  if (size === 0) return { ok: false, response: INVALID_PAYLOAD };

  const bytes = Buffer.concat(chunks, size);
  try {
    return {
      ok: true,
      value: JSON.parse(
        new TextDecoder("utf-8", { fatal: true, ignoreBOM: false }).decode(
          bytes,
        ),
      ),
    };
  } catch {
    return { ok: false, response: INVALID_PAYLOAD };
  }
}
