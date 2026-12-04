-- 应用服务 PostgreSQL 格式 v1（0001_initial.sql）的迁移登记和合成任务记录。
CREATE TABLE schema_versions (name TEXT PRIMARY KEY);
INSERT INTO schema_versions VALUES ('0001_initial.sql');
CREATE TABLE job_state (job TEXT PRIMARY KEY, last_success_day TEXT NOT NULL);
INSERT INTO job_state VALUES ('synthetic_daily', '2026-01-01');
