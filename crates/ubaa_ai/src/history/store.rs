//! 账号历史和可重建的近期上下文只接收可见问答，不接收工具载荷。
use super::{AiError, VisibleMessage};
use rusqlite::{Connection, OpenFlags};
use std::{
    fs, io,
    path::{Path, PathBuf},
};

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
    Ok(dir
        .canonicalize()
        .map_err(|_| AiError::History)?
        .join(format!("{alias}.sqlite")))
}

pub(super) fn open(path: &Path, alias: &str) -> Result<Connection, AiError> {
    let mut options = fs::OpenOptions::new();
    options.create_new(true).write(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let created = match options.open(path) {
        Ok(_) => true,
        Err(e) if e.kind() == io::ErrorKind::AlreadyExists => false,
        Err(_) => return Err(AiError::History),
    };
    let mut conn = Connection::open_with_flags(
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
    conn.execute_batch(
        "PRAGMA foreign_keys=ON; PRAGMA trusted_schema=OFF; PRAGMA temp_store=MEMORY;",
    )?;
    if created {
        let tx = conn.transaction()?;
        tx.execute_batch("CREATE TABLE history_meta(id INTEGER PRIMARY KEY CHECK(id=1),alias TEXT NOT NULL);
            CREATE TABLE conversations(id TEXT PRIMARY KEY NOT NULL,title TEXT NOT NULL,updated INTEGER NOT NULL,
                service TEXT NOT NULL,revision INTEGER NOT NULL CHECK(revision>0));
            CREATE TABLE turns(seq INTEGER PRIMARY KEY,conversation TEXT NOT NULL REFERENCES conversations(id) ON DELETE CASCADE,
                prompt TEXT NOT NULL,answer TEXT NOT NULL,model_calls INTEGER NOT NULL,local_meta TEXT NOT NULL);
            CREATE INDEX conversation_turns ON turns(conversation,seq);
            CREATE TABLE personal_memories(id TEXT PRIMARY KEY NOT NULL,content TEXT NOT NULL,updated INTEGER NOT NULL);
            CREATE INDEX personal_memories_updated ON personal_memories(updated);
            PRAGMA user_version=3;")?;
        tx.execute("INSERT INTO history_meta VALUES(1,?1)", [alias])?;
        tx.commit()?;
    } else {
        let version: i64 = conn.pragma_query_value(None, "user_version", |r| r.get(0))?;
        if version != 3 {
            return Err(AiError::History);
        }
        let owner: String =
            conn.query_row("SELECT alias FROM history_meta WHERE id=1", [], |r| {
                r.get(0)
            })?;
        if owner != alias {
            return Err(AiError::History);
        }
        conn.prepare("SELECT id,title,updated,service,revision FROM conversations")?;
        conn.prepare("SELECT seq,conversation,prompt,answer,model_calls,local_meta FROM turns")?;
        conn.prepare("SELECT id,content,updated FROM personal_memories")?;
    }
    Ok(conn)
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
