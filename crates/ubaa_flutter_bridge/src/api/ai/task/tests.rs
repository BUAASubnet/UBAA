use super::{facts::Facts, types::*};
use crate::api::{
    ai::{BridgeAiTurn, history::BridgeAiHistory},
    campus::{BridgeLibraryLoan, BridgeLibraryLoanStatus, BridgeLibraryLoans},
    client::BridgeConnectionMode,
};
use ubaa_ai::task::{Coverage, ReadQuery, ReadRequest, Row};

fn books(ids: &[&str]) -> BridgeTaskReadResult {
    BridgeTaskReadResult {
        id: 7,
        coverage: BridgeTaskCoverage::Complete,
        resolved_route: Some(BridgeConnectionMode::Direct),
        fetched_at_ms: Some(1),
        loans: Some(BridgeLibraryLoans {
            entries: ids
                .iter()
                .map(|id| BridgeLibraryLoan {
                    id: (*id).into(),
                    title: "同名图书".into(),
                    author: None,
                    loan_date: None,
                    due_date: Some("2026-12-24 09:00:00".into()),
                    renew_times: Some(0),
                    can_renew_times: Some(1),
                    status: BridgeLibraryLoanStatus::Normal,
                    location: None,
                })
                .collect(),
            total: u32::try_from(ids.len()).unwrap(),
        }),
        venues: vec![],
    }
}

fn loans() -> ReadRequest {
    ReadRequest {
        id: 7,
        query: ReadQuery::Loans,
    }
}

#[test]
fn 复读按原借阅身份匹配且保留原始应还值() {
    let mut facts = Facts::empty();
    let first = facts
        .business(&loans(), books(&["first", "second"]), false)
        .unwrap();
    let second = facts
        .business(&loans(), books(&["second", "first"]), true)
        .unwrap();
    assert_eq!(first.rows[0], second.rows[1]);
    let Row::Loan { reference, .. } = &first.rows[0] else {
        panic!()
    };
    assert_ne!(reference, "first");
    let baseline = facts.loan(reference).unwrap();
    assert_eq!(baseline.loan_id, "first");
    assert_eq!(baseline.due_date.as_deref(), Some("2026-12-24 09:00:00"));
    let mut changed = books(&["first", "second"]);
    changed.loans.as_mut().unwrap().entries[0].renew_times = Some(1);
    let fresh = facts.business(&loans(), changed, true).unwrap();
    let Row::Loan {
        reference: changed, ..
    } = &fresh.rows[0]
    else {
        panic!()
    };
    assert_ne!(changed, reference);
    assert!(facts.loan(changed).is_none());
    assert_eq!(fresh.rows[1], first.rows[1]);
}

#[test]
fn 借阅受限或缺页不能变成完整空集() {
    let mut facts = Facts::empty();
    let mut missing = books(&[]);
    missing.loans.as_mut().unwrap().total = 2;
    assert_eq!(
        facts.business(&loans(), missing, false).unwrap().status,
        Coverage::Partial
    );
    let mut denied = books(&["first"]);
    denied.resolved_route = Some(BridgeConnectionMode::WebVpn);
    let result = facts.business(&loans(), denied, false).unwrap();
    assert_eq!(result.status, Coverage::Unsupported);
    assert_eq!(result.rows.len(), 0);
}

fn access() -> BridgeTaskAccess {
    BridgeTaskAccess {
        guide: false,
        memory: false,
        records: true,
        files: true,
        account: "b".repeat(32),
        generation: 1,
        service: "A".into(),
        binding: 1,
        enabled: true,
        school: true,
        agenda: true,
        categories: vec![BridgeTaskCategory::Loans, BridgeTaskCategory::Calendar],
    }
}

async fn conversation(root: &std::path::Path) -> (BridgeAiTurn, BridgeAiHistory, String) {
    use crate::api::shared_account::BridgeSharedAccount;
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), value).unwrap();
    }
    let dir = root.to_string_lossy().into_owned();
    let scope = BridgeSharedAccount::capture(dir.clone(), 1, false).unwrap();
    let db = BridgeAiHistory::open(dir, access().account).await.unwrap();
    let id = db.create("A".into(), "借阅".into()).await.unwrap();
    let turn = BridgeAiTurn::open(
        &scope,
        "http://127.0.0.1:8080".into(),
        "demo".into(),
        String::new(),
        None,
    )
    .unwrap();
    (turn, db, id)
}

