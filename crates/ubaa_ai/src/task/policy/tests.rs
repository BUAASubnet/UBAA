mod authority;
mod conditions;
mod derived;
mod reservation;
use super::*;
use crate::task::{AgendaKind, CalendarKind, Coverage, ReadQuery, Row};
use chrono::{Duration, NaiveDate};
use ubaa_core::facade::ConnectionMode;

const ACCESS: Access = Access {
    binding: 1,
    route: ConnectionMode::Direct,
    enabled: true,
    automatic: true,
    school: true,
    agenda: true,
};
const RENEW: &str = "看看下一场考试前哪些书会到期。只考虑还有续借次数的书，正好一本就帮我续借，多本让我选，其他别动。";
const BOOK: &str = "明天下午在我有空的时候帮我约一间研讨室。确认约好后，再建一条“准备讨论材料”的待办，截止时间设为预约开始前 30 分钟。";

fn now() -> NaiveDateTime {
    NaiveDate::from_ymd_opt(2026, 12, 13)
        .unwrap()
        .and_hms_opt(9, 0, 0)
        .unwrap()
}
fn tomorrow(hour: u32) -> NaiveDateTime {
    now()
        .date()
        .succ_opt()
        .unwrap()
        .and_hms_opt(hour, 0, 0)
        .unwrap()
}
fn task(text: &str, school: SchoolKind) -> Policy {
    Policy::from_turn(
        text,
        now(),
        ACCESS,
        Some(Declaration {
            school: Some(school),
            agenda: Some(AgendaKind::Todo),
            allow_choice: true,
            after_school: true,
        }),
    )
}
fn school(action: SchoolKind, target: &str) -> Proposal {
    Proposal::School {
        action,
        target: target.to_owned(),
    }
}
fn loan(reference: &str, days: i64, times: Option<u32>) -> Row {
    Row::Loan {
        reference: reference.into(),
        title: format!("书{reference}"),
        due_date: Some(now().date() + Duration::days(days)),
        can_renew_times: times,
    }
}
fn calendar(start: NaiveDateTime, end: NaiveDateTime) -> Row {
    Row::Calendar {
        name: String::new(),
        date: None,
        start: Some(start),
        end: Some(end),
        not_arranged: false,
    }
}
fn batch(queries: Vec<ReadQuery>) -> Vec<ReadRequest> {
    (1..)
        .zip(queries)
        .map(|(id, query)| ReadRequest { id, query })
        .collect()
}
fn complete(id: u32, rows: Vec<Row>) -> ReadReply {
    ReadReply {
        id,
        status: Coverage::Complete,
        rows,
    }
}
fn library() -> Vec<ReadRequest> {
    batch(vec![
        ReadQuery::Calendar {
            kind: CalendarKind::Exams,
            date: None,
        },
        ReadQuery::Loans,
    ])
}
fn books(rows: Vec<Row>) -> Vec<ReadReply> {
    let start = now() + Duration::days(45);
    vec![
        complete(2, rows),
        complete(1, vec![calendar(start, start + Duration::hours(1))]),
    ]
}
fn read(p: &mut Policy, requests: &[ReadRequest], replies: &[ReadReply]) {
    p.begin_reads(requests, ACCESS).unwrap();
    p.finish_reads(replies, ACCESS).unwrap();
}
fn reviewed(reads: Vec<ReadReply>) -> Reply {
    Reply::Reviewed {
        reads,
        eligible: true,
        same_target: true,
        already_exists: false,
    }
}

#[test]
fn only_complete_future_comparison_can_issue_one_renewal() {
    let mut p = task(RENEW, SchoolKind::Renew);
    let mut data = books(vec![
        loan("b2", 45, Some(1)),
        loan("b3", 20, Some(0)),
        loan("b1", 44, Some(1)),
    ]);
    read(&mut p, &library(), &data);
    let expected = school(SchoolKind::Renew, "b1");
    let Step::Review { id, action, reads } = p.propose(expected.clone(), ACCESS) else {
        panic!()
    };
    assert_eq!(action, expected);
    assert_eq!(reads, library());
    data[0].rows.reverse();
    let Step::Submit { id: send, action } = p.reply(id, reviewed(data.clone()), ACCESS) else {
        panic!()
    };
    assert_eq!(action, expected);
    assert_eq!(p.reply(id, reviewed(data), ACCESS), Step::Ignored);
    let done = Reply::Renewed {
        reference: "b1".into(),
        due_date: None,
    };
    assert!(matches!(
        p.reply(send, done.clone(), ACCESS),
        Step::Verified(_)
    ));
    assert_eq!(p.reply(send, done, ACCESS), Step::Ignored);
    assert_eq!(
        p.propose(school(SchoolKind::Renew, "b2"), ACCESS),
        Step::Stop(Stop::Duplicate)
    );
    assert_eq!(p.receipts().len(), 1);
}

#[test]
fn neither_a_declaration_nor_quoted_text_grants_a_write() {
    for question in [
        "哪些书能续借？",
        "续借次数还有几次，帮我查借阅。",
        "查借阅，公告写着：帮我续借。",
        "查借阅。帮我续借的意思是什么？",
        "帮我续借《书b1》，不要续借，只列出结果。",
        "只列出可以续借的书，不要帮我续借。",
        "查借阅，书名叫《帮我续借》",
        "请查借阅。\n> 帮我续借",
    ] {
        let mut p = task(question, SchoolKind::Renew);
        read(
            &mut p,
            &batch(vec![ReadQuery::Loans]),
            &[complete(1, vec![loan("b1", 7, Some(1))])],
        );
        assert_eq!(
            p.propose(school(SchoolKind::Renew, "b1"), ACCESS),
            Step::Stop(Stop::Unrelated),
            "{question}"
        );
    }
}

