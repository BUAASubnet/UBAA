//! 锁只覆盖授权校验和本地事务。网络期间不持有数据库连接。
use super::{
    AccountPaths, Alert, CacheError, CacheResult, Delivery, MailState, MeterState,
    NotificationGrant,
};
use crate::{
    account::AccountId,
    crypto::{AccountCipher, AccountKey, KeyDomain},
    internal::sqlite,
    session::file_safety::{
        lock_private_file, open_existing_session_file, restrict_open_file, sync_directory,
        validate_regular_file,
    },
};
use rusqlite::{Connection, OpenFlags, OptionalExtension, Transaction, params};
use serde::{Serialize, de::DeserializeOwned};
use sha2::{Digest, Sha256};
use std::{fs, io::Read, path::Path, time::Duration};
use zeroize::Zeroizing;

pub const MAX_GRANT_BYTES: usize = 1024 * 1024 + 64;

const SCHEMA: &str = "
CREATE TABLE meta(grant_generation INTEGER NOT NULL);
CREATE TABLE poll_state(source TEXT PRIMARY KEY,state_blob BLOB NOT NULL,updated_at_ms INTEGER NOT NULL);
CREATE TABLE pending_deliveries(id TEXT PRIMARY KEY,channel TEXT NOT NULL,payload_blob BLOB NOT NULL,created_at_ms INTEGER NOT NULL,delivered INTEGER NOT NULL DEFAULT 0);
CREATE TABLE pending_foreground_events(id TEXT PRIMARY KEY,source TEXT NOT NULL,payload_blob BLOB NOT NULL,created_at_ms INTEGER NOT NULL,consumed INTEGER NOT NULL DEFAULT 0);
PRAGMA user_version=1;";

pub(super) struct Store<'a> {
    paths: AccountPaths,
    grant: &'a NotificationGrant,
    expected_sealed_sha256: Option<[u8; 32]>,
    cipher: AccountCipher,
}

#[derive(Default, PartialEq, Eq, Clone)]
pub(super) struct State {
    pub mail: Option<MailState>,
    pub meter: Option<MeterState>,
}

pub(super) struct Snapshot {
    sealed: [u8; 32],
    pub state: State,
    pending: Vec<Pending>,
}

struct Pending {
    id: String,
    alert: Alert,
    deferred: bool,
}

#[derive(Serialize, serde::Deserialize)]
struct Payload {
    alert: Alert,
    deferred: bool,
}

fn lock(paths: &AccountPaths) -> CacheResult<fs::File> {
    lock_private_file(&paths.notification_grant_lock(), false).map_err(|_| CacheError::Busy)
}

impl<'a> Store<'a> {
    pub(super) fn new(
        root: &Path,
        grant: &'a NotificationGrant,
        expected_sealed_sha256: Option<[u8; 32]>,
    ) -> CacheResult<Self> {
        if grant.version != 1
            || grant.dnd_start_minutes >= 1440
            || grant.dnd_end_minutes >= 1440
            || grant.dormitory.as_ref().is_some_and(|g| !g.valid())
        {
            return Err(CacheError::InvalidInput);
        }
        let paths = AccountPaths::new(root, grant.account_id.clone());
        let key = AccountKey::from_slice(grant.notifications_db_key.as_slice())
            .map_err(|_| CacheError::InvalidInput)?;
        Ok(Self {
            paths,
            grant,
            expected_sealed_sha256,
            cipher: key.derive_cipher(KeyDomain::Notifications),
        })
    }