#[tokio::test]
async fn 同轮只能启动一次且只读不能提权() {
    let root = ubaa_test_support::test_temp_dir("bridge-task-history").unwrap();
    let (turn, db, id) = conversation(&root).await;
    let page = db.conversation("A".into(), id.clone());
    let prompt = "下一场考试前会到期的书还有几本？";
    let (mut run, active) = turn.start(&page, prompt, true, access()).unwrap();
    assert!(!active.access.catalog.business && !active.access.catalog.files);
    assert!(!active.access.catalog.school && !active.access.catalog.agenda);
    assert!(turn.start(&page, prompt, false, access()).is_err());
    let _ = run.session.cancel();
    assert_eq!(db.messages(id).await.unwrap().messages.len(), 0);
}

#[test]
fn 日程只投影已计算的实际时间() {
    use ubaa_ai::task::{AgendaKind, Proposal};
    let action = Proposal::Agenda {
        kind: AgendaKind::Todo,
        title: "准备材料".into(),
        at: Some("2026-12-24T13:40:00".parse().unwrap()),
        end: None,
        source: None,
    };
    let content = Facts::empty()
        .action(&action, None)
        .unwrap()
        .content
        .unwrap();
    assert_eq!(content.due.unwrap().rfc3339, "2026-12-24T13:40:00+08:00");
    assert!(content.start.is_none() && content.end.is_none());
}

#[test]
fn 复查场地不能切换路线或替换时段且备注不外发() {
    use crate::api::read::BridgeCgyyReservationTarget;
    use BridgeConnectionMode::{Direct, WebVpn};
    let request = ReadRequest {
        id: 8,
        query: ReadQuery::Venues {
            date: "2026-12-24".parse().unwrap(),
            campus: None,
        },
    };
    let venue = |route, time_id| BridgeTaskReadResult {
        id: 8,
        coverage: BridgeTaskCoverage::Complete,
        resolved_route: Some(route),
        fetched_at_ms: Some(1),
        loans: None,
        venues: vec![BridgeTaskVenue {
            levels: vec!["合成场地".into()],
            start: super::project::time("2026-12-24T14:00:00".parse().unwrap()),
            end: super::project::time("2026-12-24T15:00:00".parse().unwrap()),
            available: true,
            restriction: Some("仅在本机显示的备注".into()),
            targets: vec![BridgeCgyyReservationTarget {
                venue_site_id: 10,
                reservation_date: "2026-12-24".into(),
                space_id: 11,
                time_id,
                venue_space_group_id: None,
                time_ordinal: 0,
            }],
        }],
    };
    let mut facts = Facts::empty();
    let result = facts.business(&request, venue(Direct, 3), false).unwrap();
    let Row::Venue { restriction, .. } = &result.rows[0] else {
        panic!()
    };
    assert_eq!(restriction.as_deref(), Some("受限"));
    assert!(facts.business(&request, venue(WebVpn, 3), true).is_err());
    let other = facts.business(&request, venue(Direct, 4), true).unwrap();
    let Row::Venue { reference, .. } = &other.rows[0] else {
        panic!()
    };
    assert!(
        facts
            .action(
                &ubaa_ai::task::Proposal::School {
                    action: ubaa_ai::task::SchoolKind::Reserve,
                    target: reference.clone()
                },
                None
            )
            .is_err()
    );
}

