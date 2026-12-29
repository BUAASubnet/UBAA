use super::*;
use ubaa_tools::backend::*;
pub(super) fn backend() -> CampusBackend {
    CampusBackend::stub(CampusStub {
        prepare: Box::new(|_, _, command| {
            let target = match &command {
                CampusWrite::Agenda(row) => {
                    assert_eq!(row.start.as_deref(), Some("2026-12-16T09:30:00"));
                    "实验".into()
                }
                CampusWrite::Renew(loan) => loan.title.clone(),
                CampusWrite::Booking(change) => change.space.title.clone(),
                CampusWrite::Mail(_)
                | CampusWrite::Scan(_)
                | CampusWrite::Exercise(_)
                | CampusWrite::ExerciseAuto(_)
                | CampusWrite::Appeal(_)
                | CampusWrite::SpocSubmit(_)
                | CampusWrite::Files(_) => panic!(),
                CampusWrite::Academic(action, target) => {
                    assert!(matches!(action, AcademicAction::BoyaSignout));
                    target.title.clone()
                }
            };
            Ok(PreparedWrite {
                action_label: "办理".into(),
                command,
                target,
                consequence: "办理".into(),
                conflicts: vec![],
                baseline: None,
            })
        }),
        submit: Box::new(|_, _, prepared| {
            Box::pin(async move {
                if matches!(prepared.command,CampusWrite::Renew(ref loan) if loan.title=="书2") {
                    return CampusOutcome::Uncertain;
                }
                CampusOutcome::applied("本机编号", None)
            })
        }),
        read: Box::new(|account, generation, query| {
            assert_eq!((account, generation), ("甲", 1));
            Box::pin(std::future::ready(Ok(read(query))))
        }),
    })
}
fn loans() -> CampusFacts {
    CampusFacts::Loans {
        items: (1..=3)
            .map(|index| Loan {
                id: format!("本机编号{index}"),
                title: format!("书{index}"),
                loan_date: None,
                due_date: Some("2026-12-20 23:59:00".into()),
                renew_times: Some(0),
                remaining: Some(1),
                overdue: Some(false),
                route: "direct".into(),
            })
            .collect(),
    }
}
fn read(query: ReadQuery) -> CampusFacts {
    match query {
        ReadQuery::Assignments => CampusFacts::Timeline(Timeline {
            items: vec![TimelineRow {
                source: "spoc".into(),
                course_id: Some("课程编号".into()),
                assignment_id: Some("本机编号".into()),
                title: "作业".into(),
                course: Some("物理".into()),
                due: Some("2026-12-16T10:00:00".into()),
                status: "pending".into(),
                ..Default::default()
            }],
            ..Default::default()
        }),
        ReadQuery::AssignmentDetail { assignment_id, .. } => {
            assert_eq!(assignment_id, "本机编号");
            CampusFacts::Detail(Detail {
                body: "完成实验".into(),
                attachments: vec![],
                file_entries: vec![],
                stale: false,
            })
        }
        ReadQuery::Timeline(_) => CampusFacts::Timeline(Timeline::default()),
        ReadQuery::Spaces(_) => CampusFacts::Spaces(Spaces {
            items: ["本机编号甲", "本机编号乙"].map(campus::room).into(),
            ..Default::default()
        }),
        ReadQuery::RefreshSpace(row) => CampusFacts::Spaces(Spaces {
            items: vec![row],
            ..Default::default()
        }),
        ReadQuery::Loans => loans(),
        ReadQuery::Academic(_) => CampusFacts::Academic(Box::new(AcademicPage {
            graduate: None,
            courses: None,
            grades: None,
            statistics: None,
            term_summaries: None,
            progress: None,
            evaluations: None,
            materials: None,
            boya: Some(vec![BoyaFact {
                selectable: None,
                already_selected: None,
                target: AcademicTarget {
                    key: "本机编号".into(),
                    route: "direct".into(),
                    title: "音乐".into(),
                    course_id: "12".into(),
                    record_id: Some(34),
                    selection: None,
                },
                title: "音乐".into(),
                category: None,
                start: None,
                end: None,
                campus: vec![],
                location: None,
                status: None,
                capacity: None,
                selected: None,
                state: "enrolled".into(),
                checkin: None,
                checkin_status: None,
            }]),
            partial: false,
            stale: false,
            ..Default::default()
        })),
        ReadQuery::CampusWebpage(final_url) => {
            CampusFacts::CampusWebpage(ubaa_core::facade::CampusWebpageOutcome::Page {
                final_url,
                status: 200,
                content_type: Some("application/octet-stream".into()),
                body: files::BODY.to_vec(),
            })
        }
        ReadQuery::Info(_)
        | ReadQuery::JudgeDetail { .. }
        | ReadQuery::BoyaDetail(_)
        | ReadQuery::AttendanceDetail { .. }
        | ReadQuery::Recording(_)
        | ReadQuery::Appeals(_)
        | ReadQuery::Files(_)
        | ReadQuery::MaterializeFile { .. }
        | ReadQuery::FileDetail(_)
        | ReadQuery::MailFolders
        | ReadQuery::MailList(_)
        | ReadQuery::MailDetail { .. }
        | ReadQuery::MailReplyTemplate { .. }
        | ReadQuery::MaterializeMailAttachment { .. }
        | ReadQuery::Booking(_) => panic!(),
    }
}
#[tokio::test]
async fn live_handles_reject_disposed_client() {
    check_handles(false).await;
}
#[tokio::test]
async fn live_handles_reject_revoked_scope() {
    check_handles(true).await;
}
async fn check_writes(writes: &CampusBackend, account: &str) {
    let create = |title: &str| {
        CampusWrite::Agenda(serde_json::from_value(json!({"action":"create","title":title,"start":"2026-12-15T00:00:00","end":"2026-12-16T00:00:00","all_day":true})).unwrap())
    };
    let first = writes.prepare(account, 1, create("甲")).await.unwrap();
    let second = writes.prepare(account, 1, create("乙")).await.unwrap();
    assert!(matches!(
        writes.submit(account, 2, first.clone()).await,
        CampusOutcome::Rejected(None)
    ));
    assert!(matches!(
        writes.submit(account, 1, first).await,
        CampusOutcome::Applied { .. }
    ));
    assert!(matches!(
        writes.submit(account, 1, second).await,
        CampusOutcome::Rejected(None)
    ));
}
async fn check_handles(revoke: bool) {
    use crate::api::{agenda::BridgeAgendaStore, client::BridgeClient};
    use crate::frb_generated::RustAutoOpaque;
    use ubaa_ai::agent::{runtime::AgentBinding, tools::Campus};
    use ubaa_core::facade::{AgendaStore, UbaaClient};
    let root = ubaa_test_support::test_temp_dir("agent_backend").unwrap();
    let account = "0123456789abcdef0123456789abcdef";
    let client = BridgeClient::from_core(UbaaClient::open(&root).unwrap());
    client.bind_account_generation(1, true, None).unwrap();
    let scope = client.account_fence();
    let store = AgendaStore::open_shared(&root, account, scope.clone()).unwrap();
    store.activate().unwrap();
    let mut binding = AgentBinding {
        campus: ubaa_ai::agent::tools::Campus::Unknown,
        academic: ubaa_ai::agent::tools::Academic::Unknown,
        account_id: account.into(),
        auth_generation: 1,
        recipient_id: "模型".into(),
        session_id: "对话".into(),
        guard: Some(scope.clone()),
        backend: None,
        memories: None,
    };
    let attach = |store| super::super::backend::Handles {
        client: &client,
        agenda: Some(RustAutoOpaque::new(BridgeAgendaStore { store })),
        memories: None,
        route: None,
        offline: true,
    };
    let foreign = ubaa_core::facade::AccountFence::new(1);
    assert!(
        attach(store.clone().with_account_fence(foreign))
            .attach(&mut binding, Campus::Beijing)
            .is_err()
    );
    attach(store).attach(&mut binding, Campus::Beijing).unwrap();
    let backend = binding.backend.unwrap();
    let query = || {
        ReadQuery::Timeline(TimelineQuery {
            start_date: "2026-12-15".parse().unwrap(),
            end_date: "2026-12-16".parse().unwrap(),
            sources: vec!["agenda".into(), "bookings".into()],
            hidden_only: None,
        })
    };
    let CampusFacts::Timeline(rows) = backend.read(account, 1, query()).await.unwrap() else {
        panic!()
    };
    assert_eq!(rows.missing_sources, ["bookings"]);
    Box::pin(check_writes(&backend, account)).await;
    let CampusFacts::Timeline(after) = backend.read(account, 1, query()).await.unwrap() else {
        panic!()
    };
    assert_eq!(after.items.len(), 1);
    assert_eq!(after.items[0].all_day, Some(true));
    assert!(matches!(
        backend.read("乙", 1, query()).await,
        Err(ReadError::Stale)
    ));
    assert!(matches!(
        backend.read(account, 2, query()).await,
        Err(ReadError::Stale)
    ));
    if revoke {
        client.revoke_account_generation();
        assert!(scope.check().is_err());
        client.bind_account_generation(2, true, None).unwrap();
        assert!(matches!(
            backend.read(account, 1, query()).await,
            Err(ReadError::Stale)
        ));
        client.bind_account_generation(1, true, None).unwrap();
    } else {
        assert!(client.dispose().await.is_ok());
    }
    assert!(matches!(
        backend.read(account, 1, query()).await,
        Err(ReadError::Stale)
    ));
}
