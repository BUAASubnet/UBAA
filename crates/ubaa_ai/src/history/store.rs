//! 账号历史和可重建的近期上下文只接收可见问答，不接收工具载荷。
use super::{AiError, VisibleMessage};
use rusqlite::{Connection, ErrorCode, OpenFlags, TransactionBehavior, config::DbConfig};
use std::{
    fs, io,
    path::{Path, PathBuf},
    time::Duration,
};

const SCHEMA_VERSION: i64 = 3;
const DB_SIDECARS: [&str; 4] = ["-wal", "-shm", "-journal", ""];

pub(super) fn path(root: &Path, alias: &str) -> Result<PathBuf, AiError> {
    if !root.is_absolute() || alias.len() != 32 || !alias.bytes().all(|b| b.is_ascii_hexdigit()) {
        return Err(AiError::Configuration);
    }
    let dir = root.join("ai");
    if !root.is_dir() || root.is_symlink() || dir.is_symlink() {
        return Err(AiError::History);
    }
    let mut builder = fs::DirBuilder::new();
    #[cfg(unix)]
    {
        use std::os::unix::fs::DirBuilderExt;
        builder.mode(0o700);
    }
    builder
        .recursive(true)
        .create(&dir)
        .map_err(|_| AiError::History)?;
    let dir_meta = fs::symlink_metadata(&dir).map_err(|_| AiError::History)?;
    if !dir_meta.is_dir() || dir_meta.file_type().is_symlink() {
        return Err(AiError::History);
    }
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        if dir_meta.permissions().mode() & 0o077 != 0 {
            fs::set_permissions(&dir, fs::Permissions::from_mode(0o700))
                .map_err(|_| AiError::History)?;
        }
    }
    Ok(dir
        .canonicalize()
        .map_err(|_| AiError::History)?
        .join(format!("{alias}.sqlite")))
}

pub(super) fn open(path: &Path, alias: &str) -> Result<Connection, AiError> {
    restrict_existing_db_files(path)?;
    let mut conn = connect(path)?;
    conn.set_db_config(DbConfig::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE, true)?;
    match verify(&mut conn, alias) {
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
    if matches!(verify(&mut conn, alias)?, Schema::Ready) {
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
    // SQLite 内置 lower 只处理 ASCII。沿用标题筛选的 Unicode 大小写语义。
    conn.create_scalar_function(
        "history_lower",
        1,
        rusqlite::functions::FunctionFlags::SQLITE_DETERMINISTIC,
        |ctx| Ok(ctx.get_raw(0).as_str()?.to_lowercase()),
    )?;
    conn.busy_timeout(Duration::from_secs(3))?;
    conn.execute_batch(
        "PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY; PRAGMA secure_delete=ON;",
    )?;
    Ok(conn)
}

enum Schema {
    Ready,
    Rejected,
    Rebuild,
}

fn verify(conn: &mut Connection, alias: &str) -> rusqlite::Result<Schema> {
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
        init_schema(&tx, alias)?;
    } else {
        let owner: String =
            tx.query_row("SELECT alias FROM history_meta WHERE id=1", [], |row| {
                row.get(0)
            })?;
        if owner != alias {
            return Ok(Schema::Rejected);
        }
        let check: String = tx.query_row("PRAGMA quick_check(1)", [], |row| row.get(0))?;
        if version != SCHEMA_VERSION || check != "ok" {
            return Ok(Schema::Rebuild);
        }
        let mut columns = tx.prepare("SELECT name FROM pragma_table_info(?1)")?;
        for (table, required) in [
            ("conversations", "id,title,updated,service,revision"),
            (
                "turns",
                "seq,conversation,prompt,answer,model_calls,local_meta",
            ),
            ("personal_memories", "id,content,updated"),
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

fn init_schema(tx: &Connection, alias: &str) -> rusqlite::Result<()> {
    tx.execute_batch("CREATE TABLE history_meta(id INTEGER PRIMARY KEY CHECK(id=1),alias TEXT NOT NULL);
            CREATE TABLE conversations(id TEXT PRIMARY KEY NOT NULL,title TEXT NOT NULL,updated INTEGER NOT NULL,
                service TEXT NOT NULL,revision INTEGER NOT NULL CHECK(revision>0));
            CREATE TABLE turns(seq INTEGER PRIMARY KEY,conversation TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                prompt TEXT NOT NULL,answer TEXT NOT NULL,model_calls INTEGER NOT NULL,local_meta TEXT NOT NULL);
            CREATE INDEX conversation_turns ON turns(conversation,seq);
            CREATE TABLE personal_memories(id TEXT PRIMARY KEY NOT NULL,content TEXT NOT NULL,updated INTEGER NOT NULL);
            CREATE INDEX personal_memories_updated ON personal_memories(updated);")?;
    tx.execute("INSERT INTO history_meta VALUES(1,?1)", [alias])?;
    tx.pragma_update(None, "user_version", SCHEMA_VERSION)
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
        conn.prepare_cached("SELECT prompt,answer FROM turns WHERE conversation=?1 ORDER BY seq")?;
    let mut rows = stmt.query([id])?;
    let mut result = Vec::new();
    while let Some(row) = rows.next()? {
        result.push((row.get(0)?, row.get(1)?));
    }
    if result.is_empty() {
        return Err(AiError::History);
    }
    Ok(result)
}
