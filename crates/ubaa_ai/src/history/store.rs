//! 账号历史和可重建的近期上下文只接收可见问答，不接收工具载荷。
use super::{AiError, VisibleMessage};
use rusqlite::{Connection, ErrorCode, OpenFlags, TransactionBehavior, config::DbConfig};
use std::{fs, io, path::Path, time::Duration};

const SCHEMA_VERSION: i64 = 5;
const DB_SIDECARS: [&str; 4] = ["-wal", "-shm", "-journal", ""];

pub(super) fn open(path: &Path, columns: &super::Columns) -> Result<Connection, AiError> {
    restrict_existing_db_files(path)?;
    let mut conn = connect(path)?;
    conn.set_db_config(DbConfig::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, true)?;
    match verify(&mut conn, columns) {
        Ok(Schema::Ready) => {
            restrict_existing_db_files(path)?;
            restrict_file(path)?;
            conn.set_db_config(DbConfig::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, false)?;
            return Ok(conn);
        }
        Ok(Schema::Rejected) => return Err(AiError::History),
        Err(error) if error.sqlite_error_code() != Some(ErrorCode::DatabaseCorrupt) => {
            return Err(AiError::History);
        }
        Ok(Schema::Rebuild) | Err(_) => {}
    }
    drop(conn);
    backup(path)?;
    tracing::warn!("助手历史数据库损坏或结构不兼容，已备份原库，正在重建");
    let mut conn = connect(path)?;
    if matches!(verify(&mut conn, columns)?, Schema::Ready) {
        Ok(conn)
    } else {
        Err(AiError::History)
    }
}

fn restrict_existing_db_files(path: &Path) -> Result<(), AiError> {
    for suffix in DB_SIDECARS {
        let mut candidate = path.to_path_buf();
        candidate.as_mut_os_string().push(suffix);
        match fs::symlink_metadata(&candidate) {
            Ok(_) => restrict_file(&candidate)?,
            Err(error) if error.kind() == io::ErrorKind::NotFound => {}
            Err(_) => return Err(AiError::History),
        }
    }
    Ok(())
}

fn restrict_file(path: &Path) -> Result<(), AiError> {
    let meta = fs::symlink_metadata(path).map_err(|_| AiError::History)?;
    if meta.file_type().is_symlink() || !meta.is_file() {
        return Err(AiError::History);
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if meta.permissions().mode() & 0o077 != 0 {
            fs::set_permissions(path, fs::Permissions::from_mode(0o600))
                .map_err(|_| AiError::History)?;
        }
    }
    Ok(())
}

fn backup(path: &Path) -> Result<(), AiError> {
    let backup =
        path.with_added_extension(format!("corrupt.{}", chrono::Utc::now().timestamp_millis()));
    for suffix in DB_SIDECARS {
        let mut source = path.to_path_buf();
        source.as_mut_os_string().push(suffix);
        match fs::symlink_metadata(&source) {
            Ok(_) => restrict_file(&source)?,
            Err(error) if !suffix.is_empty() && error.kind() == io::ErrorKind::NotFound => {
                continue;
            }
            Err(_) => return Err(AiError::History),
        }
        let mut destination = backup.clone();
        destination.as_mut_os_string().push(suffix);
        if !matches!(
            fs::symlink_metadata(&destination),
            Err(error) if error.kind() == io::ErrorKind::NotFound
        ) {
            return Err(AiError::History);
        }
        fs::rename(source, destination).map_err(|_| AiError::History)?;
    }
    Ok(())
}

fn connect(path: &Path) -> Result<Connection, AiError> {
    let mut options = fs::OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    match options.open(path) {
        Ok(_) => (),
        Err(error) if error.kind() == io::ErrorKind::AlreadyExists => (),
        Err(_) => return Err(AiError::History),
    }
    let conn = Connection::open_with_flags(
        path,
        OpenFlags::SQLITE_OPEN_READ_WRITE | OpenFlags::SQLITE_OPEN_NOFOLLOW,
    )?;
    conn.busy_timeout(Duration::from_secs(3))?;
    conn.execute_batch(
        "PRAGMA foreign_keys=ON; PRAGMA synchronous=FULL; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA secure_delete=ON;",
    )?;
    Ok(conn)
}

enum Schema {
    Ready,
    Rejected,
    Rebuild,
}

fn verify(conn: &mut Connection, columns: &super::Columns) -> rusqlite::Result<Schema> {
    let tx = conn.transaction_with_behavior(TransactionBehavior::Immediate)?;
    let version: i64 = tx.pragma_query_value(None, "user_version", |row| row.get(0))?;
    if version > SCHEMA_VERSION {
        return Ok(Schema::Rejected);
    }
    if version == 0
        && !tx.query_row("SELECT EXISTS(SELECT 1 FROM sqlite_schema)", [], |row| {
            row.get::<_, bool>(0)
        })?
    {
        init_schema(&tx, columns)?;
    } else {
        let owner: Vec<u8> =
            tx.query_row("SELECT alias FROM history_meta WHERE id=1", [], |row| {
                row.get(0)
            })?;
        if columns.read("history_meta.alias", "1", &owner)? != columns.alias {
            return Ok(Schema::Rejected);
        }
        let check: String = tx.query_row("PRAGMA quick_check(1)", [], |row| row.get(0))?;
        if version != SCHEMA_VERSION || check != "ok" {
            return Ok(Schema::Rebuild);
        }
        let mut columns = tx.prepare("SELECT name FROM pragma_table_info(?1)")?;
        for (table, required) in [
            ("history_meta", "alias,device_id,next_sequence,vault_id"),
            (
                "conversations",
                "id,title,updated,service,revision,title_updated_at,title_device_id,title_sequence,deleted_at,deletion_device_id,deletion_sequence,locally_modified",
            ),
            (
                "history_chunks",
                "chunk_id,conversation_id,publisher,docid,rev,turn_count,downloaded,vault_id",
            ),
            (
                "turns",
                "seq,conversation,prompt,answer,model_calls,local_meta,turn_id,created_at,sort_order,device_id,sequence,deleted_at,chunk_id",
            ),
            (
                "personal_memories",
                "id,content,updated,device_id,sequence,deleted_at,locally_modified",
            ),
        ] {
            let names = columns
                .query_map([table], |row| row.get::<_, String>(0))?
                .collect::<rusqlite::Result<Vec<_>>>()?;
            if required
                .split(',')
                .any(|name| !names.iter().any(|column| column == name))
            {
                return Ok(Schema::Rebuild);
            }
        }
    }
    tx.commit()?;
    Ok(Schema::Ready)
}