#[tokio::test]
async fn 重开历史只保留助手卡片摘要且刷新不能沿用旧修订() {
    use super::history::{BridgeAiHistoryCardKey, BridgeAiHistoryCardKind};
    use ubaa_ai::task::host::{Delivery, ReadCard};
    let root = ubaa_test_support::test_temp_dir("bridge-task-cards").unwrap();
    let (turn, db, id) = conversation(&root).await;
    let page = db.conversation("A".into(), id.clone());
    let prompt = "下一场考试前会到期的书还有几本？";
    let (mut run, active) = turn.start(&page, prompt, true, access()).unwrap();
    let data = run
        .facts
        .business(&loans(), books(&["first"]), false)
        .unwrap();
    let delivery = Delivery {
        cards: vec![ReadCard {
            source: ReadQuery::Loans,
            data,
        }],
        ..Delivery::default()
    };
    let live = run.cards(delivery.clone());
    assert_eq!(live.cards[0].rows[0].reference.as_deref(), Some("b1"));
    run.cards(delivery);
    turn.task_history(&page, &active)
        .unwrap()
        .finish(prompt, "已查询", 1, run.history_cards)
        .unwrap();
    let preview = db.messages(id).await.unwrap();
    let [user, answer] = preview.messages.as_slice() else {
        panic!()
    };
    assert!(user.from_user && user.cards.is_empty() && !answer.from_user);
    let [card] = answer.cards.as_slice() else {
        panic!()
    };
    assert!(matches!(card.kind, BridgeAiHistoryCardKind::Loans));
    assert_eq!(card.fetched_at_ms, 1);
    assert!(card.refreshable && !card.linked && card.rows[0].reference.is_none());
    let key = || BridgeAiHistoryCardKey {
        revision: preview.revision,
        turn: 0,
        card: 0,
    };
    let query = turn.history_card_query(&page, access(), key()).unwrap();
    assert!(matches!(query.kind, BridgeTaskReadKind::Loans));
    turn.task_history(&page, &active)
        .unwrap()
        .finish("继续", "已查询", 1, vec![])
        .unwrap();
    assert!(turn.history_card_query(&page, access(), key()).is_err());
}

#[tokio::test]
async fn 续借结果未知只按原路线和原身份读回() {
    use crate::api::{client::BridgeErrorCode, read::BridgeCallerPinnedLibraryLoans};
    use BridgeConnectionMode::{Direct, WebVpn};
    use ubaa_ai::task::{
        Proposal, SchoolKind,
        policy::{Reply, Step},
        session::{Request, Response, WriteStatus},
    };
    let root = ubaa_test_support::test_temp_dir("bridge-task-unknown").unwrap();
    let (turn, db, id) = conversation(&root).await;
    let page = db.conversation("A".into(), id);
    let (mut run, _) = turn
        .start(&page, "只有一本就帮我续借", false, access())
        .unwrap();
    run.facts
        .business(&loans(), books(&["first"]), false)
        .unwrap();
    run.writes.push(super::WriteData {
        route: None,
        order_id: None,
        outcome: None,
        error: None,
        item: None,
        reported: Some(WriteStatus::PossiblySent),
    });
    let action = Proposal::School {
        action: SchoolKind::Renew,
        target: "b1".into(),
    };
    let submit = Request::Action(Step::Submit {
        id: 1,
        action: action.clone(),
    });
    let reply = |kind| BridgeTaskReply {
        recalled: None,
        record_results: None,
        local_status: None,
        local_summary: None,
        kind,
        accepted: None,
        reference: None,
        reads: vec![],
        review: None,
        result: None,
        check: None,
    };
    let mut result = reply(BridgeTaskReplyKind::Result);
    result.result = Some(BridgeTaskResult {
        outcome: BridgeTaskOutcome::Unknown,
        resolved_route: Some(Direct),
        error_code: Some(BridgeErrorCode::OutcomeUnknown),
        cgyy_receipt: None,
        agenda_item: None,
    });
    let unknown = Some(Response::Action(Reply::Unknown));
    assert_eq!(
        run.response(&submit, result, &turn.guard).await.unwrap(),
        unknown
    );
    let check = Request::Action(Step::Check {
        id: 1,
        action,
        order_id: None,
        reads: vec![],
    });
    for (route, id, expected) in [
        (WebVpn, "first", Response::Action(Reply::Unknown)),
        (Direct, "second", Response::Action(Reply::Unknown)),
        (Direct, "first", Response::Unchanged),
    ] {
        let mut read = reply(BridgeTaskReplyKind::Check);
        read.check = Some(BridgeTaskCheck {
            loans: Some(BridgeCallerPinnedLibraryLoans {
                data: books(&[id]).loans.unwrap(),
                pinned_route: route,
            }),
            order: None,
        });
        assert_eq!(
            run.response(&check, read, &turn.guard).await.unwrap(),
            Some(expected)
        );
    }
}

