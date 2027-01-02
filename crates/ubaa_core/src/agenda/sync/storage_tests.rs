use super::tests::root;
use crate::{
    agenda::{
        AgendaStore,
        tests::{ACCOUNT, event, t},
    },
    domain::agenda::AgendaEditScope,
};
use rusqlite::{Connection, params};

#[test]
fn pending_rows_keep_receipts_and_identity_when_local_content_is_cleared() {
    // 覆盖目录、未取得对象、已知对象及登记回执，包含清理后的无正文文件。
    for (step, body_retained, object, registered) in [
        (1, true, Some("合成目录"), false),
        (2, true, None, false),
        (2, true, Some("合成文件对象"), false),
        (2, true, Some("合成文件对象"), true),
        (2, false, None, false),
        (2, false, Some("合成文件对象"), false),
        (2, false, Some("合成文件对象"), true),
    ] {
        let root = root();
        let store = AgendaStore::open(&root, ACCOUNT).unwrap();
        store.create(event()).unwrap();
        let original = store.sync_snapshot().unwrap();
        let bytes = body_retained.then(|| original.document().encode().unwrap());
        let attempt = uuid::Uuid::new_v4();
        let publication = (step == 2).then_some(1_i64);
        drop(store);
        let db = Connection::open(root.join("accounts").join(ACCOUNT).join("user.sqlite")).unwrap();
        db.execute("UPDATE agenda_sync_meta SET next_publication=2", [])
            .unwrap();
        db.execute(
            "INSERT INTO agenda_sync_pending(id,attempt,step,document,object,publication,registered) VALUES(1,?1,?2,?3,?4,?5,?6)",
            params![attempt.to_string(), step, bytes, object, publication, registered],
        )
        .unwrap();

        let reopened = AgendaStore::open(&root, ACCOUNT).unwrap();
        assert_eq!(
            db.pragma_query_value::<i64, _>(None, "user_version", |r| r.get(0))
                .unwrap(),
            5
        );
        let pending = reopened.restore_sync_attempt().unwrap().unwrap();
        assert_eq!(pending.snapshot.attempt, Some(attempt));
        assert_eq!(
            pending.snapshot.publication,
            publication.map(i64::cast_unsigned)
        );
        assert_eq!(pending.retains_body(), body_retained);
        assert_eq!(pending.operation.object(), object);
        assert_eq!(
            pending.confirmable_object(),
            if registered && body_retained {
                object
            } else {
                None
            }
        );
        if body_retained {
            assert_eq!(pending.snapshot.document(), original.document());
        }

        reopened.clear_local_data().unwrap();
        drop(reopened);
        let cleared = AgendaStore::open(&root, ACCOUNT).unwrap();
        let pending = cleared.restore_sync_attempt().unwrap();
        if step == 1 {
            assert!(pending.is_none());
        } else {
            let pending = pending.unwrap();
            assert_eq!(pending.snapshot.attempt, Some(attempt));
            assert_eq!(pending.snapshot.publication, Some(1));
            assert!(!pending.retains_body());
            assert_eq!(pending.operation.object(), object);
            assert_eq!(pending.confirmable_object(), None);
            let row: (String, Option<Vec<u8>>, Option<String>, i64, bool) = db
                .query_row(
                    "SELECT attempt,document,object,publication,registered FROM agenda_sync_pending WHERE id=1",
                    [],
                    |row| Ok((row.get(0)?, row.get(1)?, row.get(2)?, row.get(3)?, row.get(4)?)),
                )
                .unwrap();
            assert_eq!(
                row,
                (
                    attempt.to_string(),
                    None,
                    object.map(str::to_owned),
                    1,
                    registered
                )
            );
            let mut next = cleared.sync_snapshot().unwrap();
            assert!(matches!(
                cleared.begin_sync_attempt(&mut next, super::pending::SyncAttempt::Publication),
                Err(crate::cache::CacheError::Superseded)
            ));
        }
    }
}

