mod fixture;

use fixture::{Fixture, at, course, local, period, school};
use serde_json::json;
use ubaa_core::facade::{
    AccountScope, AgendaEntryItem, AgendaKind, AgendaSourceState, AgendaTiming, CacheCompleteness,
    JudgeSubmissionStatus, ReadonlyFeature, SchoolAgendaStatus, SpocSubmissionStatus,
};
use ubaa_tools::campus::{
    Answer, CampusQuery, CampusResult, CampusTask, Coverage, Source, When, query,
};

fn study() -> CampusTask {
    CampusTask::Study {
        start_minute: 480,
        end_minute: 720,
        min_minutes: 60,
    }
}

#[test]
fn rejects_hidden_selectors_and_noncanonical_dates_before_dispatch() {
    for request in [
        json!({"from":"2026-12-12","to":"2026-12-13","task":{"kind":"schedule","account":"x"}}),
        json!({"from":"2026-12-12","to":"2026-12-13","task":{"kind":"personal"},"route":"direct"}),
        json!({"from":"2026-1-1","to":"2026-01-02","task":{"kind":"personal"}}),
        json!({"from":"2026-12-12","to":"2026-12-13","task":{"kind":"study","start_minute":0,"end_minute":10,"min_minutes":5,"term":"x"}}),
    ] {
        assert!(
            serde_json::from_value::<CampusQuery>(request.clone()).is_err(),
            "{request}"
        );
    }
}

#[test]
fn rejects_unapproved_dates_and_invalid_study_windows_and_exposes_schemas() {
    let f = Fixture::new(vec![]);
    let mut request = f.request(study());
    let json = serde_json::to_value(&request).unwrap();
    assert_eq!(json["from"], "2026-12-12");
    assert_eq!(
        serde_json::from_value::<CampusQuery>(json).unwrap(),
        request
    );
    let _ = schemars::schema_for!(CampusQuery);
    let _ = schemars::schema_for!(CampusResult);
    request.from = "2026-12-11".parse().unwrap();
    assert!(
        query(
            &request,
            &f.scope,
            &f.data,
            &f.weeks,
            300,
            AccountScope::default()
        )
        .is_err()
    );
    request.to = request.from;
    assert!(request.validate().is_err());
    request.to = "2027-01-12".parse().unwrap();
    assert!(request.validate().is_err());
    for (a, b, m) in [(600, 600, 30), (1440, 20, 10), (0, 1441, 40), (480, 720, 0)] {
        assert!(
            f.request(CampusTask::Study {
                start_minute: a,
                end_minute: b,
                min_minutes: m
            })
            .validate()
            .is_err()
        );
    }
}

#[test]
fn known_empty_requires_coverage_and_unknown_times_never_create_free_time() {
    let mut f = Fixture::new(vec![]);
    let empty = f.run(CampusTask::Schedule);
    assert!(matches!(empty.model.answer,Answer::Items{items} if items.is_empty()));
    assert_eq!(empty.model.sources[0].state, Coverage::Complete);
    let old = f.data.sources[0].clone();
    for state in [Coverage::Partial, Coverage::Stale, Coverage::Missing] {
        let s = &mut f.data.sources[0];
        *s = old.clone();
        match state {
            Coverage::Partial => s.observations[0].completeness = CacheCompleteness::Partial,
            Coverage::Stale => {
                s.observations[0].last_verified_at -= 500;
                s.observations[0].last_attempt_at -= 500;
            }
            Coverage::Missing => {
                s.observations.clear();
                s.state = AgendaSourceState::Unobserved;
            }
            Coverage::Complete => unreachable!(),
        }
        let result = f.run(CampusTask::Schedule);
        assert_eq!(result.model.sources[0].state, state);
        assert!(matches!(result.model.answer, Answer::Unknown));
        assert!(matches!(f.run(study()).model.answer, Answer::Unknown));
    }
    f.data.sources[0] = old;
    f.weeks[0].end_date = "2026-12-12".into();
    assert!(matches!(f.run(study()).model.answer, Answer::Unknown));
    f.weeks[0].end_date = "2026-12-13".into();
    f.data.entries.push(school(
        SchoolAgendaStatus::Exam { status: None },
        AgendaTiming::AllDay {
            from: f.scope.from,
            to: f.scope.to,
        },
    ));
    assert!(matches!(f.run(study()).model.answer, Answer::Unknown));
    assert!(matches!(
        f.run(CampusTask::Conflicts).model.answer,
        Answer::Unknown
    ));
    let exams = f.run(CampusTask::Exams);
    assert_eq!(exams.model.sources[0].state, Coverage::Partial);
    assert!(
        matches!(exams.model.answer,Answer::Items{items} if matches!(items[0].timing,When::DateOnly{..}))
    );
}

