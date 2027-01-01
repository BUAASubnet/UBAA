//! 目录只包含会话元数据和不可变分块引用。打开会话时才导入正文。
use super::{
    AiError, History, LocalMeta,
    sync::{self, Result},
};
use rusqlite::{Row, Transaction, params};
use serde::{Deserialize, Serialize};
use ubaa_core::{
    facade::{
        CacheError, UbaaClient,
        cloud_sync::{CHUNK_PATH, EncryptedStateSync, RootVaultKey},
    },
    sync::{
        SyncDomain::AiHistory,
        SyncDomainSummary, SyncVersion, UserDb,
        crypto::{KeyPurpose, decrypt_payload, encrypt_payload},
    },
};
use uuid::Uuid;

const CHUNK_TARGET: usize = 512 * 1024;
const MAX_CHUNK: usize = 8 * 1024 * 1024;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Conversation {
    id: String,
    title: String,
    title_version: SyncVersion,
    updated: i64,
    deletion: Option<SyncVersion>,
    chunks: Vec<ChunkRef>,
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct ChunkRef {
    chunk_id: Uuid,
    publisher: Uuid,
    docid: String,
    rev: String,
    turn_count: u32,
}

impl ChunkRef {
    fn read(r: &Row<'_>) -> rusqlite::Result<Self> {
        Ok(Self {
            chunk_id: sync::uuid(r, 0)?,
            publisher: sync::uuid(r, 1)?,
            docid: r.get(2)?,
            rev: r.get(3)?,
            turn_count: r.get(4)?,
        })
    }
    fn insert(&self, tx: &Transaction<'_>, id: &str, downloaded: bool) -> rusqlite::Result<()> {
        tx.execute(
            "INSERT INTO history_chunks(chunk_id,conversation_id,publisher,docid,rev,turn_count,downloaded,vault_id)
            VALUES(?1,?2,?3,?4,?5,?6,?7,(SELECT vault_id FROM history_meta)) ON CONFLICT(vault_id,chunk_id) DO NOTHING",
            params![
                self.chunk_id.to_string(),id,self.publisher.to_string(),self.docid,self.rev,self.turn_count,downloaded
            ],
        )?;
        Ok(())
    }
}

fn references(tx: &Transaction<'_>, id: &str, missing: bool) -> rusqlite::Result<Vec<ChunkRef>> {
    tx.prepare_cached(
        "SELECT chunk_id,publisher,docid,rev,turn_count FROM history_chunks h
        JOIN conversations c ON c.id=h.conversation_id WHERE c.id=?1 AND c.deleted_at IS NULL
        AND h.vault_id=(SELECT vault_id FROM history_meta) AND (NOT ?2 OR h.downloaded=0) ORDER BY chunk_id",
    )?
    .query_map(params![id, missing], ChunkRef::read)?
    .collect()
}

fn snapshot(history: &History) -> Result<Vec<Conversation>> {
    sync::transaction(history, |tx| {
        let mut q = tx.prepare(
            "SELECT id,unseal('conversations.title',id,title),title_updated_at,title_device_id,title_sequence,updated,
            deleted_at,deletion_device_id,deletion_sequence FROM conversations ORDER BY id",
        )?;
        Ok(q.query_map([], |r| {
            let id: String = r.get(0)?;
            Ok(Conversation {
                chunks: references(tx, &id, false)?,
                id,
                title: r.get(1)?,
                title_version: sync::version(r, 2)?,
                updated: r.get(5)?,
                deletion: r
                    .get::<_, Option<i64>>(6)?
                    .map(|_| sync::version(r, 6))
                    .transpose()?,
            })
        })?
        .collect::<rusqlite::Result<_>>()?)
    })
}

// 上传期间的追加、改名、删除必须留到下次发布。回执丢失时也用同一条件核对本机索引。
fn confirm(tx: &Transaction<'_>, c: &Conversation) -> std::result::Result<(), AiError> {
    let v = c.deletion.unwrap_or(c.title_version);
    let count = i64::try_from(c.chunks.len()).map_err(|_| AiError::History)?;
    tx.execute(
        "UPDATE conversations SET locally_modified=0
        WHERE id=?1 AND locally_modified=1 AND (deleted_at IS NOT NULL)=?2
        AND coalesce(deleted_at,title_updated_at)=?3 AND coalesce(deletion_device_id,title_device_id)=?4
        AND coalesce(deletion_sequence,title_sequence)=?5
        AND NOT EXISTS(SELECT 1 FROM turns WHERE conversation=?1 AND deleted_at IS NULL AND chunk_id IS NULL)
        AND (SELECT count(*) FROM history_chunks WHERE conversation_id=?1 AND vault_id=(SELECT vault_id FROM history_meta))=?6",
        params![
            c.id, c.deletion.is_some(), v.updated_at, v.device_id.to_string(), sync::sequence(v)?, count
        ],
    )?;
    Ok(())
}

fn merge_conversation(tx: &Transaction<'_>, c: &Conversation) -> std::result::Result<(), AiError> {
    let v = c.title_version;
    tx.execute(
        "INSERT INTO conversations(id,title,updated,service,revision,
            title_updated_at,title_device_id,title_sequence)
        VALUES(?1,seal('conversations.title',?1,?2),?3,NULL,1,?4,?5,?6) ON CONFLICT(id) DO NOTHING",
        params![
            c.id,
            c.title,
            c.updated,
            v.updated_at,
            v.device_id.to_string(),
            sync::sequence(v)?
        ],
    )?;
    // 已删除会话不能继续追加，过期索引也不能重新挂回分块。
    if let Some(d) = c.deletion {
        if tx.execute(
            "UPDATE conversations SET deleted_at=?2,deletion_device_id=?3,deletion_sequence=?4,
            locally_modified=0,service=NULL,title=seal('conversations.title',id,'')
            WHERE id=?1 AND (deleted_at IS NULL OR (deleted_at,deletion_device_id,deletion_sequence)<(?2,?3,?4))",
            params![c.id, d.updated_at, d.device_id.to_string(), sync::sequence(d)?],
        )? != 0 {
            tx.execute("DELETE FROM turns WHERE conversation=?1", [&c.id])?;
            tx.execute("DELETE FROM history_chunks WHERE conversation_id=?1", [&c.id])?;
        }
        return Ok(());
    }
    if tx.execute(
        "UPDATE conversations SET updated=max(updated,?2) WHERE id=?1 AND deleted_at IS NULL",
        params![c.id, c.updated],
    )? == 0
    {
        return Ok(());
    }
    tx.execute(
        "UPDATE conversations SET title=seal('conversations.title',id,?2),title_updated_at=?3,title_device_id=?4,title_sequence=?5
        WHERE id=?1 AND (title_updated_at,title_device_id,title_sequence)<(?3,?4,?5)",
        params![
            c.id,
            c.title,
            v.updated_at,
            v.device_id.to_string(),
            sync::sequence(v)?
        ],
    )?;
    for chunk in &c.chunks {
        chunk.insert(tx, &c.id, false)?;
    }
    Ok(())
}

