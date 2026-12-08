use rusqlite::{Connection, params};
use ubaa_core::facade::{
    CacheCompleteness, CacheKey, CacheLimits, CacheObservation, CachePayload, CacheQuery,
    CacheScope, CachedBykcCoursePage, CachedCgyyDayInfo, CachedGradeScoreBaseline,
    CachedGradeScoreEntry, CachedSemesterSchedule, ConnectionMode, NetworkState, OfflineRepository,
};

use super::helpers::test_root;
use super::support::{CACHE_ACCOUNT, V2MockState, make_client};

fn seed_user_state_entries(seed_repo: &mut OfflineRepository) {
    let imported: CachedSemesterSchedule = serde_json::from_value(serde_json::json!({
        "termCode": "2025-2026-1",
        "terms": [{
            "itemCode": "2025-2026-1",
            "itemName": "2025秋",
            "selected": true,
            "itemIndex": 0
        }],
        "weeks": [{
            "startDate": "2025-09-01",
            "endDate": "2025-09-07",
            "term": "2025-2026-1",
            "curWeek": false,
            "serialNumber": 1,
            "name": "第1周"
        }],
        "schedules": {
            "1": { "arrangedList": [], "code": "1", "name": "第1周" }
        },
        "fetchedAt": 1000
    }))
    .unwrap();
    for (query, payload) in [
        (
            CacheQuery::JudgeLinkOverrides {
                term: "2024-2025-2".into(),
            },
            CachePayload::JudgeLinkOverrides {
                term: "2024-2025-2".into(),
                unlinked: ["a1".to_owned()].into_iter().collect(),
            },
        ),
        (
            CacheQuery::JudgeLinkOverrides {
                term: "2025-2026-1".into(),
            },
            CachePayload::JudgeLinkOverrides {
                term: "2025-2026-1".into(),
                unlinked: ["a2".to_owned()].into_iter().collect(),
            },
        ),
        (
            CacheQuery::GradeScoreBaseline {
                term: "2024-2025-1".into(),
                degree: None,
            },
            CachePayload::GradeScoreBaseline(CachedGradeScoreBaseline {
                term_code: "2024-2025-1".into(),
                term_name: "2024秋".into(),
                scores: vec![CachedGradeScoreEntry {
                    key: "CS101".into(),
                    course_name: Some("导论".into()),
                    course_code: Some("CS101".into()),
                    score: Some("95".into()),
                }],
            }),
        ),
        (
            CacheQuery::GradeScoreBaseline {
                term: "2025-2026-1".into(),
                degree: None,
            },
            CachePayload::GradeScoreBaseline(CachedGradeScoreBaseline {
                term_code: "2025-2026-1".into(),
                term_name: "2025秋".into(),
                scores: vec![CachedGradeScoreEntry {
                    key: "CS201".into(),
                    course_name: Some("算法".into()),
                    course_code: Some("CS201".into()),
                    score: Some("98".into()),
                }],
            }),
        ),
        (
            CacheQuery::ImportedSchedules,
            CachePayload::ImportedSchedules(vec![imported]),
        ),
    ] {
        let scope = CacheScope {
            route: ConnectionMode::Direct,
            query,
        };
        let t = seed_repo.begin_read(scope).unwrap();
        let _ = seed_repo
            .publish(&t, payload, 1000, CacheCompleteness::Complete)
            .unwrap();
    }
}

