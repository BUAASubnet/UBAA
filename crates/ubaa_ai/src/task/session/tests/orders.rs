use super::*;
use crate::task::AgendaKind;

fn booking() -> [MockHttpResponse; 4] {
    [
        calls([
            tool("venue", "search_venues", json!({"date":"2026-12-14"})),
            tool(
                "free",
                "query_calendar",
                json!({"kind":"free","date":"2026-12-14"}),
            ),
        ]),
        calls([tool(
            "order",
            "propose_school_action",
            json!({"action":"reserve","target":"v2"}),
        )]),
        calls([tool(
            "todo",
            "propose_agenda",
            json!({"kind":"todo","title":"准备讨论材料","source":"v2","anchor":"start","offset_minutes":-30}),
        )]),
        crate::task::mock::answer("已预约并创建待办。"),
    ]
}
fn at(time: &str) -> NaiveDateTime {
    format!("2026-12-14T{time}:00").parse().unwrap()
}
fn free() -> ReadReply {
    row(
        2,
        Row::Calendar {
            name: String::new(),
            date: None,
            start: Some(at("14:00")),
            end: Some(at("16:00")),
            not_arranged: false,
        },
    )
}
fn rooms() -> Vec<ReadReply> {
    vec![
        row(
            1,
            Row::Venue {
                reference: "v2".into(),
                levels: vec!["乙室".into()],
                start: at("14:00"),
                end: at("15:00"),
                available: true,
                restriction: None,
            },
        ),
        free(),
    ]
}
fn order(id: i32) -> Response {
    Response::Action(Reply::Order {
        order_id: id,
        order_status: Some(1),
        check_status: Some(1),
        start: Some(at("14:10")),
        end: Some(at("15:10")),
        reads: vec![free()],
    })
}
fn approve(
    task: &mut TaskSession,
    profile: &TaskAccess,
    ticket: Ticket,
    reads: Vec<ReadReply>,
) -> Ticket {
    let confirm = || Response::Action(Reply::Confirm(true));
    let (review, r) = need(task.resume(ticket, confirm(), profile));
    assert!(matches!(r, Request::Action(Step::Review { .. })));
    assert_eq!(task.resume(ticket, confirm(), profile), Event::Ignored);
    let (submit, s) = need(task.resume(review, reviewed(reads), profile));
    assert!(matches!(s, Request::Action(Step::Submit { .. })));
    submit
}
async fn submit_order() -> (TaskSession, Ticket) {
    let profile = access();
    let (mut task, http) = start(BOOK, &profile, booking());
    let (confirm, request) = need(read(&mut task, &profile, rooms()).await);
    assert!(matches!(
        request,
        Request::Action(Step::Confirm {
            action: Proposal::School {
                action: SchoolKind::Reserve,
                ..
            },
            ..
        })
    ));
    let ticket = approve(&mut task, &profile, confirm, rooms());
    assert_eq!(
        task.required_categories(),
        [Category::Venues, Category::Calendar, Category::Agenda]
    );
    assert_eq!(http.requests().len(), 2);
    (task, ticket)
}

#[tokio::test]
async fn actual_order_precedes_separate_agenda_confirmation_and_survives_failure() {
    let profile = access();
    for fail_agenda in [false, true] {
        let (mut task, submit) = submit_order().await;
        let submitted = || Response::Action(Reply::Submitted { order_id: Some(97) });
        let (check, c) = need(task.resume(submit, submitted(), &profile));
        assert!(matches!(
            c,
            Request::Action(Step::Check {
                order_id: Some(97),
                ..
            })
        ));
        assert_eq!(task.resume(submit, submitted(), &profile), Event::Ignored);
        assert_eq!(task.writes().len(), 1);
        assert_eq!(task.resume(check, order(97), &profile), Event::Continue);
        let (confirm, next) = need(task.next(&profile).await);
        let Request::Action(Step::Confirm {
            action:
                Proposal::Agenda {
                    title,
                    at: Some(deadline),
                    ..
                },
            ..
        }) = next
        else {
            panic!("{next:?}")
        };
        assert_eq!(title, "准备讨论材料");
        assert_eq!(deadline, at("13:40"));
        assert!(
            matches!(task.writes()[0].status,WriteStatus::Verified(VerifiedReceipt::Reserved{start,..}) if start==at("14:10"))
        );
        assert_eq!(task.resume(check, order(97), &profile), Event::Ignored);
        let agenda = approve(&mut task, &profile, confirm, vec![]);
        let (result, expected) = if fail_agenda {
            (Reply::Failed, WriteStatus::NotSent)
        } else {
            (
                Reply::Created {
                    kind: AgendaKind::Todo,
                },
                WriteStatus::Verified(VerifiedReceipt::Created {
                    kind: AgendaKind::Todo,
                }),
            )
        };
        let resumed = task.resume(agenda, Response::Action(result), &profile);
        if fail_agenda {
            assert!(matches!(resumed, Event::Finished(_)));
        } else {
            assert_eq!(resumed, Event::Continue);
            assert_eq!(task.next(&profile).await, Event::Finished(Stop::Finished));
        }
        assert_eq!(task.writes()[1].status, expected);
        assert!(matches!(task.writes()[0].status, WriteStatus::Verified(_)));
    }
}

