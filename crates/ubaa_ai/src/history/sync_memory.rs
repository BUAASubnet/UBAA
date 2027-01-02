//! 每台设备发布完整记忆快照，缺少某条记录不表示删除。
use super::{
    History,
    sync::{self, Result},
};
use rusqlite::params;
use serde::{Deserialize, Serialize};
use ubaa_core::{
    facade::{CacheError, UbaaClient, cloud_sync::RootVaultKey},
    sync::{SyncDomain::AiMemory, SyncDomainSummary, SyncVersion, UserDb},
};

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Memory {
    id: String,
    content: String,
    version: SyncVersion,
    deleted_at: Option<i64>,
}

fn snapshot(history: &History) -> Result<Vec<Memory>> {
    sync::transaction(history, |tx| {
        let mut q = tx.prepare(
            "SELECT id,unseal('personal_memories.content',id,content),updated,device_id,sequence,deleted_at FROM personal_memories ORDER BY id",
        )?;
        Ok(q.query_map([], |r| {
            Ok(Memory {
                id: r.get(0)?,
                content: r.get(1)?,
                version: sync::version(r, 2)?,
                deleted_at: r.get(5)?,
            })
        })?
        .collect::<rusqlite::Result<_>>()?)
    })
}

fn merge(history: &History, entries: &[Memory], own: bool) -> Result<()> {
    if entries.iter().any(|m| {
        !sync::valid(m.version)
            || m.id.is_empty()
            || (m.deleted_at.is_none() && m.content.trim().is_empty())
    }) {
        return Err(CacheError::Corrupt.into());
    }
    sync::transaction(history, |tx| {
        let mut put = tx.prepare(
            "INSERT INTO personal_memories(id,content,updated,device_id,sequence,deleted_at)
            VALUES(?1,seal('personal_memories.content',?1,?2),?3,?4,?5,?6)
            ON CONFLICT(id) DO UPDATE SET content=excluded.content,updated=excluded.updated,
                device_id=excluded.device_id,sequence=excluded.sequence,deleted_at=excluded.deleted_at,locally_modified=0
            WHERE (updated,device_id,sequence)<(?3,?4,?5)")?;
        for m in entries {
            let v = m.version;
            let content = if m.deleted_at.is_some() {
                ""
            } else {
                &m.content
            };
            put.execute(params![
                m.id,
                content,
                v.updated_at,
                v.device_id.to_string(),
                sync::sequence(v)?,
                m.deleted_at
            ])?;
        }
        if own {
            confirm(tx, entries)?;
        }
        Ok(())
    })
}

/// 拉取个人记忆，按需发布本机修改。
/// # Errors
/// 同步未启用、账号或密钥失效、数据无效、版本冲突或传输失败。
pub async fn sync_ai_memories(
    client: &UbaaClient,
    sync_store: &UserDb,
    history: &History,
    rvk: &RootVaultKey,
    push: bool,
    force_republish: bool,
    now_ms: i64,
) -> Result<SyncDomainSummary> {
    let mut job = sync::begin(client, sync_store, history, AiMemory, rvk, now_ms)?;
    let device = sync_store.device_id()?;
    job.pull(push && force_republish, |publisher, bytes| {
        let entries: Vec<Memory> =
            serde_json::from_slice(bytes).map_err(|_| CacheError::Corrupt)?;
        merge(history, &entries, publisher == device)
    })
    .await?;
    let state = sync::summary(sync_store, history, AiMemory)?;
    if push && (force_republish || state.pending_count > 0) {
        let entries = snapshot(history)?;
        if !entries.is_empty() {
            job.publish(
                &serde_json::to_vec(&entries).map_err(|_| CacheError::Corrupt)?,
                force_republish,
            )
            .await?;
            sync::transaction(history, |tx| confirm(tx, &entries))?;
            return sync::summary(sync_store, history, AiMemory);
        }
    }
    Ok(state)
}

fn confirm(
    tx: &rusqlite::Transaction<'_>,
    entries: &[Memory],
) -> std::result::Result<(), super::AiError> {
    let mut confirm = tx.prepare(
        "UPDATE personal_memories SET locally_modified=0
            WHERE id=?1 AND updated=?2 AND device_id=?3 AND sequence=?4 AND locally_modified=1",
    )?;
    for m in entries {
        let v = m.version;
        confirm.execute(params![
            m.id,
            v.updated_at,
            v.device_id.to_string(),
            sync::sequence(v)?
        ])?;
    }
    Ok(())
}
