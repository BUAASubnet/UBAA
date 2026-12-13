use crate::CampusContext;
use crate::campus::{CampusQuery, CampusTask};
use std::fs;
use std::path::PathBuf;
use std::sync::atomic::{AtomicUsize, Ordering};
use ubaa_core::facade::*;

pub const ACCOUNT: &str = "00000000000000000000000000000001";

pub struct Root(pub PathBuf);

impl Root {
    pub fn new() -> Self {
        static INDEX: AtomicUsize = AtomicUsize::new(0);
        let root = std::env::temp_dir().join(format!(
            "ubaa-ai-campus-{}-{}",
            std::process::id(),
            INDEX.fetch_add(1, Ordering::Relaxed)
        ));
        fs::create_dir(&root).unwrap();
        fs::write(root.join("materials.lock"), "").unwrap();
        fs::write(root.join("transaction.v1"), "UBAA1:C").unwrap();
        fs::write(root.join("account-generation.v1"), "UBAA1:1").unwrap();
        Self(root)
    }

    pub fn context(&self) -> CampusContext {
        let guard = SharedAccountGuard::new(&self.0, 1).unwrap();
        let agenda = AgendaStore::open_shared(&self.0, ACCOUNT, guard.clone()).unwrap();
        let cache = OfflineCache::open_shared(
            &self.0,
            ACCOUNT,
            "合成账号",
            CacheKey::new([7; 32]),
            CacheLimits::default(),
            guard.clone(),
        )
        .unwrap();
        CampusContext {
            account_scope: AccountScope::default(),
            guard,
            agenda,
            cache: Some(cache),
            route: ConnectionMode::WebVpn,
            term: "合成学期".into(),
            weeks: vec![],
            ttl_seconds: crate::campus::CampusTtl {
                schedule: 4 * 60,
                exam: 30 * 60,
                spoc: 4 * 60,
                judge: 4 * 60,
            },
        }
    }
}

impl Drop for Root {
    fn drop(&mut self) {
        fs::remove_dir_all(&self.0).unwrap();
    }
}

pub fn request(task: CampusTask) -> CampusQuery {
    CampusQuery {
        from: "2026-12-12".parse().unwrap(),
        to: "2026-12-13".parse().unwrap(),
        task,
        include_titles: false,
        include_locations: false,
    }
}

pub fn insert_personal(agenda: &AgendaStore, due: &str) -> String {
    let time = AgendaTime::new(due.parse().unwrap());
    let item = AgendaItem::new(
        AgendaContent {
            kind: AgendaKind::Task,
            title: "合成事项".into(),
            location: Some("私人地点".into()),
            notes: Some("私人备注".into()),
            color: None,
            start: None,
            end: None,
            due: Some(time),
            all_day: false,
            course_key: None,
            course_name: None,
        },
        time,
    );
    let id = item.id.to_string();
    agenda.create(item).unwrap();
    id
}

pub fn cache_exam(root: &std::path::Path, age: i64) {
    let mut repo = OfflineRepository::open(
        root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let ticket = repo
        .begin_read(CacheScope {
            route: ConnectionMode::WebVpn,
            query: CacheQuery::Exams {
                term: "合成学期".into(),
            },
        })
        .unwrap();
    let exam = Exam {
        course_name: "合成考试".into(),
        exam_date: Some("2026-12-12".into()),
        start_time: Some("10:00".into()),
        end_time: Some("12:00".into()),
        task_id: Some("内部考试键".into()),
        exam_place: Some("合成考场".into()),
        exam_seat_no: Some("座位号".into()),
        ..Exam::default()
    };
    let stored = repo
        .publish(
            &ticket,
            CachePayload::Exams(ExamArrangement {
                arranged: vec![exam],
                not_arranged: vec![],
            }),
            chrono::Utc::now().timestamp() - age,
            CacheCompleteness::Complete,
        )
        .unwrap();
    assert_eq!(stored, CachePublication::Stored);
}

pub fn oversized_orders(root: &std::path::Path) {
    let mut repo = OfflineRepository::open(
        root,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let ticket = repo
        .begin_read(CacheScope {
            route: ConnectionMode::WebVpn,
            query: CacheQuery::CgyyOrders { page: 0, size: 20 },
        })
        .unwrap();
    let published = repo
        .publish(
            &ticket,
            CachePayload::CgyyOrders(CachedCgyyOrdersPage {
                total_pages: 1001,
                size: 20,
                ..CachedCgyyOrdersPage::default()
            }),
            chrono::Utc::now().timestamp(),
            CacheCompleteness::Complete,
        )
        .unwrap();
    assert_eq!(published, CachePublication::Stored);
}
