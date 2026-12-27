ALTER TABLE error_samples
  ADD COLUMN IF NOT EXISTS platform TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS channel TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS error_kind TEXT NOT NULL DEFAULT '',
  ADD COLUMN IF NOT EXISTS retryable INTEGER NOT NULL DEFAULT 0,
  ADD COLUMN IF NOT EXISTS sample_count INTEGER NOT NULL DEFAULT 1,
  ADD COLUMN IF NOT EXISTS updated_at TEXT NOT NULL DEFAULT '';

CREATE INDEX IF NOT EXISTS minute_counts_event_time ON minute_counts (event, minute_at);

UPDATE active_days AS named
SET surface_mask = named.surface_mask | anonymous.surface_mask
FROM active_days AS anonymous
WHERE named.user_key <> '' AND anonymous.user_key = ''
  AND (named.day, named.install_id, named.app_version)
    = (anonymous.day, anonymous.install_id, anonymous.app_version);

DELETE FROM active_days AS anonymous
WHERE anonymous.user_key = '' AND EXISTS (
  SELECT 1 FROM active_days AS named
  WHERE named.user_key <> ''
    AND (named.day, named.install_id, named.app_version)
      = (anonymous.day, anonymous.install_id, anonymous.app_version)
);

-- 同一来源可能有多种错误分类。累加全部计数，分类和重试标记取次数最多的同一条明细。
-- 仅扫描与 error_samples 匹配的 error_days 且强制 MATERIALIZED，避免新列无统计信息时退化为 Nested Loop。
WITH matched AS (
  SELECT e.day, e.install_id, e.app_version, e.event, e.feature, e.route, e.error_code, e.source,
         e.platform, e.channel, e.error_kind, e.retryable, e.count
  FROM error_days AS e
  WHERE EXISTS (
    SELECT 1 FROM error_samples AS s
    WHERE s.day = e.day AND s.install_id = e.install_id AND s.app_version = e.app_version
      AND s.event = e.event AND s.feature = e.feature AND s.route = e.route
      AND s.error_code = e.error_code AND s.source = e.source
  )
),
history AS MATERIALIZED (
  SELECT day, install_id, app_version, event, feature, route, error_code, source,
         platform, channel, error_kind, retryable, sample_count
  FROM (
    SELECT day, install_id, app_version, event, feature, route, error_code, source,
           platform, channel, error_kind, retryable,
           SUM(count) OVER sample AS sample_count,
           ROW_NUMBER() OVER (sample ORDER BY count DESC, error_kind, retryable) AS position
    FROM matched
    WINDOW sample AS (PARTITION BY day, install_id, app_version, event, feature, route, error_code, source)
  ) AS ranked
  WHERE position = 1
)
UPDATE error_samples AS s
SET platform = h.platform, channel = h.channel, error_kind = h.error_kind,
    retryable = h.retryable, sample_count = h.sample_count
FROM history AS h
WHERE s.sample_count = 1 AND s.platform = ''
  AND s.day = h.day AND s.install_id = h.install_id AND s.app_version = h.app_version
  AND s.event = h.event AND s.feature = h.feature AND s.route = h.route
  AND s.error_code = h.error_code AND s.source = h.source;

DELETE FROM active_daily WHERE day >= to_char(now() AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD');
DELETE FROM counter_daily WHERE day >= to_char(now() AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD');
DELETE FROM error_daily WHERE day >= to_char(now() AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD');
DELETE FROM timing_daily WHERE day >= to_char(now() AT TIME ZONE 'Asia/Shanghai', 'YYYY-MM-DD');

UPDATE job_state
SET last_success_day = to_char((now() AT TIME ZONE 'Asia/Shanghai')::date - 14, 'YYYY-MM-DD')
WHERE job = 'aggregate'
  AND last_success_day > to_char((now() AT TIME ZONE 'Asia/Shanghai')::date - 14, 'YYYY-MM-DD');
