CREATE TABLE sync_meta (
    id INTEGER PRIMARY KEY CHECK(id=1),
    schema_version INTEGER NOT NULL,
    account_alias TEXT NOT NULL,
    active INTEGER NOT NULL CHECK(active IN (0,1)),
    device_id TEXT NOT NULL,
    next_sequence INTEGER NOT NULL CHECK(next_sequence>0),
    master_enabled INTEGER NOT NULL DEFAULT 0,
    vault_id TEXT,
    key_id TEXT,
    key_version INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE sync_domains (
    domain TEXT PRIMARY KEY,
    enabled INTEGER NOT NULL DEFAULT 1,
    last_synced_at INTEGER,
    folder_docid TEXT,
    last_dir_rev TEXT,
    own_docid TEXT,
    own_rev TEXT,
    stray_count INTEGER NOT NULL DEFAULT 0
);
CREATE TABLE sync_remote_cursors (
    domain TEXT NOT NULL,
    device_id TEXT NOT NULL,
    publication INTEGER NOT NULL,
    docid TEXT NOT NULL,
    rev TEXT NOT NULL,
    sha256 BLOB,
    PRIMARY KEY (domain,device_id)
);
CREATE TABLE account_values (
    domain TEXT NOT NULL,
    key TEXT NOT NULL,
    value_json BLOB,
    observed_at INTEGER NOT NULL,
    device_id TEXT NOT NULL,
    sequence INTEGER NOT NULL,
    locally_modified INTEGER NOT NULL DEFAULT 0,
    PRIMARY KEY (domain,key)
);
CREATE TABLE sync_pending (
    domain TEXT PRIMARY KEY,
    attempt TEXT NOT NULL,
    target_docid TEXT,
    expected_rev TEXT,
    base_rev TEXT,
    payload_sha256 BLOB NOT NULL,
    created_at INTEGER NOT NULL
);

CREATE TABLE account_meta(key TEXT PRIMARY KEY, value TEXT NOT NULL);
INSERT INTO account_meta VALUES('mail_binding_epoch','0');
CREATE TABLE grade_baselines(degree TEXT NOT NULL,term TEXT NOT NULL,body BLOB NOT NULL,PRIMARY KEY(degree,term));
