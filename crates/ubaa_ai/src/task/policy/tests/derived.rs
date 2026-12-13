use super::*;

fn times(kind: CalendarKind) -> ReadQuery {
    ReadQuery::Calendar {
        kind,
        date: Some(tomorrow(0).date()),
    }
}
fn facilities() -> ReadQuery {
    ReadQuery::Venues {
        date: tomorrow(0).date(),
        campus: Some("沙河".into()),
    }
}
fn venue(id: &str, name: &str, hour: u32) -> Row {
    Row::Venue {
        reference: id.into(),
        name: name.into(),
        start: tomorrow(hour),
        end: tomorrow(hour + 1),
        available: true,
        restriction: None,
    }
}
fn data() -> Vec<ReadReply> {
    vec![
        complete(
            1,
            vec![
                venue("r1", "南馆", 9),
                venue("r2", "北馆", 10),
                venue("r3", "西馆", 11),
            ],
        ),
        complete(
            2,
            vec![calendar(tomorrow(10) + Duration::minutes(25), tomorrow(11))],
        ),
    ]
}
const COMPARE: &str =
    "12 月 14 日 09:00 到 12:00，沙河校区哪些可约场次和个人占用不冲突？排除南馆。";
const CREATE: &str = "12月14日 09:00 到 12:00，查沙河场地和我的占用，排除南馆。只剩一场时按它的起止时间给我建一个叫「锻炼」的个人日程。不要帮我预约场地。";
fn event() -> Proposal {
    Proposal::Agenda {
        kind: AgendaKind::Event,
        title: "锻炼".into(),
        at: Some(tomorrow(11)),
        end: Some(tomorrow(12)),
        source: None,
        offset_minutes: None,
    }
}

#[test]
fn alias_and_equivalent_coverage_are_independent_of_order() {
    for kind in [CalendarKind::Free, CalendarKind::Busy] {
        let mut p = task(COMPARE, SchoolKind::Reserve);
        assert!(!p.read_complete());
        let mut partial = data().remove(0);
        partial.status = Coverage::Partial;
        read(&mut p, &batch(vec![facilities()]), &[partial]);
        assert!(!p.read_complete());
        let personal = if kind == CalendarKind::Free {
            complete(2, vec![calendar(tomorrow(11), tomorrow(12))])
        } else {
            data().remove(1)
        };
        read(
            &mut p,
            &[ReadRequest {
                id: 2,
                query: times(kind),
            }],
            &[personal],
        );
        assert!(p.read_complete());
        assert_eq!(
            p.summary().venues,
            [
                ("r1".into(), Finding::Excluded),
                ("r2".into(), Finding::Conflict),
                ("r3".into(), Finding::Eligible)
            ]
        );
        assert_eq!(
            p.propose(school(SchoolKind::Reserve, "r3"), ACCESS),
            Step::Stop(Stop::Unrelated)
        );
    }
}

#[test]
fn only_the_locally_derived_event_can_be_issued_and_all_sources_must_be_reviewed() {
    let requests = batch(vec![facilities(), times(CalendarKind::Busy)]);
    for change in 0..4 {
        let mut p = task(CREATE, SchoolKind::Reserve);
        let mut reads = data();
        read(&mut p, &requests, &reads);
        assert!(!p.read_complete());
        let step = p.propose(event(), ACCESS);
        let Step::Confirm { id, action } = step else {
            panic!("{step:?}")
        };
        assert_eq!(action, event());
        let Step::Review {
            id,
            reads: required,
            ..
        } = p.reply(id, Reply::Confirm(true), ACCESS)
        else {
            panic!()
        };
        assert_eq!(required, requests);
        match change {
            1 => reads[1].rows.push(calendar(tomorrow(11), tomorrow(12))),
            2 => reads[0].rows[2] = venue("other", "新馆", 11),
            3 => reads[1].status = Coverage::Failed,
            _ => {}
        }
        let step = p.reply(id, reviewed(reads), ACCESS);
        if change == 0 {
            assert!(matches!(step, Step::Submit { action, .. } if action == event()));
        } else {
            assert!(matches!(step, Step::Stop(_)), "{step:?}");
        }
        assert_eq!(p.reply(id, reviewed(data()), ACCESS), Step::Ignored);
    }
}

#[test]
fn no_matching_slot_cannot_be_replaced_by_a_fixed_window_or_a_school_action() {
    let requests = batch(vec![facilities(), times(CalendarKind::Busy)]);
    for action in [None, Some(event()), Some(school(SchoolKind::Reserve, "r3"))] {
        let mut p = task(CREATE, SchoolKind::Reserve);
        let mut reads = data();
        reads[1].rows = vec![calendar(tomorrow(10), tomorrow(12))];
        read(&mut p, &requests, &reads);
        match action {
            Some(proposal) => assert!(matches!(p.propose(proposal, ACCESS), Step::Stop(_))),
            None => assert_eq!(p.selection(ACCESS), Step::Stop(Stop::NoMatch)),
        }
    }
}

