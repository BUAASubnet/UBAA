-- 高频分析查询复合索引（全部幂等创建）
CREATE INDEX IF NOT EXISTS counter_days_day_event_feature
  ON counter_days (day, event, feature);
CREATE INDEX IF NOT EXISTS error_days_day_event_feature_code
  ON error_days (day, event, feature, error_code);
CREATE INDEX IF NOT EXISTS timing_days_day_metric_feature
  ON timing_days (day, metric, feature);
CREATE INDEX IF NOT EXISTS active_days_day_platform_channel_version
  ON active_days (day, platform, channel, app_version);