#[test]
fn assignments_use_typed_submission_and_effective_completion_not_home_sort_order() {
    let spoc = |status, due| {
        school(
            SchoolAgendaStatus::Spoc {
                status,
                text: "原始状态".into(),
            },
            AgendaTiming::Deadline(at(due)),
        )
    };
    let judge = |status, due| {
        school(
            SchoolAgendaStatus::Judge {
                status,
                text: "原始状态".into(),
            },
            AgendaTiming::Deadline(at(due)),
        )
    };
    let mut done = spoc(SpocSubmissionStatus::Unsubmitted, "12T10:00:00");
    done.completed = true;
    let f = Fixture::new(vec![
        spoc(SpocSubmissionStatus::Unsubmitted, "13T00:00:00"),
        done,
        judge(JudgeSubmissionStatus::Submitted, "12T11:00:00"),
        judge(JudgeSubmissionStatus::Partial, "12T09:00:00"),
        judge(JudgeSubmissionStatus::Unknown, "12T12:00:00"),
        spoc(SpocSubmissionStatus::Unsubmitted, "14T00:00:00"),
        course("12T09:00:00", "12T10:00:00"),
    ]);
    let result = f.run(CampusTask::Assignments);
    assert_eq!(result.model.sources.len(), 2);
    assert_eq!(result.model.sources[1].state, Coverage::Partial);
    let Answer::Items { items } = result.model.answer else {
        panic!()
    };
    assert_eq!(items.len(), 2);
    assert_eq!(items[0].source, Source::Judge);
    assert_eq!(items[1].source, Source::Spoc);
    assert_eq!(
        items[0].timing,
        When::Deadline {
            due: at("12T09:00:00").recurrence_id()
        }
    );
}

#[test]
fn overlaps_split_at_every_change_and_survive_incomplete_sources() {
    let mut f = Fixture::new(vec![
        local("11T23:00:00", "12T10:00:00"),
        course("12T08:00:00", "12T11:00:00"),
        school(
            SchoolAgendaStatus::Exam { status: None },
            period("12T09:00:00", "12T10:30:00"),
        ),
        local("12T11:00:00", "12T12:00:00"),
    ]);
    f.data.sources[0].unprojectable_count = 1;
    let result = f.run(CampusTask::Conflicts);
    assert_eq!(result.model.sources[0].state, Coverage::Partial);
    assert_eq!(result.ui.len(), 3);
    assert_eq!(result.model.answer, Answer::Conflicts { count: 3 });
    let conflicts = result.conflicts;
    assert_eq!(conflicts.len(), 3);
    for (part, (start, end, count)) in conflicts.iter().zip([
        ("12T08:00:00", "12T09:00:00", 2),
        ("12T09:00:00", "12T10:00:00", 3),
        ("12T10:00:00", "12T10:30:00", 2),
    ]) {
        assert_eq!(part.interval.start, at(start).recurrence_id());
        assert_eq!(part.interval.end, at(end).recurrence_id());
        assert_eq!(part.ids.len(), count);
        assert!(
            part.ids
                .iter()
                .all(|id| result.ui.iter().any(|row| row.id == *id))
        );
    }
}

#[test]
fn study_subtracts_union_clips_to_now_and_ignores_tasks_hidden_and_completed() {
    let mut hidden = course("12T08:00:00", "12T12:00:00");
    hidden.hidden = true;
    let mut done = local("12T08:00:00", "12T12:00:00");
    done.completed = true;
    let mut task = local("12T08:00:00", "12T12:00:00");
    if let AgendaEntryItem::Local(v) = &mut task.item {
        v.content.kind = AgendaKind::Task;
        v.content.start = None;
        v.content.end = None;
        v.content.due = Some(at("12T11:30:00"));
    }
    let mut all_day = local("13T00:00:00", "14T00:00:00");
    if let AgendaEntryItem::Local(v) = &mut all_day.item {
        v.content.all_day = true;
    }
    let mut f = Fixture::new(vec![
        hidden,
        done,
        task,
        all_day,
        course("12T09:00:00", "12T10:30:00"),
        local("12T09:15:00", "12T09:30:00"),
        local("12T10:00:00", "12T11:00:00"),
    ]);
    f.scope.now = at("12T08:01:00");
    for s in &mut f.data.sources {
        for o in &mut s.observations {
            o.last_attempt_at = f.scope.now.datetime.timestamp();
            o.last_verified_at = o.last_attempt_at;
        }
    }
    f.data
        .sources
        .retain(|s| !matches!(s.feature, ReadonlyFeature::Spoc | ReadonlyFeature::Judge));
    let result = f.run(study());
    assert!(result.ui.is_empty());
    let Answer::Study { slots } = result.model.answer else {
        panic!()
    };
    assert_eq!(slots.len(), 1);
    assert_eq!(slots[0].start, at("12T11:00:00").recurrence_id());
    assert_eq!(slots[0].end, at("12T12:00:00").recurrence_id());
}

