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
        levels: vec![name.into()],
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
fn derived(source: CalendarKind, venues: bool) -> Policy {
    let mut p = Policy::new(now(), ACCESS);
    let mut spec = plan(&batch(if venues {
        vec![facilities(), times(source)]
    } else {
        vec![times(source)]
    }));
    spec.queries[0].1 = Filter {
        from: Some("09:00".into()),
        until: Some("12:00".into()),
        exclude: if venues {
            vec!["南馆".into()]
        } else {
            vec![]
        },
        avoid: venues.then_some(source),
        ..Filter::default()
    };
    spec.action.anchor = Some(Anchor::Start);
    p.bind(&spec, "", None);
    p
}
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
        let mut p = derived(kind, true);
        p.scope.plan.deliver = true;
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
        let mut p = derived(CalendarKind::Busy, true);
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
        let mut p = derived(CalendarKind::Busy, true);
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
        let mut p = derived(kind, false);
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
    access.catalog.school = false;
    let mut p = Policy::new(now(), access);
    let requests = batch(vec![facilities()]);
    let mut spec = plan(&requests);
    spec.action.anchor = Some(Anchor::End);
    spec.action.offset_minutes = Some(15);
    p.bind(&spec, "", None);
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
    let mut p = derived(CalendarKind::Schedule, true);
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
fn 相对下一场考试的待办必须由真实开考时间算出且复查一致() {
    for changed in [false, true] {
        let requests = &library()[..1];
        let mut spec = plan(requests);
        spec.action = ActionTerms {
            anchor: Some(Anchor::NextExam),
            offset_minutes: Some(-30),
            ..ActionTerms::default()
        };
        let mut p = Policy::new(now(), ACCESS);
        p.bind(&spec, "", None);
        let mut data = vec![complete(1, vec![calendar(tomorrow(10), tomorrow(11))])];
        if !changed {
            data[0].rows = vec![Row::Calendar {
                name: "期末".into(),
                start: None,
                end: None,
                date: Some(tomorrow(10).date()),
                not_arranged: false,
            }];
        }
        read(&mut p, requests, &data);
        let step = p.propose(
            Proposal::Agenda {
                kind: AgendaKind::Todo,
                title: "准备".into(),
                at: None,
                end: None,
                source: None,
                offset_minutes: None,
            },
            ACCESS,
        );
        if !changed {
            assert_eq!(step, Step::Stop(Stop::Incomplete));
            continue;
        }
        assert!(
            matches!(&step,Step::Confirm{action:Proposal::Agenda{at:Some(at),..},..} if *at==tomorrow(10)-Duration::minutes(30))
        );
        let Step::Review { id, .. } = approve(&mut p, &step) else {
            panic!()
        };
        data[0].rows = vec![calendar(tomorrow(11), tomorrow(12))];
        assert_eq!(
            p.reply(id, reviewed(data), ACCESS),
            Step::Stop(Stop::Changed)
        );
    }
}
