mod authority;
mod continuation;
mod orders;
mod planning;
use super::*;
use crate::task::{
    CalendarKind, Coverage, Proposal, ReadQuery, ReadReply, Row, VerifiedReceipt,
    mock::{calls, scripted, tool},
    policy::{Access, Reply, Step, Stop},
};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use serde_json::json;
use ubaa_core::facade::ConnectionMode;

pub(super) const RENEW: &str = "看看下一场考试前哪些书会到期。只考虑还有续借次数的书，正好一本就帮我续借，多本让我选，其他别动。";
pub(super) const BOOK: &str = "明天下午在我有空的时候帮我约一间研讨室。确认约好后，再建一条“准备讨论材料”的待办，截止时间设为预约开始前 30 分钟。";
const LIMITS: Limits = Limits {
    requests: 5,
    tools: 8,
};
fn access() -> TaskAccess {
    TaskAccess {
        account: "local".into(),
        generation: 1,
        service: "demo".into(),
        access: Access {
            catalog: crate::task::local::Catalog::BASIC,
            binding: 1,
            route: ConnectionMode::Direct,
            enabled: true,
            automatic: true,
        },
        categories: vec![
            Category::Loans,
            Category::Calendar,
            Category::Venues,
            Category::Agenda,
        ],
    }
}
fn start(
    q: &str,
    profile: &TaskAccess,
    script: impl IntoIterator<Item = MockHttpResponse>,
) -> (TaskSession, SequencedHttpClient) {
    let (ai, http) = scripted(script);
    let task = TaskSession::new(
        &ai,
        q,
        "2026-12-13T09:00:00".parse().unwrap(),
        profile.clone(),
        LIMITS,
        None,
    )
    .unwrap();
    (task, http)
}
fn read_only() -> [MockHttpResponse; 1] {
    [calls([
        tool("l", "query_loans", json!({"independent":true})),
        tool(
            "e",
            "query_calendar",
            json!({"independent":true,"kind":"exams"}),
        ),
    ])]
}
fn renew(declare: bool) -> [MockHttpResponse; 2] {
    [
        calls([
            tool(
                "l",
                "query_loans",
                if declare {
                    json!({"independent":true,"school":"renew","before_next":"exams","observe":true})
                } else {
                    json!({"independent":true,"before_next":"exams","observe":true})
                },
            ),
            tool(
                "e",
                "query_calendar",
                json!({"independent":true,"kind":"exams"}),
            ),
        ]),
        calls([tool(
            "r",
            "propose_school_action",
            json!({"action":"renew","target":"b1"}),
        )]),
    ]
}
fn row(id: u32, row: Row) -> ReadReply {
    ReadReply {
        id,
        status: Coverage::Complete,
        rows: vec![row],
    }
}
fn library() -> Vec<ReadReply> {
    vec![
        row(
            2,
            Row::Calendar {
                name: "甲".into(),
                date: Some("2027-02-01".parse().unwrap()),
                start: None,
                end: None,
                not_arranged: false,
            },
        ),
        row(
            1,
            Row::Loan {
                reference: "b1".into(),
                title: "乙".into(),
                due_date: Some("2027-01-31".parse().unwrap()),
                can_renew_times: Some(1),
            },
        ),
    ]
}
fn reviewed(reads: Vec<ReadReply>) -> Response {
    Response::Action(Reply::Reviewed {
        reads,
        same_target: true,
        eligible: true,
        already_exists: false,
    })
}
fn need(event: Event) -> (Ticket, Request) {
    let Event::Need { ticket, request } = event else {
        panic!("{event:?}")
    };
    (ticket, request)
}
async fn read(task: &mut TaskSession, profile: &TaskAccess, rows: Vec<ReadReply>) -> Event {
    let (ticket, request) = need(task.next(profile).await);
    assert!(matches!(request,Request::Reads(ref reads) if reads.len()==2));
    assert!(
        matches!(task.resume(ticket,Response::Reads(rows),profile),Event::Delivery(d) if d.cards.len()==2)
    );
    task.next(profile).await
}

#[tokio::test]
async fn grant_by_source_then_stop_at_local_delivery_without_second_request() {
    let mut profile = access();
    profile.categories.clear();
    let (mut task, http) = start("只查借阅和考试", &profile, read_only());
    let (first, request) = need(task.next(&profile).await);
    assert_eq!(request, Request::Permission(Category::Loans));
    assert_eq!(
        task.resume(first, Response::Action(Reply::Confirm(true)), &profile),
        Event::Ignored
    );
    let (second, request) = need(task.resume(first, Response::Permission(true), &profile));
    assert_eq!(request, Request::Permission(Category::Calendar));
    assert_eq!(task.required_categories().len(), 0);
    assert_eq!(
        task.resume(first, Response::Permission(true), &profile),
        Event::Ignored
    );
    let (ticket, request) = need(task.resume(second, Response::Permission(true), &profile));
    assert!(
        matches!(request,Request::Reads(ref batch) if batch[0].query==ReadQuery::Loans && matches!(batch[1].query,ReadQuery::Calendar{kind:CalendarKind::Exams,..}))
    );
    assert!(matches!(
        task.resume(ticket, Response::Reads(library()), &profile),
        Event::Delivery(_)
    ));
    assert_eq!(task.next(&profile).await, Event::Finished(Stop::Finished));
    assert_eq!(http.requests().len(), 1);
    assert_eq!(task.writes().len(), 0);
}

#[tokio::test]
async fn only_verified_single_renewal_gets_one_submit_then_one_readback() {
    let profile = access();
    let (mut task, http) = start(RENEW, &profile, renew(true));
    let (review, req) = need(read(&mut task, &profile, library()).await);
    assert!(matches!(req, Request::Action(Step::Review { .. })));
    let (submit, req) = need(task.resume(review, reviewed(library()), &profile));
    assert!(
        matches!(req,Request::Action(Step::Submit{action:Proposal::School{ref target,..},..}) if target=="b1")
    );
    assert_eq!(task.phase(), Phase::Executing);
    assert!(task.automatic_submit());
    assert_eq!(
        task.required_categories(),
        [Category::Loans, Category::Calendar]
    );
    assert_eq!(
        task.resume(review, reviewed(library()), &profile),
        Event::Ignored
    );
    assert_eq!(task.writes()[0].status, WriteStatus::PossiblySent);
    let (check, req) = need(task.resume(submit, Response::Interrupted, &profile));
    assert!(matches!(
        req,
        Request::Action(Step::Check { order_id: None, .. })
    ));
    assert_eq!(
        task.resume(submit, Response::Interrupted, &profile),
        Event::Ignored
    );
    assert_eq!(task.phase(), Phase::Checking);
    let result = || {
        Response::Action(Reply::Renewed {
            reference: "b1".into(),
            due_date: Some("2027-03-01".parse().unwrap()),
        })
    };
    assert_eq!(
        task.resume(check, result(), &profile),
        Event::Finished(Stop::Finished)
    );
    assert_eq!(task.resume(check, result(), &profile), Event::Ignored);
    assert!(
        matches!(task.writes(),[WriteRecord{status:WriteStatus::Verified(VerifiedReceipt::Renewed{reference,..}),..}] if reference=="b1")
    );
    assert_eq!(http.requests().len(), 2);
}