#[test]
fn overnight_windows_and_cross_midnight_conflicts_are_continuous() {
    let f = Fixture::new(vec![
        local("12T22:00:00", "12T23:00:00"),
        local("13T01:00:00", "13T02:00:00"),
    ]);
    let result = f.run(CampusTask::Study {
        start_minute: 1320,
        end_minute: 120,
        min_minutes: 120,
    });
    let Answer::Study { slots } = result.model.answer else {
        panic!()
    };
    assert_eq!(slots.len(), 2);
    assert_eq!(slots[0].start, at("12T23:00:00").recurrence_id());
    assert_eq!(slots[0].end, at("13T01:00:00").recurrence_id());
    assert_eq!(slots[1].end, at("14T00:00:00").recurrence_id());
    let f = Fixture::new(vec![
        local("12T19:00:00", "13T01:00:00"),
        course("12T23:30:00", "13T02:00:00"),
    ]);
    let result = f.run(CampusTask::Conflicts);
    assert_eq!(result.model.answer, Answer::Conflicts { count: 1 });
    let conflicts = result.conflicts;
    assert_eq!(conflicts.len(), 1);
    assert_eq!(
        conflicts[0].interval.start,
        at("12T23:30:00").recurrence_id()
    );
    assert_eq!(conflicts[0].interval.end, at("13T01:00:00").recurrence_id());
}

#[test]
fn model_and_ui_never_serialize_core_identifiers_notes_or_unrequested_items() {
    let f = Fixture::new(vec![
        local("12T08:00:00", "12T09:30:00"),
        course("12T09:00:00", "12T10:00:00"),
        local("14T00:00:00", "14T01:00:00"),
    ]);
    for task in [
        CampusTask::Schedule,
        CampusTask::Personal,
        CampusTask::Conflicts,
        study(),
    ] {
        let result = f.run(task);
        let json = serde_json::to_string(&result).unwrap();
        for raw in [
            "内部",
            "私密备注",
            "原始",
            "教师",
            "座位",
            "私人地点",
            "00000000-0000-",
        ] {
            assert!(!json.contains(raw));
        }
        let model = serde_json::to_string(&result.model).unwrap();
        assert!(
            !model.contains("私人安排")
                && !model.contains("合成课程")
                && !model.contains("示例教学楼")
        );
        if task == CampusTask::Personal || task == CampusTask::Schedule {
            assert_eq!(result.ui.len(), 1);
            assert_eq!(
                result.ui[0].title,
                if task == CampusTask::Personal {
                    "私人安排"
                } else {
                    "合成课程"
                }
            );
        }
    }
}

#[test]
fn tomorrow_cards_pair_each_course_with_its_time_and_only_its_own_room() {
    let mut first = course("13T08:00:00", "13T09:40:00");
    let mut second = course("13T10:00:00", "13T11:40:00");
    if let AgendaEntryItem::School(s) = &mut first.item {
        s.title = "合成数学".into();
        s.location = Some("示例楼 101".into());
    }
    if let AgendaEntryItem::School(s) = &mut second.item {
        s.title = "合成物理".into();
        s.location = None;
    }
    let mut f = Fixture::new(vec![second, first, course("12T09:00:00", "12T10:00:00")]);
    f.scope.from = "2026-12-13".parse().unwrap();
    let result = f.run(CampusTask::Schedule);
    let cards = serde_json::to_value(&result.ui).unwrap();
    assert_eq!(result.ui.len(), 2);
    assert_eq!(cards[0]["title"], "合成数学");
    assert_eq!(cards[0]["location"], "示例楼 101");
    assert_eq!(cards[0]["timing"]["start"], "2026-12-13T08:00:00+08:00");
    assert_eq!(cards[0]["timing"]["end"], "2026-12-13T09:40:00+08:00");
    assert_eq!(cards[1]["title"], "合成物理");
    assert!(cards[1]["location"].is_null());
    let model = serde_json::to_string(&result.model).unwrap();
    assert!(!model.contains("合成数学") && !model.contains("示例楼"));
    let Answer::Items { items } = result.model.answer else {
        panic!()
    };
    for (i, item) in items.iter().enumerate() {
        assert_eq!(item.id, result.ui[i].id);
        assert_eq!(
            serde_json::to_value(&item.timing).unwrap(),
            cards[i]["timing"]
        );
    }
}