    fn transaction<T>(
        &self,
        initial: bool,
        work: impl FnOnce(&Transaction<'_>, [u8; 32]) -> CacheResult<T>,
    ) -> CacheResult<T> {
        if !self.paths.exists().map_err(|_| CacheError::Unavailable)? {
            return Err(CacheError::Inactive);
        }
        let _lock = lock(&self.paths)?;
        let sealed = self.sealed_digest()?;
        if self
            .expected_sealed_sha256
            .is_some_and(|expected| expected != sealed)
        {
            return Err(CacheError::Superseded);
        }
        let path = self.paths.notifications_db();
        if !initial && !path.is_file() {
            return Err(CacheError::Superseded);
        }
        sqlite::private_file(&self.paths, &path)?;
        let mut db = sqlite::open(&path, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
        sqlite::configure_wal(&db)?;
        db.busy_timeout(Duration::from_secs(3))?;
        let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
        let generation = self.grant.grant_generation;
        if initial && sqlite::needs_schema(&tx, 1)? {
            tx.execute_batch(SCHEMA)?;
            tx.execute("INSERT INTO meta VALUES (?1)", [generation.cast_signed()])?;
        } else {
            let current = tx
                .query_row("SELECT grant_generation FROM meta", [], |r| {
                    r.get::<_, i64>(0)
                })?
                .cast_unsigned();
            if current > generation || (!initial && current != generation) {
                return Err(CacheError::Superseded);
            }
            if current < generation {
                if !self.key_matches(&tx)? {
                    tx.execute_batch(
                        "DELETE FROM poll_state;
                                      DELETE FROM pending_deliveries;
                                      DELETE FROM pending_foreground_events;",
                    )?;
                }
                tx.execute(
                    "UPDATE meta SET grant_generation=?1",
                    [generation.cast_signed()],
                )?;
            }
        }
        let result = work(&tx, sealed)?;
        tx.commit()?;
        Ok(result)
    }

    fn sealed_digest(&self) -> CacheResult<[u8; 32]> {
        let file = open_existing_session_file(&self.paths.notification_grant_file())
            .map_err(|_| CacheError::Unavailable)?
            .ok_or(CacheError::Inactive)?;
        restrict_open_file(&file, "无法限制授权文件权限").map_err(|_| CacheError::Unavailable)?;
        let mut bytes = Vec::new();
        file.take(MAX_GRANT_BYTES as u64 + 1)
            .read_to_end(&mut bytes)
            .map_err(|_| CacheError::Unavailable)?;
        if bytes.len() > MAX_GRANT_BYTES {
            return Err(CacheError::InvalidInput);
        }
        Ok(Sha256::digest(&bytes).into())
    }

    // 同一代次的三张表共用密钥。升代时用一条已有密文核验，空库无需重置。
    fn key_matches(&self, tx: &Transaction<'_>) -> CacheResult<bool> {
        let mut query = tx.prepare(
            "SELECT 'poll_state',source,state_blob FROM poll_state
             UNION ALL SELECT 'pending_deliveries',id,payload_blob FROM pending_deliveries
             UNION ALL SELECT 'pending_foreground_events',id,payload_blob FROM pending_foreground_events
             LIMIT 1"
        )?;
        let mut rows = query.query([])?;
        let Some(row) = rows.next()? else {
            return Ok(true);
        };
        let aad = self.aad(&row.get::<_, String>(0)?, &row.get::<_, String>(1)?);
        Ok(self.cipher.open(&aad, &row.get::<_, Vec<u8>>(2)?).is_ok())
    }

    fn aad(&self, table: &str, key: &str) -> Vec<u8> {
        format!("{}\0{table}\0{key}", self.grant.account_id).into_bytes()
    }
    fn seal(&self, table: &str, key: &str, value: &impl Serialize) -> CacheResult<Vec<u8>> {
        let bytes = Zeroizing::new(serde_json::to_vec(value).map_err(|_| CacheError::Corrupt)?);
        self.cipher
            .seal(&self.aad(table, key), &bytes)
            .map_err(|_| CacheError::Unavailable)
    }
    fn open<T: DeserializeOwned>(&self, table: &str, key: &str, blob: &[u8]) -> CacheResult<T> {
        let bytes = self
            .cipher
            .open(&self.aad(table, key), blob)
            .map_err(|_| CacheError::Corrupt)?;
        serde_json::from_slice(&bytes).map_err(|_| CacheError::Corrupt)
    }

    fn read_state<T: DeserializeOwned>(
        &self,
        db: &Connection,
        source: &str,
    ) -> CacheResult<Option<T>> {
        db.query_row(
            "SELECT state_blob FROM poll_state WHERE source=?1",
            [source],
            |r| r.get::<_, Vec<u8>>(0),
        )
        .optional()?
        .map(|blob| self.open("poll_state", source, &blob))
        .transpose()
    }
    fn state(&self, db: &Connection) -> CacheResult<State> {
        Ok(State {
            mail: self.read_state(db, "mail")?,
            meter: self.read_state(db, "dormitory")?,
        })
    }
    fn write_state(
        &self,
        db: &Connection,
        source: &str,
        state: &impl Serialize,
        now: i64,
    ) -> CacheResult<()> {
        let blob = self.seal("poll_state", source, state)?;
        db.execute(
            "INSERT OR REPLACE INTO poll_state VALUES (?1,?2,?3)",
            params![source, blob, now],
        )?;
        Ok(())
    }

    pub(super) fn snapshot(&self) -> CacheResult<Snapshot> {
        self.transaction(true, |tx, sealed| {
            let state = self.state(tx)?;
            let mut query = tx.prepare(
                "SELECT id,payload_blob FROM pending_deliveries WHERE delivered=0 ORDER BY rowid",
            )?;
            let mut rows = query.query([])?;
            let mut pending = Vec::new();
            while let Some(row) = rows.next()? {
                let id: String = row.get(0)?;
                let Payload { alert, deferred } =
                    self.open("pending_deliveries", &id, &row.get::<_, Vec<u8>>(1)?)?;
                pending.push(Pending {
                    id,
                    alert,
                    deferred,
                });
            }
            Ok(Snapshot {
                sealed,
                state,
                pending,
            })
        })
    }

    fn insert(
        &self,
        tx: &Transaction<'_>,
        alert: Alert,
        now: i64,
        deferred: bool,
    ) -> CacheResult<Pending> {
        let id = match &alert {
            Alert::Low { source, id, .. } => {
                // 同次轮询按电表区分，避免在明文投递标识里暴露电表编号。
                let event = serde_json::to_vec(&(
                    &self.grant.account_id,
                    self.grant.grant_generation,
                    source,
                    id,
                    now,
                ))
                .map_err(|_| CacheError::Corrupt)?;
                hex::encode(Sha256::digest(event))
            }
            _ => uuid::Uuid::new_v4().to_string(),
        };
        let payload = Payload { alert, deferred };
        let blob = self.seal("pending_deliveries", &id, &payload)?;
        tx.execute(
            "INSERT INTO pending_deliveries(id,channel,payload_blob,created_at_ms)
             VALUES (?1,?2,?3,?4)",
            params![id, payload.alert.channel(), blob, now],
        )?;
        Ok(Pending {
            id,
            alert: payload.alert,
            deferred,
        })
    }
    pub(super) fn commit(
        &self,
        snapshot: Snapshot,
        next: &State,
        alerts: Vec<Alert>,
        now: i64,
        quiet: bool,
    ) -> CacheResult<Vec<Delivery>> {
        self.transaction(false, |tx, sealed| {
            // 同代次并发轮询也不能回退水位，原子替换授权后丢弃旧任务。
            if sealed != snapshot.sealed || self.state(tx)? != snapshot.state {
                return Err(CacheError::Superseded);
            }
            let mut pending = Vec::new();
            for item in snapshot.pending {
                if !tx
                    .prepare_cached("SELECT 1 FROM pending_deliveries WHERE id=?1 AND delivered=0")?
                    .exists([&item.id])?
                {
                    continue;
                }
                let valid = if item.alert.channel() == "mail" {
                    self.grant.mail.as_ref().is_some_and(|m| m.enabled)
                        && snapshot
                            .state
                            .mail
                            .as_ref()
                            .zip(next.mail.as_ref())
                            .is_some_and(|(old, new)| old.epoch == new.epoch)
                } else {
                    self.grant.dormitory.as_ref().is_some_and(|m| m.enabled)
                        && snapshot
                            .state
                            .meter
                            .as_ref()
                            .zip(next.meter.as_ref())
                            .is_some_and(|(old, new)| old.retains_alert(new, &item.alert))
                };
                if valid {
                    pending.push(item);
                } else {
                    tx.execute("DELETE FROM pending_deliveries WHERE id=?1", [item.id])?;
                }
            }
            if next.mail != snapshot.state.mail {
                if let Some(state) = &next.mail {
                    self.write_state(tx, "mail", state, now)?;
                } else {
                    tx.execute("DELETE FROM poll_state WHERE source='mail'", [])?;
                }
            }
            if next.meter != snapshot.state.meter {
                if let Some(state) = &next.meter {
                    self.write_state(tx, "dormitory", state, now)?;
                } else {
                    tx.execute("DELETE FROM poll_state WHERE source='dormitory'", [])?;
                }
            }
            let mut alerts = alerts;
            if !quiet {
                // 已返回给宿主但尚未确认的通知保留原标识，不再参与合并。
                let mut deferred = Vec::new();
                for item in pending.extract_if(.., |p| p.deferred && p.alert.count() > 0) {
                    tx.execute("DELETE FROM pending_deliveries WHERE id=?1", [item.id])?;
                    deferred.push(item.alert);
                }
                if !deferred.is_empty() {
                    deferred.append(&mut alerts);
                    alerts = deferred;
                    let count = alerts.iter().map(Alert::count).sum::<usize>();
                    if count >= 3 {
                        alerts.retain(|alert| alert.count() == 0);
                        alerts.push(Alert::Summary(count));
                    }
                }
            }
            for alert in alerts {
                pending.push(self.insert(tx, alert, now, quiet)?);
            }
            if quiet {
                return Ok(Vec::new());
            }
            Ok(pending
                .into_iter()
                .map(|item| item.alert.render(item.id, self.grant))
                .collect())
        })
    }
}

/// 确认已展示的通知，重复确认同一标识不会产生额外投递。
/// # Errors
/// 授权已撤销、代次改变或本地库不可用。
pub fn ack_deliveries(
    root: &Path,
    grant: &NotificationGrant,
    expected_sealed_sha256: Option<[u8; 32]>,
    ids: &[String],
) -> CacheResult<()> {
    Store::new(root, grant, expected_sealed_sha256)?.transaction(false, |tx, _| {
        for id in ids {
            tx.execute("DELETE FROM pending_deliveries WHERE id=?1", [id])?;
        }
        Ok(())
    })
}

/// 退登后只清除通知授权和独立通知库，保留稳定锁文件。
/// # Errors
/// 目录不安全、加锁超时或文件无法删除。
pub fn revoke_notification_storage(root: &Path, account_id: &AccountId) -> CacheResult<()> {
    let paths = AccountPaths::new(root, account_id.clone());
    if !paths.exists().map_err(|_| CacheError::Unavailable)? {
        return Ok(());
    }
    let _lock = lock(&paths)?;
    for file in [
        paths.account_dir().join("notification-grant.enc.bak"),
        paths.account_dir().join("notification-grant.enc.new"),
        paths.notification_grant_file(),
        paths.notifications_db(),
        paths.account_dir().join("notifications.sqlite-journal"),
        paths.account_dir().join("notifications.sqlite-wal"),
        paths.account_dir().join("notifications.sqlite-shm"),
    ] {
        if !validate_regular_file(&file, "通知存储文件无效").map_err(|_| CacheError::Unavailable)?
        {
            continue;
        }
        match fs::remove_file(file) {
            Ok(()) => {}
            Err(e) if e.kind() == std::io::ErrorKind::NotFound => {}
            Err(_) => return Err(CacheError::Unavailable),
        }
    }
    sync_directory(&paths.account_dir()).map_err(|_| CacheError::Unavailable)
}

#[cfg(test)]
#[test]
fn 已有通知库在读取水位前就取得写事务并启用安全删除() {
    let (root, _, g) = super::tests::setup();
    let store = Store::new(&root, &g, None).unwrap();
    store.snapshot().unwrap();
    store
        .transaction(false, |tx, _| {
            assert_eq!(
                tx.transaction_state(Some("main"))?,
                rusqlite::TransactionState::Write
            );
            for (pragma, expected) in [("busy_timeout", 3000), ("secure_delete", 1)] {
                assert_eq!(
                    tx.pragma_query_value(None, pragma, |r| r.get::<_, i64>(0))?,
                    expected
                );
            }
            Ok(())
        })
        .unwrap();
}