fn init_schema(tx: &Connection, columns: &super::Columns) -> rusqlite::Result<()> {
    tx.execute_batch("CREATE TABLE history_meta(id INTEGER PRIMARY KEY CHECK(id=1),alias BLOB NOT NULL,device_id TEXT NOT NULL,next_sequence INTEGER NOT NULL DEFAULT 1,vault_id TEXT NOT NULL DEFAULT '');
    CREATE TABLE conversations(id TEXT PRIMARY KEY NOT NULL,title BLOB NOT NULL,updated INTEGER NOT NULL,service TEXT,revision INTEGER NOT NULL CHECK(revision>0),
    title_updated_at INTEGER NOT NULL,title_device_id TEXT NOT NULL,title_sequence INTEGER NOT NULL,deleted_at INTEGER,deletion_device_id TEXT,deletion_sequence INTEGER,locally_modified INTEGER NOT NULL DEFAULT 0);
    CREATE TABLE turns(seq INTEGER PRIMARY KEY,conversation TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
    prompt BLOB NOT NULL,answer BLOB NOT NULL,model_calls INTEGER NOT NULL,local_meta BLOB NOT NULL,
    turn_id TEXT UNIQUE NOT NULL,created_at INTEGER NOT NULL,sort_order INTEGER NOT NULL,device_id TEXT NOT NULL,sequence INTEGER NOT NULL,deleted_at INTEGER,chunk_id TEXT);
    CREATE INDEX conversation_turns ON turns(conversation,created_at,sort_order,turn_id);
    CREATE INDEX unpublished_turns ON turns(conversation,created_at,sort_order,turn_id) WHERE chunk_id IS NULL AND deleted_at IS NULL;
    CREATE TABLE personal_memories(id TEXT PRIMARY KEY NOT NULL,content BLOB NOT NULL,updated INTEGER NOT NULL,device_id TEXT NOT NULL,sequence INTEGER NOT NULL DEFAULT 1,deleted_at INTEGER,locally_modified INTEGER NOT NULL DEFAULT 0);
    CREATE INDEX personal_memories_updated ON personal_memories(updated);
    CREATE TABLE history_chunks(chunk_id TEXT NOT NULL,conversation_id TEXT NOT NULL,publisher TEXT NOT NULL,docid TEXT NOT NULL,rev TEXT NOT NULL,turn_count INTEGER NOT NULL,downloaded INTEGER NOT NULL DEFAULT 0,vault_id TEXT NOT NULL DEFAULT '',PRIMARY KEY(vault_id,chunk_id));
    CREATE INDEX conversation_chunks ON history_chunks(vault_id,conversation_id,downloaded);")?;
    tx.execute(
        "INSERT INTO history_meta(id,alias,device_id) VALUES(1,?1,?2)",
        rusqlite::params![
            columns.seal("history_meta.alias", "1", &columns.alias)?,
            uuid::Uuid::new_v4().to_string()
        ],
    )?;
    tx.pragma_update(None, "user_version", SCHEMA_VERSION)
}

pub(super) fn next_version(tx: &rusqlite::Transaction<'_>) -> rusqlite::Result<(String, i64)> {
    tx.query_row(
        "UPDATE history_meta SET next_sequence=next_sequence+1 RETURNING device_id,next_sequence-1",
        [],
        |r| Ok((r.get(0)?, r.get(1)?)),
    )
}

pub(super) fn visible_messages(
    conn: &Connection,
    id: &str,
) -> Result<Vec<VisibleMessage>, AiError> {
    Ok(messages(conn, id)?
        .into_iter()
        .flat_map(|(prompt, answer)| {
            [
                VisibleMessage::User(prompt),
                VisibleMessage::Assistant(answer),
            ]
        })
        .collect())
}

pub(super) fn messages(conn: &Connection, id: &str) -> Result<Vec<(String, String)>, AiError> {
    let mut stmt =
        conn.prepare_cached("SELECT unseal('turns.prompt',turn_id,prompt),unseal('turns.answer',turn_id,answer) FROM turns WHERE conversation=?1 AND deleted_at IS NULL ORDER BY created_at,sort_order,turn_id")?;
    let mut rows = stmt.query([id])?;
    let mut result = Vec::new();
    while let Some(row) = rows.next()? {
        result.push((row.get(0)?, row.get(1)?));
    }
    if result.is_empty()
        && !conn.query_row(
            "SELECT EXISTS(SELECT 1 FROM conversations WHERE id=?1 AND deleted_at IS NULL)",
            [id],
            |r| r.get::<_, bool>(0),
        )?
    {
        return Err(AiError::History);
    }
    Ok(result)
}