#[test]
fn fresh_requested_weeks_do_not_require_importing_the_rest_of_the_term() {
    let mut f = Fixture::new(vec![]);
    f.data.sources[0].semester_imported = Some(false);
    let mut next = f.weeks[0].clone();
    next.serial_number = 2;
    next.start_date = "2026-12-14".into();
    next.end_date = "2026-12-20".into();
    f.weeks.push(next);
    assert_eq!(
        f.run(CampusTask::Schedule).model.sources[0].state,
        Coverage::Complete
    );
    assert!(matches!(f.run(study()).model.answer, Answer::Study { .. }));
    f.scope.to = "2026-12-15".parse().unwrap();
    assert!(matches!(f.run(study()).model.answer, Answer::Unknown));
    let mut obs = f.data.sources[0].observations[1].clone();
    obs.scope.query = ubaa_core::facade::CacheQuery::ScheduleWeek {
        term: "T".into(),
        week: 2,
    };
    f.data.sources[0].observations.push(obs);
    assert_eq!(
        f.run(CampusTask::Schedule).model.sources[0].state,
        Coverage::Complete
    );
    let week = &mut f.data.sources[0].observations[2];
    week.last_attempt_at -= 400;
    week.last_verified_at -= 400;
    assert_eq!(
        f.run(CampusTask::Schedule).model.sources[0].state,
        Coverage::Stale
    );
    assert!(matches!(f.run(study()).model.answer, Answer::Unknown));
}

#[test]
fn a_known_start_is_shown_without_inventing_an_end_or_a_free_slot() {
    let f = Fixture::new(vec![school(
        SchoolAgendaStatus::Exam { status: None },
        AgendaTiming::Period {
            start: Some(at("13T09:00:00")),
            end: None,
        },
    )]);
    let result = f.run(CampusTask::Exams);
    let card = serde_json::to_value(&result.ui[0]).unwrap();
    assert_eq!(card["timing"]["start"], "2026-12-13T09:00:00+08:00");
    assert!(card["timing"]["end"].is_null());
    assert_eq!(result.model.sources[0].state, Coverage::Partial);
    assert!(matches!(f.run(study()).model.answer, Answer::Unknown));
}

#[test]
fn asking_for_school_labels_does_not_expose_personal_text_or_an_unrelated_item() {
    let f = Fixture::new(vec![
        local("12T08:00:00", "12T09:30:00"),
        course("12T09:00:00", "12T10:00:00"),
    ]);
    for task in [
        CampusTask::Schedule,
        CampusTask::Personal,
        CampusTask::Conflicts,
        study(),
    ] {
        let mut input = serde_json::json!(f.request(task));
        input["include_titles"] = true.into();
        input["include_locations"] = true.into();
        let request = serde_json::from_value(input).unwrap();
        let result = query(
            &request,
            &f.scope,
            &f.data,
            &f.weeks,
            300,
            AccountScope::default(),
        )
        .unwrap();
        let wire = serde_json::to_string(&result.model).unwrap();
        for private in ["私人安排", "私人地点", "内部", "备注", "教师", "座位"] {
            assert!(!wire.contains(private));
        }
        if task == CampusTask::Schedule {
            assert!(wire.contains("合成课程") && wire.contains("示例教学楼"));
        } else {
            assert!(!wire.contains("示例教学楼") && !wire.contains("合成课程"));
        }
    }
}

#[test]
fn 占用合并相交事件且与空档共享来源和半开边界() {
    let mut f = Fixture::new(vec![
        local("12T08:30:00", "12T10:00:00"),
        course("12T08:00:00", "12T09:30:00"),
        course("12T11:00:00", "12T12:00:00"),
    ]);
    let read = |f: &Fixture| {
        ubaa_tools::campus::busy(&f.scope, &f.data, &f.weeks, 300, AccountScope::default()).unwrap()
    };
    let periods = read(&f);
    let free = f.run(study());
    assert_eq!(periods.sources, free.model.sources);
    let Answer::Study { slots } = free.model.answer else {
        panic!()
    };
    assert_eq!(periods.intervals.len(), 2);
    assert_eq!(periods.intervals[0].end, slots[0].start);
    assert_eq!(periods.intervals[1].start, slots[0].end);
    f.data.sources[0].unprojectable_count = 1;
    assert_eq!(read(&f).sources[0].state, Coverage::Partial);
    assert_eq!(read(&f).intervals, periods.intervals);
}
