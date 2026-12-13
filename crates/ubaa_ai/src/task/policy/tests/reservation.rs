use super::*;

fn requests(kind: CalendarKind) -> Vec<ReadRequest> {
    let date = tomorrow(0).date();
    batch(vec![
        ReadQuery::Calendar {
            kind,
            date: Some(date),
        },
        ReadQuery::Venues { date, campus: None },
    ])
}
fn venue(reference: &str, hour: u32) -> Row {
    Row::Venue {
        reference: reference.into(),
        name: "研讨室".into(),
        start: tomorrow(hour),
        end: tomorrow(hour + 1),
        available: true,
        restriction: None,
    }
}
fn slots() -> Vec<ReadReply> {
    vec![
        complete(1, vec![calendar(tomorrow(13), tomorrow(16))]),
        complete(2, vec![venue("v1", 14), venue("v2", 16)]),
    ]
}
fn reserve(p: &mut Policy) -> u32 {
    let action = school(SchoolKind::Reserve, "v1");
    let reads = requests(CalendarKind::Free);
    read(p, &reads, &slots());
    let step = p.propose(action.clone(), ACCESS);
    let Step::Review {
        id, reads: checks, ..
    } = step
    else {
        panic!("{step:?}")
    };
    assert_eq!(reads, checks);
    let Step::Submit {
        id: send,
        action: target,
    } = p.reply(id, reviewed(slots()), ACCESS)
    else {
        panic!()
    };
    assert_eq!(action, target);
    assert_eq!(p.reply(id, reviewed(slots()), ACCESS), Step::Ignored);
    send
}
fn check(p: &mut Policy) -> u32 {
    let send = reserve(p);
    let receipt = Reply::Submitted { order_id: Some(9) };
    let Step::Check {
        id,
        order_id: Some(9),
        reads,
        ..
    } = p.reply(send, receipt.clone(), ACCESS)
    else {
        panic!()
    };
    assert_eq!(reads, requests(CalendarKind::Free)[..1]);
    assert_eq!(p.reply(send, receipt, ACCESS), Step::Ignored);
    assert_eq!(p.receipts(), []);
    id
}
fn detail(id: i32, order: Option<i32>, check: Option<i32>, hour: u32) -> Reply {
    Reply::Order {
        order_id: id,
        order_status: order,
        check_status: check,
        start: Some(tomorrow(hour)),
        end: Some(tomorrow(hour + 1)),
        reads: vec![slots().remove(0)],
    }
}

#[test]
fn independent_order_read_moves_deadline_and_only_one_local_write() {
    let mut p = task(BOOK, SchoolKind::Reserve);
    let id = check(&mut p);
    let result = detail(9, Some(1), Some(1), 15);
    let expected = Proposal::Agenda {
        kind: AgendaKind::Todo,
        title: "准备讨论材料".into(),
        at: Some(tomorrow(15) - Duration::minutes(30)),
        end: None,
        source: None,
        offset_minutes: None,
    };
    let step = p.reply(id, result.clone(), ACCESS);
    let Step::Review {
        id: review,
        action,
        reads,
    } = step
    else {
        panic!("{step:?}")
    };
    assert_eq!(reads, []);
    assert_eq!(action, expected);
    assert_eq!(p.reply(id, result, ACCESS), Step::Ignored);
    let Step::Submit { id: send, action } = p.reply(review, reviewed(vec![]), ACCESS) else {
        panic!()
    };
    assert_eq!(action, expected);
    let created = Reply::Created {
        kind: AgendaKind::Todo,
    };
    assert!(matches!(
        p.reply(send, created.clone(), ACCESS),
        Step::Verified(_)
    ));
    assert_eq!(p.reply(send, created, ACCESS), Step::Ignored);
    assert_eq!(
        p.receipts(),
        [
            VerifiedReceipt::Reserved {
                reference: "v1".into(),
                start: tomorrow(15),
                end: tomorrow(16)
            },
            VerifiedReceipt::Created {
                kind: AgendaKind::Todo
            }
        ]
    );
}

