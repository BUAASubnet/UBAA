export class RateLimit {
  private readonly windows = new Map<
    string,
    { start: number; count: number }
  >();
  constructor(
    private readonly maximum: number,
    private readonly period = 60_000,
    private readonly maxEntries = 10_000,
  ) {}
  allow(key: string): boolean {
    const now = Date.now();
    let entry = this.windows.get(key);
    if (!entry || entry.start + this.period <= now) {
      entry = { start: now, count: 0 };
      this.windows.delete(key);
      if (this.windows.size >= this.maxEntries) {
        for (const [id, window] of this.windows) {
          if (window.start + this.period <= now) {
            this.windows.delete(id);
          }
        }
      }
      if (this.windows.size >= this.maxEntries) {
        const oldest = this.windows.keys().next().value;
        if (oldest !== undefined) this.windows.delete(oldest);
      }
      this.windows.set(key, entry);
    } else {
      // 命中时刷新 Map 顺序实现真 LRU，避免活跃限流键在满员时被过早淘汰。
      this.windows.delete(key);
      this.windows.set(key, entry);
    }
    return ++entry.count <= this.maximum;
  }
}

export type RateLimiter = Pick<RateLimit, "allow">;

export class BootstrapCache {
  private readonly entries = new Map<
    string,
    { expires: number; body: string }
  >();
  constructor(
    private readonly ttlMs = 300_000,
    private readonly maxEntries = 1000,
  ) {}
  get(key: string): string | undefined {
    const entry = this.entries.get(key);
    if (!entry) return undefined;
    if (entry.expires <= Date.now()) {
      this.entries.delete(key);
      return undefined;
    }
    return entry.body;
  }
  set(key: string, body: string): void {
    // 请求版本可以无限变化，限制进程内缓存占用。
    if (this.entries.has(key)) {
      this.entries.delete(key);
    } else if (this.entries.size >= this.maxEntries) {
      const oldest = this.entries.keys().next().value;
      if (oldest !== undefined) this.entries.delete(oldest);
    }
    this.entries.set(key, {
      expires: Date.now() + this.ttlMs,
      body,
    });
  }
  clear(): void {
    this.entries.clear();
  }
}
