mod authority;
use scope::{ActionTerms, Filter};
mod derived;
mod reservation;
use super::*;
use crate::task::{AgendaKind, CalendarKind, Coverage, ReadQuery, Row};
use chrono::{Duration, NaiveDate};
use ubaa_core::facade::ConnectionMode;

const ACCESS: Access = Access {
    catalog: crate::task::local::Catalog::BASIC,
    binding: 1,
    route: ConnectionMode::Direct,
    enabled: true,
    automatic: true,
};
const RENEW: &str = "看看下一场考试前哪些书会到期。只考虑还有续借次数的书，正好一本就帮我续借，多本让我选，其他别动。";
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
fn plan(queries: &[ReadRequest]) -> Plan {
    Plan {
        queries: queries
            .iter()
            .map(|q| (q.query.clone(), Filter::default()))
            .collect(),
        ..Plan::default()
    }
}
fn renewal(declare: bool) -> Policy {
    let mut p = Policy::new(now(), ACCESS);
    let mut spec = plan(&library());
    spec.queries[1].1.before_next = Some(CalendarKind::Exams);
    p.bind(
        &spec,
        RENEW,
        declare.then_some(Declaration {
            school: Some(SchoolKind::Renew),
            ..Declaration::default()
        }),
    );
    p
}
fn approve(p: &mut Policy, step: &Step) -> Step {
    let Step::Confirm { id, .. } = step else {
        panic!("{step:?}")
    };
    p.reply(*id, Reply::Confirm(true), ACCESS)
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
    let mut p = renewal(true);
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