#[test]
fn cannot_continue_from_guess_pending_missing_identity_or_conflict() {
    for (reply, reason) in [
        (detail(8, Some(1), Some(1), 14), Stop::Unknown),
        (detail(9, Some(1), Some(2), 14), Stop::Pending),
        (detail(9, Some(1), Some(6), 14), Stop::Pending),
        (detail(9, Some(2), Some(1), 14), Stop::Cancelled),
        (detail(9, Some(1), Some(-1), 14), Stop::Rejected),
        (detail(9, Some(1), Some(0), 14), Stop::Unknown),
        (detail(9, Some(1), Some(7), 14), Stop::Unknown),
        (detail(9, None, Some(1), 14), Stop::Unknown),
        (detail(9, Some(1), None, 14), Stop::Unknown),
        (detail(9, Some(1), Some(1), 16), Stop::Conflict),
        (detail(9, Some(1), Some(1), 10), Stop::Conflict),
        (Reply::Failed, Stop::Failed),
    ] {
        let mut p = task(BOOK, SchoolKind::Reserve);
        let id = check(&mut p);
        assert_eq!(p.reply(id, reply, ACCESS), Step::Stop(reason));
        assert_eq!(
            p.reply(id, detail(9, Some(1), Some(1), 14), ACCESS),
            Step::Ignored
        );
        assert_eq!(
            p.propose(school(SchoolKind::Reserve, "v1"), ACCESS),
            Step::Stop(Stop::Finished)
        );
    }
    for reply in [
        Reply::Unknown,
        Reply::Submitted { order_id: None },
        Reply::Submitted { order_id: Some(0) },
    ] {
        let mut p = task(BOOK, SchoolKind::Reserve);
        let send = reserve(&mut p);
        let Step::Check {
            id, order_id: None, ..
        } = p.reply(send, reply, ACCESS)
        else {
            panic!()
        };
        assert_eq!(
            p.reply(id, detail(9, Some(1), Some(1), 14), ACCESS),
            Step::Stop(Stop::Unknown)
        );
    }
}

#[test]
fn no_new_action_from_the_first_declaration_and_no_duplicate_event() {
    let mut p = task(BOOK.split_once('。').unwrap().0, SchoolKind::Reserve);
    let id = check(&mut p);
    let verified = detail(9, Some(1), Some(1), 14);
    assert!(matches!(
        p.reply(id, verified.clone(), ACCESS),
        Step::Verified(VerifiedReceipt::Reserved { .. })
    ));
    let fake = Proposal::Agenda {
        kind: AgendaKind::Todo,
        title: "准备".into(),
        source: Some("v1".into()),
        at: None,
        end: None,
        offset_minutes: Some(-30),
    };
    assert_eq!(p.propose(fake, ACCESS), Step::Stop(Stop::Unrelated));

    let mut p = task(
        "明天下午有空时帮我约一间研讨室，加入日程。",
        SchoolKind::Reserve,
    );
    let id = check(&mut p);
    let Step::Confirm {
        id,
        action:
            Proposal::Agenda {
                kind: AgendaKind::Event,
                at,
                end,
                ..
            },
    } = p.reply(id, verified, ACCESS)
    else {
        panic!()
    };
    assert_eq!((at, end), (Some(tomorrow(14)), Some(tomorrow(15))));
    let Step::Review { id, .. } = p.reply(id, Reply::Confirm(true), ACCESS) else {
        panic!()
    };
    let duplicate = Reply::Reviewed {
        reads: vec![],
        eligible: true,
        same_target: true,
        already_exists: true,
    };
    assert_eq!(p.reply(id, duplicate, ACCESS), Step::Stop(Stop::Duplicate));
    assert_eq!(p.receipts().len(), 1);
}

#[test]
fn requested_dates_campus_and_personal_conflicts_are_hard_bounds() {
    let date = tomorrow(0).date();
    let question = "查明天沙河校区的研讨室和我的空档";
    for query in [
        ReadQuery::Venues { date, campus: None },
        ReadQuery::Venues {
            date,
            campus: Some("学院路".into()),
        },
        ReadQuery::Venues {
            date: now().date(),
            campus: Some("沙河".into()),
        },
        ReadQuery::Loans,
    ] {
        let mut p = task(question, SchoolKind::Reserve);
        assert_eq!(
            p.begin_reads(&batch(vec![query]), ACCESS),
            Err(Stop::Unrelated)
        );
    }
    let mut p = task(question, SchoolKind::Reserve);
    p.begin_reads(
        &batch(vec![ReadQuery::Venues {
            date,
            campus: Some("沙河".into()),
        }]),
        ACCESS,
    )
    .unwrap();
    for hour in [13, 14] {
        let mut p = task(
            "明天 13:00-16:00 有空时帮我约一间研讨室，至少 60 分钟。",
            SchoolKind::Reserve,
        );
        let mut replies = slots();
        replies[0] = complete(1, vec![calendar(tomorrow(hour), tomorrow(hour + 1))]);
        read(&mut p, &requests(CalendarKind::Busy), &replies);
        let step = p.propose(school(SchoolKind::Reserve, "v1"), ACCESS);
        assert_eq!(matches!(step, Step::Review { .. }), hour == 13, "{step:?}");
    }
}