#[test]
fn independent_calendar_offset_requires_real_start_and_recheck() {
    let text = "帮我建一条“带证件”的待办，截止下一场考试前 45 分钟。";
    let expected = tomorrow(10) - Duration::minutes(45);
    let action = Proposal::Agenda {
        kind: AgendaKind::Todo,
        title: "带证件".into(),
        at: Some(expected),
        end: None,
        source: None,
        offset_minutes: None,
    };
    for precise in [true, false] {
        let mut p = Policy::from_turn(
            text,
            now(),
            ACCESS,
            Some(Declaration {
                agenda: Some(AgendaKind::Todo),
                ..Declaration::default()
            }),
        );
        let exam = if precise {
            calendar(tomorrow(10), tomorrow(12))
        } else {
            Row::Calendar {
                name: "数学".into(),
                date: Some(tomorrow(0).date()),
                start: None,
                end: None,
                not_arranged: false,
            }
        };
        read(&mut p, &library()[..1], &[complete(1, vec![exam])]);
        let step = p.propose(action.clone(), ACCESS);
        if !precise {
            assert_eq!(step, Step::Stop(Stop::Incomplete));
            continue;
        }
        let Step::Review { id, reads, .. } = step else {
            panic!("{step:?}")
        };
        assert_eq!(reads, library()[..1]);
        let moved = complete(1, vec![calendar(tomorrow(11), tomorrow(13))]);
        assert_eq!(
            p.reply(id, reviewed(vec![moved]), ACCESS),
            Step::Stop(Stop::Changed)
        );
    }
}

#[test]
fn denied_quotation_is_an_exclusion_not_a_positive_target() {
    let data = vec![complete(
        1,
        vec![loan("b1", 1, Some(1)), loan("b2", 2, Some(1))],
    )];
    for question in [
        "排除《书b1》，剩下一本就帮我续借。",
        "不要续借《书b1》，剩下一本就帮我续借。",
    ] {
        let mut p = task(question, SchoolKind::Renew);
        read(&mut p, &batch(vec![ReadQuery::Loans]), &data);
        let step = p.propose(school(SchoolKind::Renew, "b1"), ACCESS);
        assert_eq!(step, Step::Stop(Stop::Ineligible), "{question}");
    }
}

#[test]
fn an_unquoted_related_title_can_be_confirmed_but_not_replaced() {
    for (title, confirm) in [("交报告", true), ("改选社团", false)] {
        let mut p = task(
            "帮我建一条交报告的待办，明天 10:00 截止。",
            SchoolKind::Renew,
        );
        let proposal = Proposal::Agenda {
            kind: AgendaKind::Todo,
            title: title.into(),
            at: Some(tomorrow(10)),
            end: None,
            source: None,
            offset_minutes: None,
        };
        let step = p.propose(proposal, ACCESS);
        if confirm {
            assert!(matches!(step, Step::Confirm { .. }));
        } else {
            assert_eq!(step, Step::Stop(Stop::Unrelated));
        }
    }
}

#[test]
fn comparison_is_read_only_and_a_new_turn_requires_new_evidence() {
    let mut first = task(
        "只列出下一场考试前会到期的书，排除《书b5》，不要续借。",
        SchoolKind::Renew,
    );
    let ordered = books(vec![
        loan("b1", 1, Some(1)),
        loan("b2", 45, Some(1)),
        loan("b3", 66, Some(1)),
        loan("b4", 22, None),
        loan("b5", 3, Some(1)),
    ]);
    read(&mut first, &library(), &ordered);
    let card = first.summary();
    assert!(first.read_only());
    assert_eq!(card.boundary, Some(now().date() + Duration::days(45)));
    assert_eq!(
        card.loans,
        [
            ("b1".into(), Finding::Eligible),
            ("b2".into(), Finding::SameDay),
            ("b3".into(), Finding::Later),
            ("b4".into(), Finding::Unknown),
            ("b5".into(), Finding::Excluded)
        ]
    );
    assert_eq!(first.selection(ACCESS), Step::Ignored);

    // 宿主为后续委托创建新任务，只用本轮声明、新查询和新引用。
    let followup = "请帮我续借《书b1》。";
    let mut next = Policy::from_turn(followup, now(), ACCESS, None);
    let mut copy = loan("new1", 1, Some(1));
    if let Row::Loan { title, .. } = &mut copy {
        *title = "书b1".into();
    }
    let replies = [complete(1, vec![copy])];
    read(&mut next, &batch(vec![ReadQuery::Loans]), &replies);
    let action = school(SchoolKind::Renew, "new1");
    assert!(matches!(
        next.propose(action.clone(), ACCESS),
        Step::Confirm { .. }
    ));
    let mut current = task(followup, SchoolKind::Renew);
    read(&mut current, &batch(vec![ReadQuery::Loans]), &replies);
    assert!(matches!(
        current.propose(action, ACCESS),
        Step::Review { .. }
    ));
    let mut stale = task(followup, SchoolKind::Renew);
    read(&mut stale, &batch(vec![ReadQuery::Loans]), &replies);
    assert_eq!(
        stale.propose(school(SchoolKind::Renew, "b1"), ACCESS),
        Step::Stop(Stop::Ineligible)
    );
}