#[tokio::test]
async fn 接管中断会写入脱敏摘要并让旧等待单失效() {
    use super::Waiting;
    use ubaa_ai::task::session::{Request, Ticket};
    let root = ubaa_test_support::test_temp_dir("bridge-task-supersede").unwrap();
    let (turn, db, id) = conversation(&root).await;
    let page = db.conversation("A".into(), id.clone());
    let prompt = "查一下成绩并帮我安排复习";
    let (run, _) = turn.start(&page, prompt, false, access()).unwrap();
    let ticket = Ticket { task: 1, serial: 1 };
    turn.park(Waiting {
        ticket,
        request: Request::Authenticate,
        run,
        planning: false,
    })
    .unwrap();
    assert!(turn.supersede_task());
    assert!(!turn.task_current(ticket.into(), access()));
    let preview = db.messages(id).await.unwrap();
    assert_eq!(preview.messages.len(), 2);
    assert!(preview.messages[0].from_user);
    assert!(preview.messages[1].text.contains("中止"));
}

#[tokio::test]
async fn 排期或日程确认等待期间被新消息替代仍保存脱敏上下文() {
    use super::Waiting;
    use ubaa_ai::task::session::{Request, Ticket};
    let root = ubaa_test_support::test_temp_dir("bridge-task-supersede-plan").unwrap();
    let (turn, db, id) = conversation(&root).await;
    let page = db.conversation("A".into(), id.clone());
    let prompt = "明天下午四点到五点建项目分工日程";
    let (run, _) = turn.start(&page, prompt, false, access()).unwrap();
    let ticket = Ticket { task: 1, serial: 1 };
    turn.park(Waiting {
        ticket,
        request: Request::Authenticate,
        run,
        planning: true,
    })
    .unwrap();
    assert!(!turn.task_current(ticket.into(), access()));
    assert!(turn.supersede_task());
    let preview = db.messages(id).await.unwrap();
    assert_eq!(preview.messages.len(), 2);
    assert_eq!(preview.messages[0].text, prompt);
    assert!(preview.messages[1].text.contains("中止"));
}

#[tokio::test]
async fn 本地记录与业务摘要会投影结构化事实() {
    use crate::api::ai::records::BridgeRecordState;
    use ubaa_ai::{
        RecordTopic,
        task::{
            local::{Command, Observation, Record},
            session::{Request, Response},
        },
    };
    let root = ubaa_test_support::test_temp_dir("bridge-task-local-facts").unwrap();
    let (turn, db, id) = conversation(&root).await;
    let page = db.conversation("A".into(), id);
    let (mut run, _) = turn.start(&page, "查我的成绩", false, access()).unwrap();
    let request = Request::Local(Command::Records(vec![Record {
        topic: RecordTopic::Grades,
        page: None,
        filter: None,
        extra: None,
        term: None,
        all_terms: false,
        day: None,
        period: None,
        row: None,
        card: None,
    }]));
    let reply = BridgeTaskReply {
        recalled: None,
        record_results: Some(vec![BridgeTaskRecordResult {
            state: BridgeRecordState::Shown,
            visible: 1,
            range: Some("2025-2026秋".into()),
            note: Some("共 1 门".into()),
            items: vec![BridgeTaskFactEntry {
                reference: Some("r1".into()),
                title: "高等数学".into(),
                detail: "95".into(),
                location: None,
                source: Some("教务".into()),
            }],
            truncated: false,
        }]),
        local_status: None,
        local_summary: None,
        kind: BridgeTaskReplyKind::Local,
        accepted: None,
        reference: None,
        reads: vec![],
        review: None,
        result: None,
        check: None,
    };
    let Some(Response::Local(Observation::Records(results))) =
        run.response(&request, reply, &turn.guard).await.unwrap()
    else {
        panic!("expected Observation::Records");
    };
    assert_eq!(results.len(), 1);
    assert_eq!(results[0].range.as_deref(), Some("2025-2026秋"));
    assert_eq!(results[0].items.len(), 1);
    assert_eq!(results[0].items[0].r#ref.as_deref(), Some("r1"));
    assert_eq!(results[0].items[0].title, "高等数学");
    assert_eq!(results[0].items[0].detail, "95");
}