#[test]
fn taint_reaches_both_steps_and_new_busy_time_stops_the_followup() {
    for conflict in [true, false] {
        let mut p = task(BOOK, SchoolKind::Reserve);
        read(&mut p, &requests(CalendarKind::Free), &slots());
        let Step::Review { id, .. } = p.propose(school(SchoolKind::Reserve, "v1"), ACCESS) else {
            panic!()
        };
        p.taint();
        let Step::Confirm { id, .. } = p.reply(id, reviewed(slots()), ACCESS) else {
            panic!()
        };
        let Step::Review { id, .. } = p.reply(id, Reply::Confirm(true), ACCESS) else {
            panic!()
        };
        let Step::Submit { id, .. } = p.reply(id, reviewed(slots()), ACCESS) else {
            panic!()
        };
        let Step::Check { id, .. } = p.reply(id, Reply::Submitted { order_id: Some(9) }, ACCESS)
        else {
            panic!()
        };
        let mut reply = detail(9, Some(1), Some(1), 15);
        if conflict && let Reply::Order { reads, .. } = &mut reply {
            reads[0].rows = vec![calendar(tomorrow(13), tomorrow(15))];
        }
        let next = p.reply(id, reply, ACCESS);
        if conflict {
            assert_eq!(next, Step::Stop(Stop::Conflict));
        } else {
            assert!(matches!(
                next,
                Step::Confirm {
                    action: Proposal::Agenda { .. },
                    ..
                }
            ));
        }
    }
}

#[test]
fn read_only_rooms_use_the_same_window_as_booking_and_do_not_grant_a_write() {
    let mut p = task(
        "只查明天下午我有空时可约的研讨室，不要预约，也不要创建待办。",
        SchoolKind::Reserve,
    );
    let mut rows = slots();
    rows[1].rows.push(venue("v3", 9));
    read(&mut p, &requests(CalendarKind::Free), &rows);
    assert!(p.read_only());
    assert_eq!(
        p.summary().venues,
        [
            ("v1".into(), Finding::Eligible),
            ("v2".into(), Finding::Conflict),
            ("v3".into(), Finding::OutsideWindow)
        ]
    );
    assert_eq!(
        p.propose(school(SchoolKind::Reserve, "v1"), ACCESS),
        Step::Stop(Stop::Unrelated)
    );
    let mut constrained = task("明天下午在东楼帮我约一间研讨室。", SchoolKind::Reserve);
    read(
        &mut constrained,
        &requests(CalendarKind::Free)[1..],
        &rows[1..],
    );
    assert!(matches!(
        constrained.propose(school(SchoolKind::Reserve, "v1"), ACCESS),
        Step::Confirm { .. }
    ));
}

#[test]
fn deadline_is_relative_to_the_actual_requested_endpoint() {
    let mut p = task(
        "明天下午在我有空的时候帮我约一间研讨室。确认约好后，再建一条“还钥匙”的待办，截止时间设为预约结束前 30 分钟。",
        SchoolKind::Reserve,
    );
    let id = check(&mut p);
    let Step::Review { id, .. } = p.reply(id, detail(9, Some(1), Some(1), 15), ACCESS) else {
        panic!()
    };
    let Step::Submit {
        action: Proposal::Agenda { at, title, .. },
        ..
    } = p.reply(id, reviewed(vec![]), ACCESS)
    else {
        panic!()
    };
    assert_eq!(title, "还钥匙");
    assert_eq!(at, Some(tomorrow(16) - Duration::minutes(30)));
}
