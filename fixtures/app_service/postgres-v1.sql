-- 应用服务 PostgreSQL 格式 v1（0001_initial.sql）的最小表结构、迁移登记和合成任务记录。
CREATE TABLE schema_versions (name TEXT PRIMARY KEY);
INSERT INTO schema_versions VALUES ('0001_initial.sql');

CREATE TABLE batches (
  batch_id TEXT PRIMARY KEY,
  nonce TEXT NOT NULL,
  received_at TEXT NOT NULL
);

CREATE TABLE erased_installs (
  install_id TEXT PRIMARY KEY,
  erased_at TEXT NOT NULL
);

CREATE TABLE active_days (
  day TEXT NOT NULL,
  install_id TEXT NOT NULL,
  user_key TEXT NOT NULL,
  app_version TEXT NOT NULL,
  platform TEXT NOT NULL,
  channel TEXT NOT NULL,
  cohort_type TEXT NOT NULL,
  cohort_year TEXT NOT NULL,
  surface_mask INTEGER NOT NULL,
  PRIMARY KEY (day, install_id, user_key, app_version)
);

CREATE TABLE counter_days (
  day TEXT NOT NULL,
  install_id TEXT NOT NULL,
  app_version TEXT NOT NULL,
  event TEXT NOT NULL,
  feature TEXT NOT NULL,
  route TEXT NOT NULL,
  result TEXT NOT NULL,
  platform TEXT NOT NULL,
  channel TEXT NOT NULL,
  count INTEGER NOT NULL,
  PRIMARY KEY (day, install_id, app_version, event, feature, route, result)
);

CREATE TABLE error_days (
  day TEXT NOT NULL,
  install_id TEXT NOT NULL,
  app_version TEXT NOT NULL,
  event TEXT NOT NULL,
  feature TEXT NOT NULL,
  route TEXT NOT NULL,
  error_code TEXT NOT NULL,
  error_kind TEXT NOT NULL,
  retryable INTEGER NOT NULL,
  source TEXT NOT NULL,
  platform TEXT NOT NULL,
  channel TEXT NOT NULL,
  count INTEGER NOT NULL,
  PRIMARY KEY (day, install_id, app_version, event, feature, route, error_code, error_kind, retryable, source)
);

CREATE TABLE timing_days (
  day TEXT NOT NULL,
  install_id TEXT NOT NULL,
  app_version TEXT NOT NULL,
  metric TEXT NOT NULL,
  feature TEXT NOT NULL,
  route TEXT NOT NULL,
  bucket TEXT NOT NULL,
  platform TEXT NOT NULL,
  channel TEXT NOT NULL,
  count INTEGER NOT NULL,
  PRIMARY KEY (day, install_id, app_version, metric, feature, route, bucket)
);

CREATE TABLE active_daily (
  day TEXT NOT NULL,
  dimension TEXT NOT NULL,
  value TEXT NOT NULL,
  users INTEGER NOT NULL,
  devices INTEGER NOT NULL,
  PRIMARY KEY (day, dimension, value)
);

CREATE TABLE active_monthly (
  month TEXT NOT NULL,
  dimension TEXT NOT NULL,
  value TEXT NOT NULL,
  users INTEGER NOT NULL,
  devices INTEGER NOT NULL,
  PRIMARY KEY (month, dimension, value)
);

CREATE TABLE counter_daily (
  day TEXT NOT NULL,
  app_version TEXT NOT NULL,
  event TEXT NOT NULL,
  feature TEXT NOT NULL,
  route TEXT NOT NULL,
  result TEXT NOT NULL,
  count INTEGER NOT NULL,
  devices INTEGER NOT NULL,
  PRIMARY KEY (day, app_version, event, feature, route, result)
);

CREATE TABLE error_daily (
  day TEXT NOT NULL,
  app_version TEXT NOT NULL,
  event TEXT NOT NULL,
  feature TEXT NOT NULL,
  route TEXT NOT NULL,
  error_code TEXT NOT NULL,
  error_kind TEXT NOT NULL,
  retryable INTEGER NOT NULL,
  source TEXT NOT NULL,
  count INTEGER NOT NULL,
  devices INTEGER NOT NULL,
  PRIMARY KEY (day, app_version, event, feature, route, error_code, error_kind, retryable, source)
);

CREATE TABLE timing_daily (
  day TEXT NOT NULL,
  app_version TEXT NOT NULL,
  metric TEXT NOT NULL,
  feature TEXT NOT NULL,
  route TEXT NOT NULL,
  bucket TEXT NOT NULL,
  count INTEGER NOT NULL,
  devices INTEGER NOT NULL,
  PRIMARY KEY (day, app_version, metric, feature, route, bucket)
);

CREATE TABLE job_state (job TEXT PRIMARY KEY, last_success_day TEXT NOT NULL);
INSERT INTO job_state VALUES ('synthetic_daily', '2026-01-01');
