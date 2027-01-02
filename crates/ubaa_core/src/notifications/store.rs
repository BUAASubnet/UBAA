//! 锁只覆盖授权校验和本地事务。网络期间不持有数据库连接。
use super::sso::{GradeEvent, SsoState};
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
    pub sso: SsoState,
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
            || grant.grant_generation > i64::MAX as u64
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
        if sqlite::needs_schema(&tx, 1)? {
            if !initial {
                return Err(CacheError::Superseded);
            }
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
            sso: SsoState {
                auth: self.read_state(db, "sso_auth")?,
                session: self.read_state(db, "sso_session")?,
                grades: self.read_state(db, "grades")?,
                spoc: self.read_state(db, "spoc")?,
                judge: self.read_state(db, "judge")?,
            },
        })
    }
    fn update<T: Serialize + PartialEq>(
        &self,
        db: &Connection,
        source: &str,
        old: Option<&T>,
        next: Option<&T>,
        now: i64,
    ) -> CacheResult<()> {
        if next != old {
            self.write_state(db, source, next, now)?;
        }
        Ok(())
    }
    fn write_state(
        &self,
        db: &Connection,
        source: &str,
        state: Option<&impl Serialize>,
        now: i64,
    ) -> CacheResult<()> {
        let Some(state) = state else {
            db.execute("DELETE FROM poll_state WHERE source=?1", [source])?;
            return Ok(());
        };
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
    fn retains(&self, alert: &Alert, old: &State, next: &State) -> bool {
        match alert {
            Alert::Grades => next.sso.grades.is_some(),
            Alert::Homework { judge: true, .. } => next.sso.judge.is_some(),
            Alert::Homework { judge: false, .. } => next.sso.spoc.is_some(),
            Alert::SsoPaused => {
                self.grant
                    .sso
                    .as_ref()
                    .is_some_and(|g| g.enabled && (g.grades_enabled || g.coursework_enabled))
                    && old
                        .sso
                        .auth
                        .as_ref()
                        .zip(next.sso.auth.as_ref())
                        .is_some_and(|(a, b)| {
                            a.credential_hash == b.credential_hash && b.circuit_notified
                        })
            }
            Alert::Low { .. } | Alert::Expired => {
                self.grant.dormitory.as_ref().is_some_and(|m| m.enabled)
                    && old
                        .meter
                        .as_ref()
                        .zip(next.meter.as_ref())
                        .is_some_and(|(a, b)| a.retains_alert(b, alert))
            }
            _ => {
                self.grant.mail.as_ref().is_some_and(|m| m.enabled)
                    && old
                        .mail
                        .as_ref()
                        .zip(next.mail.as_ref())
                        .is_some_and(|(a, b)| a.epoch == b.epoch)
            }
        }
    }

    fn persist(
        &self,
        tx: &Transaction<'_>,
        old: &State,
        next: &State,
        events: Vec<GradeEvent>,
        now: i64,
    ) -> CacheResult<()> {
        self.update(tx, "mail", old.mail.as_ref(), next.mail.as_ref(), now)?;
        self.update(
            tx,
            "dormitory",
            old.meter.as_ref(),
            next.meter.as_ref(),
            now,
        )?;
        self.update(
            tx,
            "sso_auth",
            old.sso.auth.as_ref(),
            next.sso.auth.as_ref(),
            now,
        )?;
        self.update(
            tx,
            "grades",
            old.sso.grades.as_ref(),
            next.sso.grades.as_ref(),
            now,
        )?;
        self.update(
            tx,
            "spoc",
            old.sso.spoc.as_ref(),
            next.sso.spoc.as_ref(),
            now,
        )?;
        self.update(
            tx,
            "judge",
            old.sso.judge.as_ref(),
            next.sso.judge.as_ref(),
            now,
        )?;
        if old.sso.session.as_ref().map(|s| s.revision)
            != next.sso.session.as_ref().map(|s| s.revision)
        {
            self.write_state(tx, "sso_session", next.sso.session.as_ref(), now)?;
        }
        for event in events {
            let id = uuid::Uuid::new_v4().to_string();
            let payload = self.seal("pending_foreground_events", &id, &event)?;
            tx.execute(
                "INSERT INTO pending_foreground_events(id,source,payload_blob,created_at_ms)
                 VALUES(?1,'grades',?2,?3)",
                params![id, payload, now],
            )?;
        }
        Ok(())
    }

    pub(super) fn commit(
        &self,
        snapshot: Snapshot,
        next: &State,
        alerts: Vec<Alert>,
        events: Vec<GradeEvent>,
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
                if self.retains(&item.alert, &snapshot.state, next) {
                    pending.push(item);
                } else {
                    tx.execute("DELETE FROM pending_deliveries WHERE id=?1", [item.id])?;
                }
            }
            self.persist(tx, &snapshot.state, next, events, now)?;
            let mut alerts = alerts;
            if !quiet {
                // 已返回给宿主但尚未确认的通知保留原标识，不再参与合并。
                let mut deferred = Vec::new();
                for item in pending.extract_if(.., |p| p.deferred && p.alert.mergeable()) {
                    tx.execute("DELETE FROM pending_deliveries WHERE id=?1", [item.id])?;
                    deferred.push(item.alert);
                }
                if !deferred.is_empty() {
                    deferred.append(&mut alerts);
                    alerts = deferred;
                    Alert::coalesce(&mut alerts);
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

/// 在前台一次性领取成绩变更。通知库的消费标记独立于系统通知的展示确认。
/// # Errors
/// 账号不匹配、密钥无效或数据库不可用时保留待消费事件。
pub fn consume_background_grade_events(
    config_dir: &Path,
    account_id: &AccountId,
    notifications_db_key: &[u8; 32],
    user_db: &crate::sync::UserDb,
) -> CacheResult<Vec<crate::facade::GradeScoreNotice>> {
    if user_db.account_alias() != account_id.as_str() {
        return Err(CacheError::Superseded);
    }
    let paths = AccountPaths::new(config_dir, account_id.clone());
    if !paths.exists().map_err(|_| CacheError::Unavailable)? {
        return Ok(Vec::new());
    }
    let _guard = lock(&paths)?;
    let path = paths.notifications_db();
    if !validate_regular_file(&path, "通知库文件无效").map_err(|_| CacheError::Unavailable)?
    {
        return Ok(Vec::new());
    }
    sqlite::private_file(&paths, &path)?;
    let mut db = sqlite::open(&path, OpenFlags::SQLITE_OPEN_READ_WRITE)?;
    sqlite::configure_wal(&db)?;
    let tx = db.transaction_with_behavior(rusqlite::TransactionBehavior::Immediate)?;
    if sqlite::needs_schema(&tx, 1)? {
        return Ok(Vec::new());
    }
    let cipher = AccountKey::from_slice(notifications_db_key)
        .map_err(|_| CacheError::InvalidInput)?
        .derive_cipher(KeyDomain::Notifications);
    let mut events = Vec::new();
    {
        let mut query = tx.prepare("SELECT id,payload_blob FROM pending_foreground_events WHERE source='grades' AND consumed=0 ORDER BY rowid")?;
        let mut rows = query.query([])?;
        while let Some(row) = rows.next()? {
            let id: String = row.get(0)?;
            let aad = format!("{account_id}\0pending_foreground_events\0{id}");
            let plain = cipher
                .open(aad.as_bytes(), &row.get::<_, Vec<u8>>(1)?)
                .map_err(|_| CacheError::Corrupt)?;
            events.push(serde_json::from_slice(&plain).map_err(|_| CacheError::Corrupt)?);
        }
    }
    if events.is_empty() {
        return Ok(Vec::new());
    }
    tx.execute(
        "DELETE FROM pending_foreground_events WHERE source='grades' AND consumed=0",
        [],
    )?;
    // 用户库写入失败时让通知事务回滚。重启后重复领取由前台基线去重。
    let notices = user_db.merge_grade_events(events)?;
    tx.commit()?;
    Ok(notices)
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
