use super::{
    SyncError,
    document::{Record, Rows, Value, Version},
};
use crate::{MemorySource, PersonalMemories};
use rusqlite::{Connection, params};
use std::collections::BTreeMap;

pub(super) fn read(conn: &Connection, mem: &PersonalMemories) -> Result<Rows, SyncError> {
    let mut values = BTreeMap::new();
    let mut chats = conn.prepare("SELECT id,title,updated FROM conversations")?;
    let mut messages =
        conn.prepare("SELECT prompt,answer FROM turns WHERE conversation=?1 ORDER BY seq")?;
    let mut chats = chats.query([])?;
    while let Some(row) = chats.next()? {
        let id: String = row.get(0)?;
        let turns = messages
            .query_map([&id], |r| Ok((r.get(0)?, r.get(1)?)))?
            .collect::<rusqlite::Result<Vec<_>>>()?;
        if turns.is_empty() {
            return Err(SyncError::Local);
        }
        values.insert(
            id,
            Value::Conversation {
                title: row.get(1)?,
                updated: row.get(2)?,
                turns,
            },
        );
    }
    for item in mem.read_in(conn, None, usize::MAX)? {
        let value = Value::Memory {
            kind: item.kind,
            study: item.study,
            topic: item.topic,
            text: item.text,
            updated: item.updated_at_ms,
        };
        if values.insert(item.id, value).is_some() {
            return Err(SyncError::Local);
        }
    }
    let mut records = Rows::new();
    let mut statement = conn.prepare("SELECT id,version,dirty FROM ai_sync_versions")?;
    let mut versions = statement.query([])?;
    while let Some(row) = versions.next()? {
        let id: String = row.get(0)?;
        let record = if let Some(value) = values.remove(&id) {
            let mut version: Version =
                serde_json::from_slice(&row.get::<_, Vec<u8>>(1)?).map_err(|_| SyncError::Local)?;
            if row.get(2)? {
                version.advance();
            }
            Record {
                version,
                value: Some(value),
            }
        } else {
            Record::deleted()
        };
        records.insert(id, record);
    }
    for (id, value) in values {
        let mut version = Version::default();
        version.advance();
        records.insert(
            id,
            Record {
                version,
                value: Some(value),
            },
        );
    }
    Ok(records)
}

pub(super) fn apply(
    conn: &Connection,
    mem: &PersonalMemories,
    local: &Rows,
    merged: &Rows,
) -> Result<usize, SyncError> {
    let mut changed = 0;
    for (id, record) in merged {
        let old = local.get(id).and_then(|r| r.value.as_ref());
        if old != record.value.as_ref() {
            replace(conn, mem, id, old, record.value.as_ref())?;
            changed += 1;
        }
        let version = serde_json::to_vec(&record.version).map_err(|_| SyncError::Local)?;
        conn.execute(
            "INSERT INTO ai_sync_versions(id,version,dirty) VALUES(?1,?2,0)
            ON CONFLICT(id) DO UPDATE SET version=excluded.version,dirty=0
            WHERE dirty OR version<>excluded.version",
            params![id, version],
        )?;
    }
    Ok(changed)
}

fn replace(
    conn: &Connection,
    mem: &PersonalMemories,
    id: &str,
    old: Option<&Value>,
    new: Option<&Value>,
) -> Result<(), SyncError> {
    match new {
        None => {
            conn.execute("DELETE FROM conversations WHERE id=?1", [id])?;
            conn.execute("DELETE FROM personal_memories WHERE id=?1", [id])?;
        }
        Some(Value::Conversation {
            title,
            updated,
            turns,
        }) => {
            if matches!(old, Some(Value::Memory { .. })) {
                return Err(SyncError::InvalidData);
            }
            // 导入不继承接收方。本机清除后再导入同一 ID，也不能复用清除前的预览版本。
            conn.execute(
                "INSERT INTO conversations(id,title,updated,service,revision) VALUES(?1,?2,?3,'',1+(random() & 0x3fffffffffffffff))
                ON CONFLICT(id) DO UPDATE SET title=excluded.title,updated=excluded.updated,service='',revision=revision+1",
                params![id, title, updated],
            )?;
            conn.execute("DELETE FROM turns WHERE conversation=?1", [id])?;
            let mut insert = conn.prepare(
                "INSERT INTO turns(conversation,prompt,answer,model_calls) VALUES(?1,?2,?3,0)",
            )?;
            for (q, a) in turns {
                insert.execute(params![id, q, a])?;
            }
        }
        Some(Value::Memory {
            kind,
            study,
            topic,
            text,
            updated,
        }) => {
            if matches!(old, Some(Value::Conversation { .. })) {
                return Err(SyncError::InvalidData);
            }
            let (labels, body) =
                mem.seal_record(id, *kind, topic, text, MemorySource::Synced, study.clone())?;
            conn.execute(
                "INSERT INTO personal_memories(id,updated,labels,body) VALUES(?1,?2,?3,?4)
                ON CONFLICT(id) DO UPDATE SET updated=excluded.updated,labels=excluded.labels,body=excluded.body",
                params![id, updated, labels, body],
            )?;
        }
    }
    Ok(())
}
