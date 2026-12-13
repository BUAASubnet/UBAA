use super::*;
use chrono::{Days, Utc};
use std::fs;
use ubaa_core::facade::{
    AgendaStore, CacheKey, CacheLimits, CachePublication, CacheScope, OfflineCache,
    OfflineRepository, SharedAccountGuard,
};
use ubaa_test_support::{
    FileSessionStore, GatewayProbe, HttpTransport, RouteConfig, SessionSnapshot, SessionStore,
    TestTempDir, test_temp_dir,
};

const ACCOUNT: &str = "00000000000000000000000000000001";
pub const TERM: &str = "2025-2026-1";

pub struct Fixture {
    pub context: CampusContext,
    pub client: UbaaClient,
    pub date: NaiveDate,
    pub root: TestTempDir,
}

impl Fixture {
    pub fn new(mock: impl HttpTransport + GatewayProbe + Clone + 'static) -> Self {
        let root = test_temp_dir("ubaa_ai_calendar").unwrap();
        for (file, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            fs::write(root.join(file), value).unwrap();
        }
        let guard = SharedAccountGuard::new(&root, 1).unwrap();
        let agenda = AgendaStore::open_shared(&root, ACCOUNT, guard.clone()).unwrap();
        let cache = OfflineCache::open_shared(
            &root,
            ACCOUNT,
            "fixture-user",
            CacheKey::new([7; 32]),
            CacheLimits::default(),
            guard.clone(),
        )
        .unwrap();
        let store = FileSessionStore::new(&root).unwrap();
        let now = Utc::now();
        store
            .save(&SessionSnapshot {
                mode: ConnectionMode::Direct,
                cookies: vec![],
                authenticated_at: now.timestamp(),
                last_activity: now.timestamp(),
            })
            .unwrap();
        let client = UbaaClient::with_routing(
            mock.clone(),
            mock.clone(),
            store,
            RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
            mock,
        )
        .unwrap();
        client.bind_offline_cache(&cache).unwrap();
        let context = CampusContext {
            account_scope: client.account_scope(),
            agenda,
            cache: Some(cache),
            guard,
            route: ConnectionMode::Direct,
            term: TERM.into(),
            weeks: vec![],
            ttl_seconds: crate::campus::CampusTtl {
                schedule: 240,
                exam: 1800,
                spoc: 240,
                judge: 240,
            },
        };
        Self {
            context,
            client,
            date: now.date_naive() + Days::new(46),
            root,
        }
    }
    pub fn publish(
        &self,
        query: CacheQuery,
        payload: CachePayload,
        route: ConnectionMode,
        age: i64,
    ) {
        let mut repo = OfflineRepository::open(
            &self.root,
            ACCOUNT,
            CacheKey::new([7; 32]),
            CacheLimits::default(),
        )
        .unwrap();
        let ticket = repo.begin_read(CacheScope { route, query }).unwrap();
        assert_eq!(
            repo.publish(
                &ticket,
                payload,
                Utc::now().timestamp() - age,
                CacheCompleteness::Complete
            )
            .unwrap(),
            CachePublication::Stored
        );
    }
    pub fn save(&self, query: CacheQuery, payload: CachePayload) {
        self.publish(query, payload, self.context.route, 0);
    }
    pub fn exam_terms(&self, terms: &[&str]) {
        self.save(
            CacheQuery::ExamTerms,
            CachePayload::Terms(
                terms
                    .iter()
                    .map(|term| Term {
                        selected: true,
                        item_code: (*term).into(),
                        ..Term::default()
                    })
                    .collect(),
            ),
        );
    }
    pub fn request(&self, kind: CalendarKind) -> ReadRequest {
        ReadRequest {
            id: 8,
            query: ReadQuery::Calendar {
                kind,
                date: (kind != CalendarKind::Exams).then_some(self.date),
            },
        }
    }
    pub async fn read(&self, kind: CalendarKind, options: CalendarOptions) -> CalendarRead {
        read_calendar(&self.client, &self.context, &self.request(kind), options)
            .await
            .unwrap()
    }
}