fn seed_v8_db(
    root: &std::path::Path,
    account: &str,
    raw_key: [u8; 32],
    active: bool,
    corrupt_ciphertext: bool,
    corrupt_non_blob_row: bool,
) {
    std::fs::create_dir_all(root).unwrap();
    let db_path = {
        let tmp = OfflineRepository::open(
            root,
            account,
            CacheKey::new(raw_key),
            CacheLimits::default(),
        )
        .unwrap();
        tmp.path().to_owned()
    };
    std::fs::remove_file(&db_path).unwrap();

    let db = Connection::open(&db_path).unwrap();
    db.execute_batch(
        "CREATE TABLE control(id INTEGER PRIMARY KEY CHECK(id=1), body BLOB NOT NULL);
         CREATE TABLE entries(key BLOB PRIMARY KEY, body BLOB NOT NULL, accessed INTEGER NOT NULL);
         CREATE TABLE requests(key BLOB PRIMARY KEY, body BLOB NOT NULL);
         CREATE TABLE readback_hints(key BLOB PRIMARY KEY, body BLOB NOT NULL);",
    )
    .unwrap();

    let tmp_root = root.join("seed_tmp");
    std::fs::create_dir_all(&tmp_root).unwrap();
    let mut seed_repo = OfflineRepository::open(
        &tmp_root,
        account,
        CacheKey::new(raw_key),
        CacheLimits::default(),
    )
    .unwrap();
    seed_user_state_entries(&mut seed_repo);
    let tmp_db_path = seed_repo.path().to_owned();
    if !active {
        seed_repo.deactivate().unwrap();
    }
    drop(seed_repo);

    let tmp_db = Connection::open(&tmp_db_path).unwrap();
    let ctrl_body: Vec<u8> = tmp_db
        .query_row("SELECT body FROM control WHERE id=1", [], |r| r.get(0))
        .unwrap();
    db.execute("INSERT INTO control(id, body) VALUES(1, ?1)", [ctrl_body])
        .unwrap();

    let mut stmt = tmp_db.prepare("SELECT key, body FROM user_state").unwrap();
    let mut rows = stmt.query([]).unwrap();
    while let Some(row) = rows.next().unwrap() {
        let k: Vec<u8> = row.get(0).unwrap();
        let b: Vec<u8> = row.get(1).unwrap();
        db.execute(
            "INSERT INTO entries(key, body, accessed) VALUES(?1, ?2, 1000)",
            params![k, b],
        )
        .unwrap();
    }
    drop(rows);
    drop(stmt);
    drop(tmp_db);
    let _ = std::fs::remove_dir_all(&tmp_root);

    if corrupt_ciphertext {
        db.execute(
            "INSERT INTO entries(key, body, accessed) VALUES(X'deadbeef', X'cafebabe', 1000)",
            [],
        )
        .unwrap();
    }
    if corrupt_non_blob_row {
        db.execute(
            "INSERT INTO entries(key, body, accessed) VALUES('corrupt-text-key', 'corrupt-text-body', 1000)",
            [],
        )
        .unwrap();
    }
    db.pragma_update(None, "user_version", 8).unwrap();
}

#[test]
fn probe_1a_v8_to_v9_corrupt_ciphertext_and_clear_or_rebuild_preserves_user_state() {
    let root = test_root("p1a_corrupt_cipher");
    let raw_key = [5; 32];
    seed_v8_db(&root, CACHE_ACCOUNT, raw_key, true, true, false);

    // clear_or_rebuild on active v8 DB migrates + clears entries while preserving user_state!
    let recovery = OfflineRepository::clear_or_rebuild(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new(raw_key),
        CacheLimits::default(),
    )
    .expect("v8 with corrupt ciphertext row should migrate and clear_or_rebuild cleanly");
    let mut repo = recovery.repository.unwrap();

    for term in ["2024-2025-2", "2025-2026-1"] {
        let links = repo
            .read(
                &CacheScope {
                    route: ConnectionMode::Direct,
                    query: CacheQuery::JudgeLinkOverrides { term: term.into() },
                },
                2000,
            )
            .unwrap();
        assert!(
            links.is_some(),
            "term {term} JudgeLinkOverrides must survive clear_or_rebuild"
        );
    }
    for term in ["2024-2025-1", "2025-2026-1"] {
        let baseline = repo
            .read(
                &CacheScope {
                    route: ConnectionMode::Direct,
                    query: CacheQuery::GradeScoreBaseline {
                        term: term.into(),
                        degree: None,
                    },
                },
                2000,
            )
            .unwrap();
        assert!(
            baseline.is_some(),
            "term {term} GradeScoreBaseline must survive clear_or_rebuild"
        );
    }
    let schedules = repo
        .read(
            &CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::ImportedSchedules,
            },
            2000,
        )
        .unwrap();
    assert!(
        schedules.is_some(),
        "ImportedSchedules must survive clear_or_rebuild"
    );
    drop(root);
}