#[tokio::test]
async fn missing_mismatched_or_interrupted_order_cannot_authorize_the_todo() {
    for submitted in [
        Reply::Submitted { order_id: None },
        Reply::Submitted { order_id: Some(97) },
        Reply::Unknown,
    ] {
        let (mut task, submit) = submit_order().await;
        let (check, _) = need(task.resume(submit, Response::Action(submitted), &access()));
        assert_eq!(
            task.resume(check, order(99), &access()),
            Event::Finished(Stop::Unknown)
        );
        assert_eq!(task.writes().len(), 1);
        assert_eq!(task.writes()[0].status, WriteStatus::Unknown);
        assert_eq!(task.resume(check, order(97), &access()), Event::Ignored);
    }
}

#[tokio::test]
async fn reauthentication_after_submission_can_only_verify_the_same_order() {
    let profile = access();
    let (mut task, submit) = submit_order().await;
    let (check, req) = need(task.resume(
        submit,
        Response::Action(Reply::Submitted { order_id: Some(97) }),
        &profile,
    ));
    let (auth, _) = need(task.resume(check, Response::Authenticate, &profile));
    let (ai, http) = scripted([]);
    let mut new = profile;
    new.generation += 1;
    new.access.binding += 1;
    let (new_check, new_req) = need(task.handoff(auth, &ai, new.clone()));
    assert_eq!(new_req, req);
    assert_ne!(new_check, check);
    assert_eq!(task.resume(check, order(97), &new), Event::Ignored);
    assert_eq!(
        task.resume(new_check, order(97), &new),
        Event::Finished(Stop::Finished)
    );
    assert_eq!(task.writes().len(), 1);
    assert!(matches!(task.writes()[0].status, WriteStatus::Verified(_)));
    assert_eq!(task.usage().requests, 2);
    assert_eq!(http.requests().len(), 0);
}

#[tokio::test]
async fn free_time_permission_denial_returns_recoverable_error_and_never_reprompts() {
    let mut profile = access();
    profile.categories = vec![Category::Calendar];
    let (mut task, http) = start(
        BOOK,
        &profile,
        [
            calls([
                tool("venue", "search_venues", json!({"date":"2026-12-14"})),
                tool(
                    "free",
                    "query_calendar",
                    json!({"kind":"free","date":"2026-12-14"}),
                ),
            ]),
            calls([tool(
                "retry_free",
                "query_calendar",
                json!({"kind":"free","date":"2026-12-14"}),
            )]),
            crate::task::mock::answer("你拒绝了日程权限，已跳过忙闲查询。"),
        ],
    );
    let (venues, r) = need(task.next(&profile).await);
    assert_eq!(r, Request::Permission(Category::Venues));
    let (agenda, r) = need(task.resume(venues, Response::Permission(true), &profile));
    assert_eq!(r, Request::Permission(Category::Agenda));
    assert_eq!(
        task.resume(agenda, Response::Permission(false), &profile),
        Event::Continue
    );
    // 同轮再次请求已拒绝的 Agenda 类别，直接返回 permission_denied 并继续，不再重复弹窗。
    assert_eq!(task.next(&profile).await, Event::Continue);
    assert_eq!(task.next(&profile).await, Event::Finished(Stop::Finished));
    assert_eq!(
        task.take_message().as_deref(),
        Some("你拒绝了日程权限，已跳过忙闲查询。")
    );
    assert_eq!(http.requests().len(), 3);
    assert_eq!(task.writes().len(), 0);
}

#[tokio::test]
async fn changed_time_preserves_established_order_without_creating_the_follow_up() {
    let (mut task, submit) = submit_order().await;
    let (check, _) = need(task.resume(
        submit,
        Response::Action(Reply::Submitted { order_id: Some(97) }),
        &access(),
    ));
    let detail = Reply::Order {
        order_id: 97,
        order_status: Some(1),
        check_status: Some(1),
        start: Some(at("16:30")),
        end: Some(at("17:30")),
        reads: vec![free()],
    };
    assert_eq!(
        task.resume(check, Response::Action(detail), &access()),
        Event::Finished(Stop::Conflict)
    );
    assert_eq!(task.writes().len(), 1);
    assert_eq!(
        task.writes()[0].status,
        WriteStatus::Verified(VerifiedReceipt::Reserved {
            reference: "v2".into(),
            start: at("16:30"),
            end: at("17:30")
        })
    );
}
