export function safeErrorFields(error: unknown): {
  errorName: string;
  code?: string;
} {
  const errorName =
    error instanceof Error && error.name ? error.name : "UnknownError";
  const rawCode =
    typeof error === "object" && error !== null && "code" in error
      ? (error as { code?: unknown }).code
      : undefined;
  const code =
    typeof rawCode === "string" &&
    (/^[0-9A-Z]{5}$/.test(rawCode) || /^[A-Z][A-Z0-9_]{1,31}$/.test(rawCode))
      ? rawCode
      : undefined;
  return code ? { errorName, code } : { errorName };
}

export function logError(
  event: string,
  error: unknown,
  context?: { method?: string; path?: string },
): void {
  const record: Record<string, string> = { event };
  if (context?.method) record.method = context.method;
  if (context?.path) record.path = context.path;
  Object.assign(record, safeErrorFields(error));
  process.stderr.write(`${JSON.stringify(record)}\n`);
}
