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
        levels: vec!["研讨室".into()],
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
fn booking() -> Policy {
    let mut p = Policy::new(now(), ACCESS);
    let mut spec = plan(&requests(CalendarKind::Free));
    spec.queries[1].1 = Filter {
        from: Some("12:00".into()),
        until: Some("18:00".into()),
        avoid: Some(CalendarKind::Busy),
        ..Filter::default()
    };
    p.bind(&spec, "", None);
    p
}
fn reminder(p: &mut Policy, anchor: Anchor) -> Step {
    let spec = Plan {
        action: ActionTerms {
            anchor: Some(anchor),
            offset_minutes: Some(-30),
            ..ActionTerms::default()
        },
        ..Plan::default()
    };
    p.bind(&spec, "", None);
    p.propose(
        Proposal::Agenda {
            kind: AgendaKind::Todo,
            title: "准备讨论材料".into(),
            source: Some("v1".into()),
            at: None,
            end: None,
        },
        ACCESS,
    )
}
fn reserve(p: &mut Policy) -> u32 {
    let action = school(SchoolKind::Reserve, "v1");
    let reads = requests(CalendarKind::Free);
    read(p, &reads, &slots());
    let step = p.propose(action.clone(), ACCESS);
    let Step::Review {
        id, reads: checks, ..
    } = approve(p, &step)
    else {
        panic!()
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
    let mut p = booking();
    let id = check(&mut p);
    let result = detail(9, Some(1), Some(1), 15);
    let expected = Proposal::Agenda {
        kind: AgendaKind::Todo,
        title: "准备讨论材料".into(),
        at: Some(tomorrow(15) - Duration::minutes(30)),
        end: None,
        source: None,
    };
    assert!(matches!(
        p.reply(id, result.clone(), ACCESS),
        Step::Verified(_)
    ));
    let step = reminder(&mut p, Anchor::Start);
    let Step::Review {
        id: review,
        action,
        reads,
    } = approve(&mut p, &step)
    else {
        panic!()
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
        let mut p = booking();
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
        let mut p = booking();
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
fn deadline_is_relative_to_actual_end_and_conflicts_are_rechecked() {
    for conflict in [true, false] {
        let mut p = booking();
        let id = check(&mut p);
        let mut result = detail(9, Some(1), Some(1), 15);
        if conflict && let Reply::Order { reads, .. } = &mut result {
            reads[0].rows = vec![calendar(tomorrow(13), tomorrow(15))];
        }
        let step = p.reply(id, result, ACCESS);
        if conflict {
            assert_eq!(step, Step::Stop(Stop::Conflict));
        } else {
            assert!(matches!(step, Step::Verified(_)));
            let step = reminder(&mut p, Anchor::End);
            assert!(
                matches!(step,Step::Confirm{action:Proposal::Agenda{at:Some(at),..},..} if at==tomorrow(16)-Duration::minutes(30))
            );
        }
    }
}
