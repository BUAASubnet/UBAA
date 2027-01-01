use super::{SyncState, device, integer};
use crate::{
    cache::{CacheError, CacheResult},
    sync::{FolderCursor, RemoteCursor},
};
use rusqlite::{Transaction, params};

pub(crate) fn migrate(tx: &Transaction<'_>) -> CacheResult<()> {
    tx.execute_batch(
        "ALTER TABLE agenda_sync_meta ADD COLUMN last_synced_at INTEGER;
        ALTER TABLE agenda_sync_meta ADD COLUMN folder_docid TEXT;
        ALTER TABLE agenda_sync_meta ADD COLUMN last_dir_rev TEXT;
        CREATE TABLE agenda_sync_cursors(device_id TEXT PRIMARY KEY, publication INTEGER NOT NULL,
            docid TEXT NOT NULL, rev TEXT NOT NULL, sha256 BLOB);",
    )?;
    Ok(())
}

pub(super) fn load(tx: &Transaction<'_>, state: &mut SyncState) -> CacheResult<()> {
    let (time, folder, rev): (Option<i64>, Option<String>, Option<String>) = tx.query_row(
        "SELECT last_synced_at,folder_docid,last_dir_rev FROM agenda_sync_meta WHERE id=1",
        [],
        |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?)),
    )?;
    state.last_synced_at = time;
    state.folder = match (folder, rev) {
        (None, None) => None,
        (Some(docid), Some(dir_rev)) if !docid.is_empty() && !dir_rev.is_empty() => {
            Some(FolderCursor { docid, dir_rev })
        }
        _ => return Err(CacheError::Corrupt),
    };
    let mut stmt =
        tx.prepare("SELECT device_id,publication,docid,rev,sha256 FROM agenda_sync_cursors")?;
    let mut rows = stmt.query([])?;
    while let Some(row) = rows.next()? {
        let device_id = device(&row.get::<_, String>(0)?)?;
        let cursor = RemoteCursor {
            device_id,
            publication: u64::try_from(row.get::<_, i64>(1)?).map_err(|_| CacheError::Corrupt)?,
            docid: row.get(2)?,
            rev: row.get(3)?,
            sha256: row.get(4)?,
        };
        if cursor.publication == 0 || cursor.docid.is_empty() || cursor.rev.is_empty() {
            return Err(CacheError::Corrupt);
        }
        state.remote_cursors.insert(device_id, cursor);
    }
    Ok(())
}

pub(super) fn save(tx: &Transaction<'_>, before: &SyncState, after: &SyncState) -> CacheResult<()> {
    if before.last_synced_at != after.last_synced_at || before.folder != after.folder {
        let folder = after.folder.as_ref();
        tx.execute("UPDATE agenda_sync_meta SET last_synced_at=?1,folder_docid=?2,last_dir_rev=?3 WHERE id=1",
            params![after.last_synced_at,folder.map(|f| &f.docid),folder.map(|f| &f.dir_rev)])?;
    }
    for id in before
        .remote_cursors
        .keys()
        .filter(|id| !after.remote_cursors.contains_key(id))
    {
        tx.execute(
            "DELETE FROM agenda_sync_cursors WHERE device_id=?1",
            [id.to_string()],
        )?;
    }
    for (id, c) in &after.remote_cursors {
        if before.remote_cursors.get(id) != Some(c) {
            tx.execute(
                "INSERT INTO agenda_sync_cursors VALUES(?1,?2,?3,?4,?5)
                ON CONFLICT(device_id) DO UPDATE SET publication=excluded.publication,
                docid=excluded.docid,rev=excluded.rev,sha256=excluded.sha256",
                params![
                    id.to_string(),
                    integer(c.publication)?,
                    c.docid,
                    c.rev,
                    c.sha256
                ],
            )?;
        }
    }
    Ok(())
}
