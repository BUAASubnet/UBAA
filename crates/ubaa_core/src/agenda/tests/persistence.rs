use super::*;

#[test]
fn future_delete_and_first_occurrence_split() {
    let store = opened();
    let item = repeated();
    let id = item.id;
    store.create(item.clone()).unwrap();
    store
        .delete(
            id,
            AgendaEditScope::ThisAndFuture,
            Some(t("2026-02-02T09:00:00+08:00")),
            t("2026-02-04T00:00:00+08:00"),
        )
        .unwrap();
    assert_eq!(
        store.query(d("2026-01-01"), d("2026-03-01")).unwrap().len(),
        2
    );
    let content = item.content.clone();
    let new = store
        .edit(
            id,
            AgendaEditScope::ThisAndFuture,
            item.content.start,
            content,
            Some("FREQ=WEEKLY;COUNT=2".into()),
            t("2026-02-05T00:00:00+08:00"),
        )
        .unwrap()
        .unwrap();
    assert!(store.get(id).unwrap().unwrap().deleted_at.is_some());
    assert!(store.get(new).unwrap().is_some());
    assert_eq!(
        store.query(d("2026-01-01"), d("2026-03-01")).unwrap().len(),
        2
    );
}
#[test]
fn undated_task_completion_and_invalid_occurrence_rejected() {
    let store = opened();
    let mut item = event();
    item.content.kind = AgendaKind::Task;
    item.content.start = None;
    item.content.end = None;
    let id = item.id;
    store.create(item).unwrap();
    store
        .complete(id, None, true, t("2026-02-01T00:00:00+08:00"))
        .unwrap();
    assert!(
        store.query(d("2026-01-01"), d("2026-01-02")).unwrap()[0]
            .completed_at
            .is_some()
    );
    let item = repeated();
    let id = item.id;
    store.create(item).unwrap();
    assert!(
        store
            .complete(
                id,
                Some(t("2026-02-01T10:00:00+08:00")),
                true,
                t("2026-02-01T00:00:00+08:00")
            )
            .is_err()
    );
    store
        .delete(
            id,
            AgendaEditScope::This,
            Some(t("2026-02-01T09:00:00+08:00")),
            t("2026-02-01T00:00:00+08:00"),
        )
        .unwrap();
    assert!(
        store
            .complete(
                id,
                Some(t("2026-02-01T09:00:00+08:00")),
                true,
                t("2026-02-02T00:00:00+08:00")
            )
            .is_err()
    );
}
#[test]
fn editing_undated_and_single_items_keeps_completion() {
    let store = opened();
    let mut item = event();
    item.content.kind = AgendaKind::Task;
    item.content.start = None;
    item.content.end = None;
    let id = item.id;
    store.create(item.clone()).unwrap();
    let now = t("2026-02-01T00:00:00+08:00");
    store.complete(id, None, true, now).unwrap();
    item.content.title = "修改标题".into();
    store
        .edit(id, AgendaEditScope::All, None, item.content, None, now)
        .unwrap();
    assert!(
        store.query(d("2026-01-01"), d("2026-01-02")).unwrap()[0]
            .completed_at
            .is_some()
    );
    let item = event();
    let id = item.id;
    store.create(item.clone()).unwrap();
    store.complete(id, item.content.start, true, now).unwrap();
    let mut content = item.content.clone();
    content.start = Some(t("2026-02-01T09:00:00+08:00"));
    content.end = Some(t("2026-02-01T10:00:00+08:00"));
    store
        .edit(
            id,
            AgendaEditScope::This,
            item.content.start,
            content,
            None,
            now,
        )
        .unwrap();
    assert!(
        store.query(d("2026-02-01"), d("2026-02-02")).unwrap()[0]
            .completed_at
            .is_some()
    );
}
#[test]
fn future_split_until_moves_last_occurrence_with_anchor() {
    let store = opened();
    let mut item = repeated();
    item.rrule = Some("FREQ=DAILY;UNTIL=20260204T010000Z".into());
    let id = item.id;
    store.create(item.clone()).unwrap();
    let mut content = item.content.clone();
    content.start = Some(t("2026-02-02T11:00:00+08:00"));
    content.end = Some(t("2026-02-02T12:00:00+08:00"));
    store
        .edit(
            id,
            AgendaEditScope::ThisAndFuture,
            Some(t("2026-02-02T09:00:00+08:00")),
            content,
            item.rrule,
            t("2026-02-05T00:00:00+08:00"),
        )
        .unwrap();
    assert_eq!(
        store.query(d("2026-01-01"), d("2026-03-01")).unwrap().len(),
        5
    );
}
#[test]
fn range_limits_invalid_timezone_and_overlay_key_collision() {
    let mut item = event();
    item.rrule = Some("FREQ=SECONDLY".into());
    assert_eq!(
        expand_agenda(&item, d("2026-01-31"), d("2026-02-02")),
        Err(crate::facade::CacheError::Capacity)
    );
    let mut item = event();
    item.content.start.as_mut().unwrap().timezone = chrono_tz::UTC;
    assert!(opened().create(item).is_err());
    let store = opened();
    let now = t("2026-02-01T00:00:00+08:00");
    for (source, id, hidden) in [("a:b", "c", true), ("a", "b:c", false)] {
        let key = SchoolAgendaKey {
            source: source.into(),
            upstream_id: id.into(),
        };
        store
            .set_overlay(
                SchoolAgendaOverlay {
                    key: key.clone(),
                    completed_at: Some(now),
                    completion_override: true,
                    hidden,
                    note: None,
                    updated_at: now,
                    deleted_at: None,
                    locally_modified: false,
                },
                now,
            )
            .unwrap();
        let v = store.overlay(&key).unwrap().unwrap();
        assert_eq!(v.hidden, hidden);
        assert!(v.effective_completed(false));
    }
    assert_eq!(store.unsynced_count().unwrap(), 2);
}
#[test]
fn note_only_overlay_keeps_upstream_completion() {
    let now = t("2026-02-01T00:00:00+08:00");
    let overlay = SchoolAgendaOverlay {
        key: SchoolAgendaKey {
            source: "spoc".into(),
            upstream_id: "note-only".into(),
        },
        completed_at: None,
        completion_override: false,
        hidden: false,
        note: Some("只加备注".into()),
        updated_at: now,
        deleted_at: None,
        locally_modified: true,
    };
    assert!(overlay.effective_completed(true));
}
#[test]
fn concurrent_connections_commit_both_items() {
    let root = root();
    let first = AgendaStore::open(&root, ACCOUNT).unwrap();
    let second = AgendaStore::open(&root, ACCOUNT).unwrap();
    let barrier = std::sync::Arc::new(std::sync::Barrier::new(2));
    let handles = [first, second]
        .into_iter()
        .map(|store| {
            let barrier = barrier.clone();
            std::thread::spawn(move || {
                barrier.wait();
                store.create(event()).unwrap();
            })
        })
        .collect::<Vec<_>>();
    for handle in handles {
        handle.join().unwrap();
    }
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    assert_eq!(
        store.query(d("2026-01-01"), d("2026-03-01")).unwrap().len(),
        2
    );
}
#[test]
fn eviction_of_old_readonly_data_keeps_agenda() {
    use crate::facade::{
        AccountKey, CacheLimits, CacheObservation, CachePayload, CacheQuery, CacheScope,
        CacheWriteMode, ConnectionMode, OfflineRepository, TodayClass,
    };
    let root = root();
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    let item = event();
    let id = item.id;
    store.create(item).unwrap();
    let mut cache = OfflineRepository::open(
        &root,
        ACCOUNT,
        &AccountKey::from_bytes([1; 32]),
        CacheLimits {
            soft_bytes: 1024,
            hard_bytes: 32768,
        },
    )
    .unwrap();
    let old = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ScheduleToday {
            date: "2026-01-01".into(),
        },
    };
    let fence = cache.begin_fence().unwrap();
    let _ = cache
        .commit_with_fence(
            &fence,
            &old,
            CachePayload::Today(vec![TodayClass {
                biz_name: "合成事项".repeat(200),
                place: None,
                time: None,
                short_name: None,
            }]),
            crate::cache::CacheObservation {
                source_at: 1,
                attempted_at: 1,
            },
            crate::cache::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    let current = CacheScope {
        route: ConnectionMode::WebVpn,
        query: CacheQuery::ScheduleToday {
            date: "2026-10-01".into(),
        },
    };
    let fence = cache.begin_fence().unwrap();
    let now = t("2026-10-01T00:00:00+08:00").datetime.timestamp();
    let _ = cache
        .commit_with_fence(
            &fence,
            &current,
            CachePayload::Today(Vec::new()),
            CacheObservation {
                source_at: now,
                attempted_at: now,
            },
            CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert!(cache.read(&old, now).unwrap().is_none());
    assert!(store.get(id).unwrap().is_some());
}
#[test]
fn assigning_and_removing_due_date_preserves_single_task_completion() {
    let store = opened();
    let mut item = event();
    item.content.kind = AgendaKind::Task;
    item.content.start = None;
    item.content.end = None;
    let id = item.id;
    store.create(item.clone()).unwrap();
    let now = t("2026-02-01T00:00:00+08:00");
    store.complete(id, None, true, now).unwrap();
    item.content.due = Some(t("2026-02-02T12:00:00+08:00"));
    store
        .edit(
            id,
            AgendaEditScope::All,
            None,
            item.content.clone(),
            None,
            now,
        )
        .unwrap();
    assert!(
        store.query(d("2026-02-01"), d("2026-02-03")).unwrap()[0]
            .completed_at
            .is_some()
    );
    item.content.due = None;
    store
        .edit(id, AgendaEditScope::All, None, item.content, None, now)
        .unwrap();
    assert!(
        store.query(d("2026-02-01"), d("2026-02-03")).unwrap()[0]
            .completed_at
            .is_some()
    );
}
#[test]
fn override_at_exclusive_query_end_is_returned_once() {
    let mut item = event();
    item.content.start = Some(t("2026-02-01T00:00:00+08:00"));
    item.content.end = Some(t("2026-02-01T01:00:00+08:00"));
    item.rrule = Some("FREQ=DAILY;COUNT=2".into());
    let mut content = item.content.clone();
    content.start = Some(t("2026-01-31T12:00:00+08:00"));
    content.end = Some(t("2026-01-31T13:00:00+08:00"));
    item.overrides
        .insert("2026-02-01T00:00:00+08:00".into(), content);
    assert_eq!(
        expand_agenda(&item, d("2026-01-31"), d("2026-02-01"))
            .unwrap()
            .len(),
        1
    );
}
#[test]
fn all_day_date_until_uses_shanghai_and_survives_split() {
    let store = opened();
    let mut item = event();
    item.content.start = Some(t("2026-03-01T00:00:00+08:00"));
    item.content.end = Some(t("2026-03-02T00:00:00+08:00"));
    item.content.all_day = true;
    item.rrule = Some("FREQ=DAILY;UNTIL=20260304".into());
    let id = item.id;
    store.create(item.clone()).unwrap();
    assert_eq!(
        store.query(d("2026-03-01"), d("2026-03-10")).unwrap().len(),
        4
    );
    let mut content = item.content.clone();
    content.start = Some(t("2026-03-04T00:00:00+08:00"));
    content.end = Some(t("2026-03-05T00:00:00+08:00"));
    store
        .edit(
            id,
            AgendaEditScope::ThisAndFuture,
            Some(t("2026-03-03T00:00:00+08:00")),
            content,
            item.rrule,
            t("2026-03-06T00:00:00+08:00"),
        )
        .unwrap();
    assert_eq!(
        store.query(d("2026-03-01"), d("2026-03-10")).unwrap().len(),
        4
    );
}
#[test]
fn unknown_schema_rejects_open_handles_and_does_not_change_journal_mode() {
    use crate::facade::CacheError;
    let root = root();
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    let path = root.join("accounts").join(ACCOUNT).join("user.sqlite");
    let db = rusqlite::Connection::open(&path).unwrap();
    db.pragma_update(None, "user_version", 999).unwrap();
    let mode: String = db
        .pragma_query_value(None, "journal_mode", |r| r.get(0))
        .unwrap();
    assert_eq!(mode, "wal");
    assert_eq!(store.unsynced_count(), Err(CacheError::UnsupportedVersion));
    db.pragma_update(None, "journal_mode", "WAL").unwrap();
    assert!(matches!(
        AgendaStore::open(&root, ACCOUNT),
        Err(CacheError::UnsupportedVersion)
    ));
    let mode: String = db
        .pragma_query_value(None, "journal_mode", |r| r.get(0))
        .unwrap();
    assert_eq!(mode, "wal");
}

#[test]
fn edited_recurrence_holidays_are_atomic_and_preserve_other_occurrences() {
    let root = root();
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    let mut item = event();
    item.rrule = Some("FREQ=DAILY;COUNT=3".into());
    store.create(item.clone()).unwrap();
    store
        .edit_draft(
            item.id,
            AgendaEditScope::All,
            None,
            item.content.clone(),
            (item.rrule.clone(), vec![t("2026-02-01T09:00:00+08:00")]),
            t("2026-01-02T00:00:00+08:00"),
        )
        .unwrap();
    assert_eq!(
        store.query(d("2026-01-30"), d("2026-02-04")).unwrap().len(),
        2
    );
    let before = store.get(item.id).unwrap();
    assert!(
        store
            .edit_draft(
                item.id,
                AgendaEditScope::All,
                None,
                item.content,
                (Some("invalid".into()), vec![]),
                t("2026-01-03T00:00:00+08:00")
            )
            .is_err()
    );
    assert_eq!(store.get(item.id).unwrap(), before);
    drop(store);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn agenda_open_loads_once_and_caches_reads_until_write_or_external_change() {
    let root = root();
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    let item = event();
    let id = item.id;
    store.create(item).unwrap();
    drop(store);

    let before_open = super::sqlite::sqlite_load_count();
    let store = AgendaStore::open(&root, ACCOUNT).unwrap();
    assert_eq!(
        super::sqlite::sqlite_load_count() - before_open,
        1,
        "reopening agenda store must load SQLite rows at most once"
    );

    let before_reads = super::sqlite::sqlite_load_count();
    assert!(store.get(id).unwrap().is_some());
    assert_eq!(store.unsynced_count().unwrap(), 1);
    assert_eq!(
        store.query(d("2026-01-31"), d("2026-02-02")).unwrap().len(),
        1
    );
    assert_eq!(
        super::sqlite::sqlite_load_count() - before_reads,
        0,
        "repeated reads must hit in-memory AgendaData cache"
    );

    // An external connection modifying SQLite must invalidate the cache via PRAGMA data_version.
    let other = AgendaStore::open(&root, ACCOUNT).unwrap();
    let mut second = event();
    second.id = uuid::Uuid::new_v4();
    other.create(second.clone()).unwrap();
    assert!(store.get(second.id).unwrap().is_some());
    assert_eq!(store.unsynced_count().unwrap(), 2);

    drop((other, store));
    std::fs::remove_dir_all(root).unwrap();
}