fn merge(history: &History, bytes: &[u8], own: bool) -> Result<()> {
    let index: Vec<Conversation> =
        serde_json::from_slice(bytes).map_err(|_| CacheError::Corrupt)?;
    for c in &index {
        if c.id.is_empty()
            || !sync::valid(c.title_version)
            || c.updated < c.title_version.updated_at
            || c.updated == i64::MAX
            || c.deletion
                .is_some_and(|d| !sync::valid(d) || !c.chunks.is_empty())
            || c.chunks.iter().any(|r| {
                r.chunk_id.is_nil()
                    || r.publisher.is_nil()
                    || r.docid.is_empty()
                    || r.rev.is_empty()
                    || r.turn_count == 0
            })
        {
            return Err(CacheError::Corrupt.into());
        }
    }
    sync::transaction(history, |tx| {
        for c in &index {
            merge_conversation(tx, c)?;
            if own {
                confirm(tx, c)?;
            }
        }
        Ok(())
    })
}

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct ChunkTurn {
    turn_id: Uuid,
    version: SyncVersion,
    sort_order: i64,
    prompt: String,
    answer: String,
    model_calls: i64,
    local_meta: LocalMeta,
}
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Chunk {
    conversation_id: String,
    turns: Vec<ChunkTurn>,
}

fn project(meta: &mut LocalMeta) {
    for card in &mut meta.cards {
        card.link = None;
    }
}

fn next_chunk(history: &History, until: i64) -> Result<Option<Chunk>> {
    sync::transaction(history, |tx| {
        let mut q = tx.prepare(
            "SELECT conversation,turn_id,created_at,t.device_id,t.sequence,sort_order,
                   unseal('turns.prompt',turn_id,prompt),unseal('turns.answer',turn_id,answer),model_calls,unseal('turns.local_meta',turn_id,local_meta)
           FROM turns t JOIN conversations c ON c.id=t.conversation
           WHERE t.chunk_id IS NULL AND t.deleted_at IS NULL AND c.deleted_at IS NULL AND seq<=?1
           ORDER BY conversation,created_at,sort_order,turn_id",
        )?;
        let mut rows = q.query([until])?;
        let mut chunk = Chunk {
            conversation_id: String::new(),
            turns: vec![],
        };
        let mut size = 0;
        while let Some(r) = rows.next()? {
            let id: String = r.get(0)?;
            if !chunk.turns.is_empty() && chunk.conversation_id != id {
                break;
            }
            let mut local_meta = LocalMeta::decode(&r.get::<_, String>(9)?)?;
            project(&mut local_meta);
            let turn = ChunkTurn {
                turn_id: sync::uuid(r, 1)?,
                version: sync::version(r, 2)?,
                sort_order: r.get(5)?,
                prompt: r.get(6)?,
                answer: r.get(7)?,
                model_calls: r.get(8)?,
                local_meta,
            };
            size += serde_json::to_vec(&turn)
                .map_err(|_| AiError::History)?
                .len();
            if size > CHUNK_TARGET && !chunk.turns.is_empty() {
                break;
            }
            chunk.conversation_id = id;
            chunk.turns.push(turn);
        }
        Ok((!chunk.turns.is_empty()).then_some(chunk))
    })
}

