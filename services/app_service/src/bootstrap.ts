import type { IncomingHttpHeaders } from "node:http";
import {
  type BootstrapQuery,
  resolveUpdate,
  selectAnnouncements,
} from "./bootstrap_content";
import type { BootstrapCache, RateLimiter } from "./environment";
import { headerValue, type HttpResponse, INVALID_PAYLOAD } from "./request";
import { APP_SERVICE_SCHEMA_VERSION, validateBootstrapRequest } from "./schema";

export type BootstrapContent = {
  channels: unknown;
  announcements: unknown;
};

export type BootstrapDeps = {
  rateLimit: RateLimiter;
  cache: BootstrapCache;
  loadContent: () => Promise<BootstrapContent>;
};

const CACHE_HEADERS = {
  "Content-Type": "application/json",
  "Cache-Control": "public, max-age=300",
};

export async function handleBootstrap(
  searchParams: URLSearchParams,
  headers: IncomingHttpHeaders,
  deps: BootstrapDeps,
  remoteAddress?: string,
): Promise<HttpResponse> {
  const key =
    headerValue(headers, "x-real-ip")?.trim() || remoteAddress || "unknown";
  if (!deps.rateLimit.allow(key)) {
    return { status: 429 };
  }

  const params = [...searchParams];
  const query = Object.fromEntries(params);
  if (
    params.length !== 4 ||
    !validateBootstrapRequest(query) ||
    headers.cookie !== undefined ||
    headers.authorization !== undefined
  ) {
    return INVALID_PAYLOAD;
  }

  const parsed = query as BootstrapQuery;
  // 规范化编码和参数次序；缓存查找不使用原请求的 Cookie、Range 等请求头。
  const cacheKey = new URLSearchParams({
    schema: parsed.schema,
    platform: parsed.platform,
    channel: parsed.channel,
    version: parsed.version,
  }).toString();
  const cached = deps.cache.get(cacheKey);
  if (cached !== undefined) {
    return { status: 200, headers: CACHE_HEADERS, body: cached };
  }

  const content = await deps.loadContent();
  const body = JSON.stringify({
    schema: APP_SERVICE_SCHEMA_VERSION,
    update: resolveUpdate(content.channels ?? null, parsed),
    announcements: selectAnnouncements(
      content.announcements ?? null,
      parsed,
      Date.now(),
    ),
  });
  deps.cache.set(cacheKey, body);
  return { status: 200, headers: CACHE_HEADERS, body };
}
