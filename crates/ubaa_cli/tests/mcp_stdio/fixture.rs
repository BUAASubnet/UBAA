use async_trait::async_trait;
use serde_json::json;
use std::{path::Path, sync::Arc};
use ubaa_core::facade::testing::{
    DualSessionSnapshot, FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
    RouteSessionSnapshot,
};
use ubaa_core::facade::{
    self as core, AgendaContent, AgendaItem, AgendaKind, AgendaTime, UbaaClient,
    testing::{sso_fixture_response, sso_fixture_ticket},
};
use ubaa_runtime::vault::Vault;
use ubaa_runtime::{Error, McpScope, Session};
use ubaa_test_support::test_temp_dir;

#[derive(Clone)]
struct Fixture {
    session: Session,
    mode: String,
}
impl GatewayProbe for Fixture {
    fn probe(&self, _: std::time::Duration) -> core::NetworkState {
        core::NetworkState::Campus
    }
}
#[async_trait]
impl HttpTransport for Fixture {
    async fn execute(&self, request: HttpRequest) -> core::Result<HttpResponse> {
        assert_ne!(self.mode, "agenda");
        if let Some(response) = sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let body = if request.url.contains("search1") {
            match self.mode.as_str() {
                "disconnect" | "cancel" => {
                    eprintln!("已进入模拟查询");
                    std::future::pending::<()>().await;
                }
                "pending" => {
                    self.session.revoke_mcp().await.unwrap();
                    std::future::pending::<()>().await;
                }
                "revoke" => {
                    self.session.revoke_mcp().await.unwrap();
                    self.session.grant_mcp(scope(true)).await.unwrap();
                }
                "logout" => {
                    self.session.clone().revoke().await.unwrap();
                }
                _ => {}
            }
            json!({"e":0,"m":"不应回显","d":{"list":{"合成楼":[{"id":"内部编号","floorid":"内部楼层","name":"合成教室","kxsds":"6,7,8"}]}}}).to_string()
        } else if request.url.contains("serviceValidate")
            || request.url.contains("/api/uc/userinfo")
        {
            json!({"code":0,"data":{"schoolid":"fixture-owner","username":"fixture-owner","name":"合成"}}).to_string()
        } else {
            String::new()
        };
        Ok(sso_fixture_response(200, request.url, body.into_bytes()))
    }
}
impl Fixture {
    fn open(&self, root: &Path) -> Result<UbaaClient, Error> {
        assert!(!matches!(self.mode.as_str(), "agenda" | "write"));
        let store = FileSessionStore::new(root)?;
        let now = chrono::Utc::now().timestamp();
        let route = RouteSessionSnapshot {
            cookies: Vec::new(),
            authenticated_at: now,
            last_activity: now,
        };
        store.save_dual(&DualSessionSnapshot::new(Some(route), None))?;
        Ok(UbaaClient::with_routing(
            self.clone(),
            self.clone(),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            self.clone(),
        )?)
    }
}
fn scope(rooms: bool) -> McpScope {
    McpScope {
        agenda_read: true,
        spaces: rooms,
        campus: rooms.then(|| "沙河".to_owned()),
        ..Default::default()
    }
}

pub async fn run(mode: String) -> i32 {
    let root = test_temp_dir("mcp_stdio").unwrap();
    let vault = Arc::new(Vault::memory(root.join("coord")).unwrap());
    let account = "00000000000000000000000000000001";
    let index = json!({
        "version":3,"generation":1,"continuity":1,"activeId":account,"canRestore":true,
        "accounts":[{"id":account,"username":"fixture-owner","cacheKeyPending":false}]
    });
    vault
        .coordinate(|tx| {
            tx.write("account-index.v1", &index.to_string())?;
            tx.write(
                &format!("cache-key.{account}"),
                &format!("{}=", "A".repeat(43)),
            )?;
            tx.publish_account_generation(1)
        })
        .unwrap();
    std::fs::create_dir(root.join("config")).unwrap();
    let session = Session::open(root.join("config"), vault, || true)
        .await
        .unwrap();
    if mode != "denied" {
        let mut grant = scope(!matches!(mode.as_str(), "agenda" | "write"));
        grant.agenda_write = matches!(mode.as_str(), "write" | "cancel");
        grant.academic = mode == "all";
        grant.loans = mode == "all";
        grant.files = mode == "all";
        grant.campus_info = mode == "all";
        grant.recordings = mode == "all";
        grant.include_personal_titles = mode == "write";
        session.grant_mcp(grant).await.unwrap();
    }
    let time = AgendaTime::new("2026-12-12T11:00:00+08:00".parse().unwrap());
    session
        .agenda()
        .unwrap()
        .create(AgendaItem::new(
            AgendaContent {
                kind: AgendaKind::Task,
                title: "本机标题".into(),
                location: None,
                notes: None,
                color: None,
                start: None,
                end: None,
                due: Some(time),
                all_day: false,
                course_key: None,
                course_name: None,
            },
            time,
        ))
        .unwrap();
    if mode == "both" {
        cache_school(session.root(), account);
    }
    let fixture = Fixture {
        session: session.clone(),
        mode,
    };
    ubaa_cli::mcp::serve(session, move |path| fixture.open(path)).await
}

fn cache_school(root: &Path, account: &str) {
    use core::{
        CacheKey, CacheLimits, CachePayload, CachePublication, CacheQuery, CacheScope,
        ConnectionMode, Exam, ExamArrangement, OfflineRepository, Term, Week, WeeklySchedule,
    };
    let mut repo = OfflineRepository::open(
        root,
        account,
        CacheKey::new([0; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let term = Term {
        item_code: "合成学期".into(),
        selected: true,
        ..Term::default()
    };
    let exam = Exam {
        course_name: "合成考试".into(),
        exam_date: Some("2026-12-12".into()),
        start_time: Some("10:00".into()),
        end_time: Some("12:00".into()),
        task_id: Some("内部考试键".into()),
        exam_seat_no: Some("座位号".into()),
        ..Exam::default()
    };
    let week = Week {
        start_date: "2026-12-07".into(),
        end_date: "2026-12-13".into(),
        serial_number: 1,
        term: term.item_code.clone(),
        ..Week::default()
    };
    // 两个来源同时观测，十分钟后课表已过期，考试仍在有效期内。
    let at = chrono::Utc::now().timestamp() - 10 * 60;
    for (query, payload) in [
        (
            CacheQuery::ScheduleWeeks {
                term: term.item_code.clone(),
            },
            CachePayload::Weeks(vec![week]),
        ),
        (
            CacheQuery::ScheduleWeek {
                term: term.item_code.clone(),
                week: 1,
            },
            CachePayload::Week(WeeklySchedule::default()),
        ),
        (CacheQuery::ScheduleTerms, CachePayload::Terms(vec![term])),
        (
            CacheQuery::Exams {
                term: "合成学期".into(),
            },
            CachePayload::Exams(ExamArrangement {
                arranged: vec![exam],
                not_arranged: vec![],
            }),
        ),
    ] {
        let fence = repo.begin_fence().unwrap();
        assert_eq!(
            repo.commit_with_fence(
                &fence,
                &CacheScope {
                    route: ConnectionMode::Direct,
                    query,
                },
                payload,
                ubaa_core::facade::CacheObservation {
                    source_at: at,
                    attempted_at: at
                },
                ubaa_core::facade::CacheWriteMode::ReplaceComplete
            )
            .unwrap()
            .publication,
            CachePublication::Stored
        );
    }
}