#[test]
fn deletion_summary_survives_purge_and_reopen_without_retaining_personal_content() {
    let root = root();
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    let item = event();
    let id = item.id;
    store.create(item).unwrap();
    let stale = store.sync_snapshot().unwrap().document;
    store
        .delete(
            id,
            AgendaEditScope::All,
            None,
            t("2026-03-01T00:00:00+08:00"),
        )
        .unwrap();
    let sent = store.sync_snapshot().unwrap();
    store.confirm_sync(&sent, sent.document()).unwrap();
    assert_eq!(
        store
            .purge_tombstones(t("2026-09-02T00:00:00+08:00"))
            .unwrap(),
        1
    );
    drop(store);
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    let scope = store.sync_snapshot().unwrap();
    store.merge_sync(&scope, &stale).unwrap();
    assert!(store.get(id).unwrap().is_none());
    let db = Connection::open(root.join("accounts").join(ACCOUNT).join("user.sqlite")).unwrap();
    let count: i64 = db
        .query_row("SELECT COUNT(*) FROM agenda_sync_deletions", [], |r| {
            r.get(0)
        })
        .unwrap();
    assert_eq!(count, 1);
    assert_eq!(
        db.query_row::<i64, _, _>("SELECT COUNT(*) FROM agenda_items", [], |r| r.get(0))
            .unwrap(),
        0
    );
    assert!(
        db.prepare("SELECT title,notes FROM agenda_sync_deletions")
            .is_err()
    );
}

#[test]
fn clear_local_keeps_device_publication_and_consent_but_scrubs_deletion_summary() {
    let root = root();
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    let item = event();
    let id = item.id;
    store.create(item).unwrap();
    store
        .delete(
            id,
            AgendaEditScope::All,
            None,
            t("2026-03-01T00:00:00+08:00"),
        )
        .unwrap();
    store.enable_sync().unwrap();
    let db = Connection::open(root.join("accounts").join(ACCOUNT).join("user.sqlite")).unwrap();
    db.execute("UPDATE agenda_sync_meta SET next_publication=8", [])
        .unwrap();
    let before = store.sync_snapshot().unwrap();
    assert_eq!(store.clear_local_data().unwrap(), 1);
    let after = store.sync_snapshot().unwrap();
    assert_eq!(after.device_id, before.device_id);
    assert!(store.sync_enabled().unwrap());
    assert_eq!(
        db.query_row::<i64, _, _>("SELECT next_publication FROM agenda_sync_meta", [], |r| r
            .get(0))
            .unwrap(),
        8
    );
    assert_eq!(
        db.query_row::<i64, _, _>("SELECT COUNT(*) FROM agenda_sync_deletions", [], |r| r
            .get(0))
            .unwrap(),
        0
    );
    assert!(store.confirm_sync(&before, before.document()).is_err());
}
#[test]
fn purged_item_uuid_cannot_be_recreated_while_its_deletion_summary_exists() {
    let root = root();
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    let item = event();
    let id = item.id;
    store.create(item.clone()).unwrap();
    store
        .delete(
            id,
            AgendaEditScope::All,
            None,
            t("2026-03-01T00:00:00+08:00"),
        )
        .unwrap();
    let snapshot = store.sync_snapshot().unwrap();
    store.confirm_sync(&snapshot, snapshot.document()).unwrap();
    store
        .purge_tombstones(t("2026-09-02T00:00:00+08:00"))
        .unwrap();
    assert!(store.get(id).unwrap().is_none());
    assert!(matches!(
        store.create(item),
        Err(crate::cache::CacheError::InvalidInput)
    ));
    assert!(store.get(id).unwrap().is_none());
}

#[test]
fn 游标写入失败时日程正文目录和同步时间一同回滚() {
    use super::transaction::PullProgress;
    use crate::sync::{FolderCursor, RemoteCursor};
    let root = root();
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    let db = Connection::open(root.join("accounts").join(ACCOUNT).join("user.sqlite")).unwrap();
    db.execute_batch("CREATE TRIGGER fail_cursor BEFORE INSERT ON agenda_sync_cursors BEGIN SELECT RAISE(ABORT,'合成写入失败'); END;").unwrap();
    let peer = super::tests::open();
    let item = event();
    let id = item.id;
    peer.create(item).unwrap();
    let sent = peer.sync_snapshot().unwrap();
    let cursor = RemoteCursor {
        device_id: sent.device_id,
        publication: 1,
        docid: "file".into(),
        rev: "r".into(),
        sha256: None,
    };
    let progress = PullProgress {
        folder: Some(FolderCursor {
            docid: "folder".into(),
            dir_rev: "v".into(),
        }),
        cursors: [(sent.device_id, cursor)].into(),
    };
    let scope = store.sync_snapshot().unwrap();
    assert!(
        store
            .merge_sync_at(
                &scope,
                sent.document(),
                t("2026-03-01T00:00:00+08:00"),
                Some(progress)
            )
            .is_err()
    );
    let reopened = AgendaStore::open(&root, ACCOUNT).unwrap();
    assert!(reopened.get(id).unwrap().is_none());
    assert!(reopened.last_synced_at().unwrap().is_none());
    let (_, _, progress) = reopened.sync_start().unwrap();
    assert!(progress.folder.is_none() && progress.cursors.is_empty());
}
