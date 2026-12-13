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

// 分支可能在本次合并或别的设备上产生。先搬走本机轮次，以免按 ID 顺序先替换了原对话。
fn move_local_branches(conn: &Connection, local: &Rows, merged: &Rows) -> Result<(), SyncError> {
    for (id, old) in local {
        if !matches!(old.value, Some(Value::Conversation { .. })) {
            continue;
        }
        let copy = old.version.head.simple().to_string();
        if local.contains_key(&copy)
            || !merged
                .get(id)
                .is_some_and(|r| r.value.is_some() && r.value != old.value)
        {
            continue;
        }
        let Some(branch) = merged.get(&copy) else {
            continue;
        };
        if !matches!(branch.value, Some(Value::Conversation { .. }))
            || !branch.version.covers(&old.version)
        {
            continue;
        }
        conn.execute(
            "INSERT INTO conversations(id,title,updated,service,revision)
             SELECT ?2,title,updated,'',1+(random() & 0x3fffffffffffffff) FROM conversations WHERE id=?1",
            params![id, copy],
        )?;
        conn.execute(
            "UPDATE turns SET conversation=?2 WHERE conversation=?1",
            params![id, copy],
        )?;
    }
    Ok(())
}

// 快照只有有序问答，没有轮次 ID。只承认同一分支从头连续相同的轮次。
fn merge_turns(conn: &Connection, id: &str, turns: &[(String, String)]) -> Result<(), SyncError> {
    let mut kept = 0;
    let mut last = 0;
    let mut masks = Vec::new();
    let mut stmt =
        conn.prepare("SELECT seq,prompt,answer FROM turns WHERE conversation=?1 ORDER BY seq")?;
    let mut rows = stmt.query([id])?;
    while let Some(row) = rows.next()? {
        let Some((q, a)) = turns.get(kept) else { break };
        let seq = row.get::<_, i64>(0)?;
        let prompt = row.get::<_, String>(1)?;
        let answer = row.get::<_, String>(2)?;
        if &prompt != q || &answer != a {
            if super::super::input::history_text(&prompt) != *q
                || super::super::input::history_text(&answer) != *a
            {
                break;
            }
            masks.push((seq, q, a));
        }
        kept += 1;
        last = seq;
    }
    drop(rows);
    for (seq, q, a) in masks {
        conn.execute(
            "UPDATE turns SET prompt=?2,answer=?3 WHERE seq=?1",
            params![seq, q, a],
        )?;
        conn.execute("DELETE FROM rig_context WHERE turn=?1", [seq])?;
    }
    conn.execute(
        "DELETE FROM turns WHERE conversation=?1 AND seq>?2",
        params![id, last],
    )?;
    let mut insert = conn
        .prepare("INSERT INTO turns(conversation,prompt,answer,model_calls) VALUES(?1,?2,?3,0)")?;
    for (q, a) in &turns[kept..] {
        insert.execute(params![id, q, a])?;
    }
    super::super::session::prune(conn, id)?;
    Ok(())
}

pub(super) fn apply(
    conn: &Connection,
    mem: &PersonalMemories,
    local: &Rows,
    merged: &Rows,
) -> Result<usize, SyncError> {
    move_local_branches(conn, local, merged)?;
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
            merge_turns(conn, id, turns)?;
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