fn record_chunk(history: &History, chunk: &Chunk, reference: &ChunkRef) -> Result<()> {
    sync::transaction(history, |tx| {
        let mut stamp = tx.prepare(
            "UPDATE turns SET chunk_id=?2 WHERE turn_id=?1 AND chunk_id IS NULL AND deleted_at IS NULL",
        )?;
        for t in &chunk.turns {
            if stamp.execute(params![
                t.turn_id.to_string(),
                reference.chunk_id.to_string()
            ])? == 0
            {
                return Err(AiError::Cancelled);
            }
        }
        reference.insert(tx, &chunk.conversation_id, true)?;
        Ok(())
    })
}

async fn upload_chunks(
    client: &UbaaClient,
    store: &UserDb,
    history: &History,
    rvk: &RootVaultKey,
    job: &EncryptedStateSync<'_>,
) -> Result<()> {
    let until = sync::transaction(history, |tx| {
        Ok(tx.query_row(
            "SELECT coalesce(max(seq),0) FROM turns WHERE chunk_id IS NULL AND deleted_at IS NULL",
            [],
            |r| r.get(0),
        )?)
    })?;
    if until == 0 {
        return Ok(());
    }
    let publisher = store.device_id()?;
    let (vault, key, _) = store.try_vault_identity()?.ok_or(CacheError::Superseded)?;
    job.check()?;
    let folder = if let ubaa_core::sync::FolderLocation::Found(folder) =
        client.locate_sync_folder(CHUNK_PATH, None).await?
    {
        folder
    } else {
        job.check()?;
        client.ensure_sync_folder(CHUNK_PATH).await?
    };
    while let Some(chunk) = next_chunk(history, until)? {
        let chunk_id = Uuid::new_v4();
        let name = format!("chk_{}_{}.enc", publisher.simple(), chunk_id.simple());
        let json = serde_json::to_vec(&chunk).map_err(|_| CacheError::Corrupt)?;
        if json.len() > MAX_CHUNK {
            return Err(CacheError::Capacity.into());
        }
        let bytes = encrypt_payload(
            rvk,
            KeyPurpose::Data,
            vault,
            key,
            AiHistory.slug(),
            publisher,
            &chunk_id.to_string(),
            &json,
        )?;
        if bytes.len() > ubaa_core::facade::bhpan::MAX_SYNC_MEMORY_BYTES {
            return Err(CacheError::Capacity.into());
        }
        job.check()?;
        let (docid, rev) = client
            .upload_immutable_sync_object(&folder, &name, &bytes)
            .await?;
        job.check()?;
        record_chunk(
            history,
            &chunk,
            &ChunkRef {
                chunk_id,
                publisher,
                docid,
                rev,
                turn_count: u32::try_from(chunk.turns.len()).map_err(|_| CacheError::Capacity)?,
            },
        )?;
    }
    Ok(())
}

/// 拉取会话索引，推送时先发布不可变分块，再发布本机索引。
/// # Errors
/// 账号、保险库或开关失效，索引无效，传输失败或版本冲突。
pub async fn sync_ai_history(
    client: &UbaaClient,
    sync_store: &UserDb,
    history: &History,
    rvk: &RootVaultKey,
    push: bool,
    force_republish: bool,
    now_ms: i64,
) -> Result<SyncDomainSummary> {
    let mut job = sync::begin(client, sync_store, history, AiHistory, rvk, now_ms)?;
    let vault = sync_store
        .try_vault_identity()?
        .ok_or(CacheError::Superseded)?
        .0;
    history.select_vault(vault)?;
    let device = sync_store.device_id()?;
    job.pull(push && force_republish, |publisher, bytes| {
        merge(history, bytes, publisher == device)
    })
    .await?;
    let state = sync::summary(sync_store, history, AiHistory)?;
    if push && (force_republish || state.pending_count > 0) {
        upload_chunks(client, sync_store, history, rvk, &job).await?;
        let index = snapshot(history)?;
        if !index.is_empty() {
            job.publish(
                &serde_json::to_vec(&index).map_err(|_| CacheError::Corrupt)?,
                force_republish,
            )
            .await?;
            sync::transaction(history, |tx| index.iter().try_for_each(|c| confirm(tx, c)))?;
            return sync::summary(sync_store, history, AiHistory);
        }
    }
    Ok(state)
}