#[test]
fn calendar_and_free_window_support_independent_agenda_actions() {
    for (text, kind) in [
        (
            "2026年12月14日对照我的课表，按唯一一节课的时间给我建一个「锻炼」日程。",
            CalendarKind::Schedule,
        ),
        (
            "2026-12-14 的空档只有一个就给我创建日程「锻炼」。",
            CalendarKind::Free,
        ),
        (
            "明天 09:00 到 12:00，对照占用按剩下的唯一空档给我建一个「锻炼」日程。",
            CalendarKind::Busy,
        ),
    ] {
        let mut p = task(text, SchoolKind::Reserve);
        let original = if kind == CalendarKind::Busy {
            calendar(tomorrow(9), tomorrow(11))
        } else {
            calendar(tomorrow(11), tomorrow(12))
        };
        let replies = vec![complete(1, vec![original])];
        let requests = batch(vec![times(kind)]);
        read(&mut p, &requests, &replies);
        let step = p.propose(event(), ACCESS);
        let Step::Confirm { id, .. } = step else {
            panic!("{text}: {step:?}")
        };
        let Step::Review { id, reads, .. } = p.reply(id, Reply::Confirm(true), ACCESS) else {
            panic!()
        };
        assert_eq!(reads, requests);
        let Step::Submit { action, .. } = p.reply(id, reviewed(replies), ACCESS) else {
            panic!()
        };
        assert_eq!(action, event());
    }
}

#[test]
fn todo_uses_slot_end_and_does_not_require_school_authority() {
    let mut access = ACCESS;
    access.school = false;
    let text = "明天查沙河校区的场地，按唯一场次给我建一条「整理」待办，截止为结束后 15 分钟。不要帮我预约。";
    let mut p = Policy::from_turn(text, now(), access, None);
    let requests = batch(vec![facilities()]);
    let result = vec![complete(1, vec![venue("a", "南馆", 10)])];
    p.begin_reads(&requests, access).unwrap();
    p.finish_reads(&result, access).unwrap();
    let proposal = Proposal::Agenda {
        kind: AgendaKind::Todo,
        at: Some(tomorrow(11) + Duration::minutes(15)),
        title: "整理".into(),
        end: None,
        source: None,
        offset_minutes: None,
    };
    let Step::Confirm { id, .. } = p.propose(proposal.clone(), access) else {
        panic!()
    };
    let Step::Review { id, reads, .. } = p.reply(id, Reply::Confirm(true), access) else {
        panic!()
    };
    assert_eq!(reads, requests);
    let Step::Submit { action, .. } = p.reply(id, reviewed(result), access) else {
        panic!()
    };
    assert_eq!(proposal, action);
}

#[test]
fn conflicting_schedule_and_venue_require_rechecking_the_actual_schedule() {
    let text = "明天的沙河场地，选不与课表冲突的场次。排除南馆，剩一场才给我建「锻炼」日程。";
    let mut p = task(text, SchoolKind::Reserve);
    let requests = batch(vec![facilities(), times(CalendarKind::Schedule)]);
    let mut result = data();
    read(&mut p, &requests, &result);
    let step = p.propose(event(), ACCESS);
    let Step::Confirm { id, .. } = step else {
        panic!("{step:?}")
    };
    let Step::Review { id, reads, .. } = p.reply(id, Reply::Confirm(true), ACCESS) else {
        panic!()
    };
    assert_eq!(reads, requests);
    result[1].rows.push(calendar(tomorrow(11), tomorrow(12)));
    assert!(matches!(
        p.reply(id, reviewed(result), ACCESS),
        Step::Stop(_)
    ));
}

#[test]
fn two_school_operations_are_not_a_read_only_goal() {
    let mut p = task(
        "请帮我续借一本书，明天帮我约一间研讨室。",
        SchoolKind::Renew,
    );
    read(
        &mut p,
        &batch(vec![
            ReadQuery::Loans,
            ReadQuery::Venues {
                date: tomorrow(0).date(),
                campus: None,
            },
        ]),
        &[complete(1, vec![]), complete(2, vec![])],
    );
    assert!(!p.read_complete());
    assert_eq!(p.selection(ACCESS), Step::Stop(Stop::Unsupported));
}

#[test]
fn missing_day_or_source_never_finishes_but_failed_reads_are_explicit() {
    let mut p = task("查考试和课表。", SchoolKind::Renew);
    read(&mut p, &library()[..1], &[complete(1, vec![])]);
    assert!(!p.read_complete());
    let mut p = task("明天沙河和学院路的场地都有空位吗？", SchoolKind::Reserve);
    read(&mut p, &batch(vec![facilities()]), &[complete(1, vec![])]);
    assert!(!p.read_complete());
    let request = ReadRequest {
        id: 2,
        query: ReadQuery::Venues {
            date: tomorrow(0).date(),
            campus: Some("学院路校区".into()),
        },
    };
    read(
        &mut p,
        &[request],
        &[ReadReply {
            id: 2,
            status: Coverage::Failed,
            rows: vec![],
        }],
    );
    assert!(p.read_complete());
}

#[test]
fn disabling_or_declining_the_only_authorized_action_stops_the_task() {
    let requests = batch(vec![facilities(), times(CalendarKind::Busy)]);
    for disable in [true, false] {
        let mut p = task(CREATE, SchoolKind::Reserve);
        read(&mut p, &requests, &data());
        let Step::Confirm { id, .. } = p.propose(event(), ACCESS) else {
            panic!()
        };
        let access = Access {
            enabled: !disable,
            ..ACCESS
        };
        let expected = if disable {
            Stop::Denied
        } else {
            Stop::Cancelled
        };
        assert_eq!(
            p.reply(id, Reply::Confirm(disable), access),
            Step::Stop(expected)
        );
        assert_eq!(p.reply(id, Reply::Confirm(true), ACCESS), Step::Ignored);
        assert_eq!(p.receipts(), []);
    }
    let mut p = task(CREATE, SchoolKind::Reserve);
    read(&mut p, &requests, &data());
    assert_eq!(
        p.propose(school(SchoolKind::Reserve, "r3"), ACCESS),
        Step::Stop(Stop::Unrelated)
    );
}
