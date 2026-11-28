-- 本机日程 SQLite 格式 v2，行正文为固定 JSON。
PRAGMA user_version = 2;
CREATE TABLE agenda_meta(id INTEGER PRIMARY KEY CHECK(id=1),schema_version INTEGER NOT NULL,account_alias TEXT NOT NULL,active INTEGER NOT NULL CHECK(active IN (0,1)));
CREATE TABLE agenda_items(id TEXT PRIMARY KEY NOT NULL,body TEXT NOT NULL);
CREATE TABLE agenda_overlays(key TEXT PRIMARY KEY NOT NULL,body TEXT NOT NULL);
INSERT INTO agenda_meta VALUES(1,2,'00000000000000000000000000000001',1);
INSERT INTO agenda_items VALUES('22222222-2222-4222-8222-222222222222','{"id":"22222222-2222-4222-8222-222222222222","content":{"kind":"event","title":"合成日程","location":null,"notes":null,"color":null,"start":{"datetime":"2026-01-31T09:00:00+08:00","timezone":"Asia/Shanghai"},"end":{"datetime":"2026-01-31T10:00:00+08:00","timezone":"Asia/Shanghai"},"all_day":false,"due":null},"rrule":"FREQ=DAILY;COUNT=3","exdates":[{"datetime":"2026-02-01T09:00:00+08:00","timezone":"Asia/Shanghai"}],"overrides":{},"completions":{},"created_at":{"datetime":"2026-01-01T00:00:00+08:00","timezone":"Asia/Shanghai"},"updated_at":{"datetime":"2026-01-01T00:00:00+08:00","timezone":"Asia/Shanghai"},"deleted_at":null,"locally_modified":true}');
INSERT INTO agenda_overlays VALUES('["spoc","legacy-task"]','{"key":{"source":"spoc","upstream_id":"legacy-task"},"completed_at":null,"completion_override":true,"hidden":true,"note":"已有schema2备注","updated_at":{"datetime":"2026-01-01T00:00:00+08:00","timezone":"Asia/Shanghai"},"deleted_at":null,"locally_modified":true}');