fn import_chunk(history: &History, reference: &ChunkRef, chunk: Chunk) -> Result<u32> {
    sync::transaction(history, |tx| {
        let id = &chunk.conversation_id;
        if tx.execute(
            "UPDATE history_chunks SET downloaded=1 WHERE conversation_id=?1 AND chunk_id=?2 AND downloaded=0 AND vault_id=(SELECT vault_id FROM history_meta)
            AND EXISTS(SELECT 1 FROM conversations WHERE id=?1 AND deleted_at IS NULL)",
            params![id, reference.chunk_id.to_string()],
        )? == 0 {
            return Ok(0);
        }
        let mut insert = tx.prepare(
            "INSERT INTO turns(conversation,turn_id,created_at,device_id,sequence,sort_order,
            prompt,answer,model_calls,local_meta,chunk_id) VALUES(?1,?2,?3,?4,?5,?6,seal('turns.prompt',?2,?7),seal('turns.answer',?2,?8),?9,seal('turns.local_meta',?2,?10),?11)
            ON CONFLICT(turn_id) DO NOTHING")?;
        let mut added = 0u32;
        for mut turn in chunk.turns {
            project(&mut turn.local_meta);
            let meta = serde_json::to_string(&turn.local_meta).map_err(|_| AiError::History)?;
            let v = turn.version;
            if insert.execute(params![
                id,
                turn.turn_id.to_string(),
                v.updated_at,
                v.device_id.to_string(),
                sync::sequence(v)?,
                turn.sort_order,
                turn.prompt,
                turn.answer,
                turn.model_calls,
                meta,
                reference.chunk_id.to_string()
            ])? != 0
            {
                added += 1;
            }
        }
        tx.execute(
            "UPDATE conversations SET revision=revision+?2 WHERE id=?1 AND deleted_at IS NULL",
            params![id, added],
        )?;
        Ok(added)
    })
}

/// 导入指定会话缺少的分块，返回新增问答数。
/// # Errors
/// 账号、保险库或开关失效，分块认证失败、内容不匹配或无法写入。
pub async fn fetch_ai_conversation_chunks(
    client: &UbaaClient,
    sync_store: &UserDb,
    history: &History,
    rvk: &RootVaultKey,
    conversation_id: &str,
) -> Result<u32> {
    let job = sync::begin(client, sync_store, history, AiHistory, rvk, 0)?;
    let (vault, _, _) = sync_store
        .try_vault_identity()?
        .ok_or(CacheError::Superseded)?;
    history.select_vault(vault)?;
    let refs = sync::transaction(history, |tx| Ok(references(tx, conversation_id, true)?))?;
    let mut added = 0;
    for r in refs {
        job.check()?;
        let bytes = client.download_sync_object(&r.docid, &r.rev).await?;
        job.check()?;
        let raw = decrypt_payload(
            rvk,
            KeyPurpose::Data,
            vault,
            AiHistory.slug(),
            r.publisher,
            &r.chunk_id.to_string(),
            &bytes,
            MAX_CHUNK,
        )?;
        let chunk: Chunk = serde_json::from_slice(&raw).map_err(|_| CacheError::Corrupt)?;
        if chunk.conversation_id != conversation_id
            || chunk.turns.len() != r.turn_count as usize
            || chunk
                .turns
                .iter()
                .any(|t| t.turn_id.is_nil() || !sync::valid(t.version))
        {
            return Err(CacheError::Corrupt.into());
        }
        added += import_chunk(history, &r, chunk)?;
    }
    Ok(added)
}

impl History {
    /// 保险库切换时保留本机正文，解除旧分块引用，按新保险库重新发布。
    /// # Errors
    /// 账号失效或本机数据库无法写入。
    pub fn select_vault(&self, vault: Uuid) -> Result<()> {
        sync::transaction(self, |tx| {
            if tx.execute(
                "UPDATE history_meta SET vault_id=?1 WHERE vault_id<>?1",
                [vault.to_string()],
            )? != 0
            {
                tx.execute_batch(
                    "UPDATE turns SET chunk_id=NULL WHERE chunk_id IS NOT NULL;
 DELETE FROM history_chunks WHERE vault_id<>(SELECT vault_id FROM history_meta);
 DELETE FROM conversations WHERE deleted_at IS NULL
   AND NOT EXISTS(SELECT 1 FROM turns WHERE conversation=conversations.id)
   AND NOT EXISTS(SELECT 1 FROM history_chunks WHERE conversation_id=conversations.id);
 UPDATE conversations SET locally_modified=1;",
                )?;
            }
            Ok(())
        })
    }
}