#[test]
fn probe_1b_v8_to_v9_corrupt_non_blob_row_resilience() {
    let root = test_root("p1b_corrupt_non_blob");
    let raw_key = [6; 32];
    seed_v8_db(&root, CACHE_ACCOUNT, raw_key, true, false, true);

    let mut repo = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new(raw_key),
        CacheLimits::default(),
    )
    .expect("v8 migration should skip corrupt non-BLOB rows instead of aborting rescue");
    let schedules = repo
        .read(
            &CacheScope {
                route: ConnectionMode::Direct,
                query: CacheQuery::ImportedSchedules,
            },
            2000,
        )
        .unwrap();
    assert!(schedules.is_some());
    drop(root);
}

#[test]
fn probe_f1_memory_only_never_writes_to_sqlite_entries() {
    let root = test_root("f1_memory_only");
    let mut repo = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new([5; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::CgyyDay {
            site_id: 4,
            date: "2099-05-01".into(),
        },
    };
    let payload = CachePayload::CgyyDay(CachedCgyyDayInfo {
        venue_site_id: 4,
        reservation_date: "2099-05-01".into(),
        available_dates: vec!["2099-05-01".into()],
        time_slots: vec![],
        spaces: vec![],
        reservation_total_num: Some(0),
    });
    let fence = repo.begin_fence().unwrap();
    let _ = repo
        .commit_with_fence(
            &fence,
            &scope,
            payload,
            CacheObservation {
                source_at: 100,
                attempted_at: 100,
            },
            ubaa_core::facade::CacheWriteMode::ReplaceComplete,
        )
        .unwrap();
    assert!(repo.read(&scope, 105).unwrap().is_some());

    let db = Connection::open(repo.path()).unwrap();
    let count: i64 = db
        .query_row("SELECT COUNT(*) FROM entries", [], |r| r.get(0))
        .unwrap();
    assert_eq!(
        count, 0,
        "MemoryOnly entries MUST never be persisted to SQLite entries"
    );
    drop(db);
    drop(repo);

    let mut reopened = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new([5; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    assert!(reopened.read(&scope, 110).unwrap().is_none());
    drop(root);
}

#[test]
fn probe_d1_read_cached_query_reads_memory_only_bykc_and_cgyy_without_sqlite_persistence() {
    let root = test_root("d1_read_cached_query");
    let (client, _probe, _store) = make_client(&root, V2MockState::default(), NetworkState::Campus);
    let mut repo = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let now = chrono::Utc::now().timestamp();
    let bykc_query = CacheQuery::BykcCourses {
        page: 1,
        size: 10,
        all: false,
    };
    let bykc_ticket = repo
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: bykc_query.clone(),
        })
        .unwrap();
    let _ = repo
        .publish(
            &bykc_ticket,
            CachePayload::BykcCourses(CachedBykcCoursePage {
                content: vec![],
                total_elements: 0,
                total_pages: 0,
                size: 10,
                number: 1,
            }),
            now,
            CacheCompleteness::Complete,
        )
        .unwrap();

    let cgyy_query = CacheQuery::CgyyDay {
        site_id: 4,
        date: "2099-05-02".into(),
    };
    let cgyy_ticket = repo
        .begin_read(CacheScope {
            route: ConnectionMode::Direct,
            query: cgyy_query.clone(),
        })
        .unwrap();
    let _ = repo
        .publish(
            &cgyy_ticket,
            CachePayload::CgyyDay(CachedCgyyDayInfo {
                venue_site_id: 4,
                reservation_date: "2099-05-02".into(),
                available_dates: vec!["2099-05-02".into()],
                time_slots: vec![],
                spaces: vec![],
                reservation_total_num: Some(0),
            }),
            now,
            CacheCompleteness::Complete,
        )
        .unwrap();

    client.bind_sqlite_repository(repo);
    assert!(
        client
            .read_cached_query(bykc_query.clone())
            .unwrap()
            .is_some()
    );
    assert!(
        client
            .read_cached_query(cgyy_query.clone())
            .unwrap()
            .is_some()
    );
    client.unbind_repository();

    let reopened = OfflineRepository::open(
        &root,
        CACHE_ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    client.bind_sqlite_repository(reopened);
    assert!(client.read_cached_query(bykc_query).unwrap().is_none());
    assert!(client.read_cached_query(cgyy_query).unwrap().is_none());
    drop(root);
}
