use super::super::fixture::ACCOUNT;
use super::*;
use chrono::{NaiveDate, Utc};
use ubaa_core::facade::{
    CacheCompleteness, CacheKey, CacheLimits, CachePayload, CachePublication, CacheQuery,
    CacheScope, CourseClass, Exam, ExamArrangement, JudgeAssignmentSummary, JudgeSubmissionStatus,
    OfflineRepository, WeeklySchedule,
};

fn school(f: &Setup, first: NaiveDate, assignment_age: i64) {
    let ctx = f.root.context();
    let mut repo = OfflineRepository::open(
        &f.root.0,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    let mut publish = |query, payload, age| {
        let ticket = repo
            .begin_read(CacheScope {
                route: ctx.route,
                query,
            })
            .unwrap();
        assert_eq!(
            repo.publish(
                &ticket,
                payload,
                Utc::now().timestamp() - age,
                CacheCompleteness::Complete
            )
            .unwrap(),
            CachePublication::Stored
        );
    };
    let term = ctx.term;
    let names = ["高等数学", "数据结构"];
    let arranged_list = names
        .iter()
        .enumerate()
        .map(|(i, name)| CourseClass {
            course_name: (*name).into(),
            course_code: format!("内部课程{i}"),
            day_of_week: Some(1),
            begin_section: Some(1),
            end_section: Some(1),
            ..CourseClass::default()
        })
        .collect();
    publish(
        CacheQuery::ScheduleWeek {
            term: term.clone(),
            week: 1,
        },
        CachePayload::Week(WeeklySchedule {
            arranged_list,
            ..WeeklySchedule::default()
        }),
        0,
    );
    let arranged = names
        .iter()
        .enumerate()
        .map(|(i, name)| Exam {
            course_name: (*name).into(),
            exam_date: Some((first + Days::new(i as u64)).to_string()),
            start_time: Some("11:00".into()),
            end_time: Some("12:00".into()),
            task_id: Some(format!("内部考试{i}")),
            ..Exam::default()
        })
        .collect();
    publish(
        CacheQuery::Exams { term },
        CachePayload::Exams(ExamArrangement {
            arranged,
            not_arranged: vec![],
        }),
        0,
    );
    let work = [
        ("编程练习", JudgeSubmissionStatus::Partial),
        ("已交练习", JudgeSubmissionStatus::Submitted),
    ]
    .into_iter()
    .map(|(name, status)| JudgeAssignmentSummary {
        assignment_id: name.into(),
        course_id: "内部课程1".into(),
        course_name: "数据结构".into(),
        title: name.into(),
        due_time: Some(format!("{first} 10:00:00")),
        submission_status: status,
        ..Default::default()
    })
    .collect();
    publish(
        CacheQuery::JudgeSummaries {
            include_expired: false,
        },
        CachePayload::JudgeSummaries(work),
        assignment_age,
    );
}

#[tokio::test]
async fn different_deadlines_are_applied_to_real_agenda_entries() {
    let mut f = Setup::new(Some(0));
    let day = f.request.from;
    school(&f, day, 0);
    f.request.before_next_exam = false;
    let reply = f
        .tool
        .call(&mut ToolContext::new(), f.request.clone())
        .await
        .unwrap();
    assert_eq!(reply.options.len(), 3);
    assert!(!json!(reply).to_string().contains("高等数学"));
    let tool = f.plan().select(Permission::Full, &[1, 2, 3]).await.unwrap();
    let mut entries = Vec::new();
    for step in tool.steps() {
        let receipt = tool.call(&mut ToolContext::new(), step).await.unwrap();
        assert_eq!(receipt.status, Status::Applied);
        entries.push(
            f.host
                .store
                .get(receipt.item_id.unwrap())
                .unwrap()
                .unwrap()
                .content,
        );
    }
    assert_eq!(f.host.confirmations.load(Ordering::SeqCst), 0);
    for (i, (name, cutoff)) in [
        ("编程练习", at(day, "10:00")),
        ("高等数学", at(day, "11:00")),
        ("数据结构", at(day + Days::new(1), "11:00")),
    ]
    .into_iter()
    .enumerate()
    {
        assert!(entries[i].title.contains(name), "{name}");
        assert!(entries[i].end.unwrap() <= cutoff);
        if i > 0 {
            assert!(entries[i].start >= entries[i - 1].end);
        }
    }
}

#[tokio::test]
async fn automatic_window_survives_a_new_conversation_but_an_explicit_time_takes_priority() {
    use crate::{History, MemoryTool, MemoryTurn, PersonalMemories};
    let mut f = Setup::new(Some(0));
    let history = History::open(&f.root.0, ACCOUNT).unwrap();
    let memories = PersonalMemories::open(&history, [7; 32]).unwrap();
    memories.set_memory_enabled(true).unwrap();
    let bind = |user| {
        MemoryTool::for_turn(
            MemoryTurn::Regular {
                memories: memories.clone(),
                account: f.root.context().guard,
                user,
                reference: None,
                recall_scope: None,
            },
            |_| async { panic!("明确记忆不需要手选") },
        )
        .unwrap()
        .unwrap()
    };
    let input = "我不喜欢早八，以后安排自习时记住这一点。";
    let user = "根据课表和考试时间，安排本周复习计划。";
    let mut tool = bind(input);
    tool.verify_with(&crate::tests::memory_tools::verifier(
        &json!({"action":"remember","directive":"记住","topic":"早八","text":"我不喜欢早八"}),
    ));
    let args=serde_json::from_value(json!({"action":"remember","kind":"preference","topic":"早八","text":"我不喜欢早八","directive":"记住","study_window":{"start_minute":540,"end_minute":1440}})).unwrap();
    tool.call(&mut ToolContext::new(), args).await.unwrap();
    drop(tool);
    f.request.before_next_exam = false;
    f.request.from += chrono::Duration::days(1);
    f.request.sessions = 1;
    let planner = f.tool.clone().with_memory(Some(bind(user).planner()));
    let plan = planner.plan(f.request.clone()).await.unwrap();
    assert_eq!(plan.numbers(), [1]);
    assert_eq!(
        plan.result().options[0].interval.start,
        at(f.request.from, "09:00").recurrence_id()
    );
    assert!(!json!(plan.result()).to_string().contains("早八"));
    f.request.explicit_window = true;
    let available = f.tool.clone().with_memory(Some(
        bind("上午八点到十二点都空着，帮我排一小时复习").planner(),
    ));
    let broad = available.plan(f.request.clone()).await.unwrap();
    assert_eq!(
        broad.result().options[0].interval.start,
        at(f.request.from, "09:00").recurrence_id()
    );
    let ignore = f.tool.clone().with_memory(Some(
        bind("明天上午八点到十二点尽早排，这回不考虑我的平时习惯").planner(),
    ));
    let mut raw = json!(f.request);
    raw["ignore_habit"] = json!(true);
    let ignored = ignore
        .plan(serde_json::from_value(raw).unwrap())
        .await
        .unwrap();
    assert_eq!(
        ignored.result().options[0].interval.start,
        at(f.request.from, "08:00").recurrence_id()
    );
    let exact = f
        .tool
        .with_memory(Some(bind("这次只排上午八点到九点").planner()));
    f.request.end_minute = 540;
    let override_plan = exact.plan(f.request.clone()).await.unwrap();
    assert_eq!(
        override_plan.result().options[0].interval.start,
        at(f.request.from, "08:00").recurrence_id()
    );
    assert_eq!(f.cards.lock().unwrap().len(), 0);
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn stale_work_is_not_a_deadline_and_an_exam_change_revokes_prepared_slots() {
    let mut f = Setup::new(Some(0));
    let day = f.request.from;
    school(&f, day, 4000);
    f.request.before_next_exam = false;
    f.request.sessions = 2;
    let plan = f.tool.plan(f.request.clone()).await.unwrap();
    let result = plan.result();
    assert!(
        result
            .sources
            .iter()
            .any(|s| s.source == Source::Judge && s.state == Coverage::Stale)
    );
    assert!(
        result
            .sources
            .iter()
            .any(|s| s.source == Source::Spoc && s.state != Coverage::Complete)
    );
    assert_eq!(result.options.len(), 2);
    assert!(result.options.iter().all(|o| o.course.is_some()));
    school(&f, day + Days::new(1), 0);
    assert!(matches!(
        plan.select(Permission::Full, &[1]).await,
        Err(ToolError::Clarify)
    ));
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn a_sunday_only_plan_does_not_use_elapsed_weekdays_or_monday() {
    let mut f = Setup::new(Some(0));
    let sunday = f.request.from + Days::new(6);
    school(&f, sunday, 0);
    f.request.before_next_exam = false;
    f.request.from = sunday;
    f.request.to = sunday + Days::new(1);
    f.request.sessions = 2;
    let plan = f.tool.plan(f.request).await.unwrap();
    assert_eq!(plan.numbers(), [1, 2]);
    for item in &plan.result().options {
        assert!(item.interval.start.starts_with(&sunday.to_string()));
        assert!(item.interval.end <= item.deadline.clone().unwrap());
    }
}

#[tokio::test]
async fn only_known_courses_use_private_difficulties_and_live_goal_progress() {
    use crate::{
        History, MemoryKind, MemorySource, MemoryStudy, MemoryTool, MemoryTurn, PersonalMemories,
    };
    let mut f = Setup::new(Some(0));
    let day = f.request.from;
    school(&f, day + Days::new(5), 0);
    f.request.before_next_exam = false;
    f.request.sessions = 1;
    let history = History::open(&f.root.0, ACCOUNT).unwrap();
    let memories = PersonalMemories::open(&history, [7; 32]).unwrap();
    memories.set_memory_enabled(true).unwrap();
    let bind = |user| {
        MemoryTool::for_turn(
            MemoryTurn::Regular {
                memories: memories.clone(),
                account: f.root.context().guard,
                user,
                reference: None,
                recall_scope: None,
            },
            |_| async { crate::MemoryDecision::Confirmed },
        )
        .unwrap()
        .unwrap()
    };
    let user = "根据课表和考试时间，安排本周复习计划。";
    let choose = || async {
        f.tool
            .clone()
            .with_memory(Some(bind(user).planner()))
            .plan(f.request.clone())
            .await
    };
    let before = choose().await.unwrap();
    assert_eq!(
        before.result().options[0].course.as_deref(),
        Some("数据结构")
    );
    let tool = bind("高等数学的极限我一直没弄懂");
    let args = serde_json::from_value(json!({"action":"suggest","kind":"learning_experience","topic":"极限","text":"高等数学的极限我一直没弄懂","difficulty_course":"高等数学"})).unwrap();
    tool.call(&mut ToolContext::new(), args).await.unwrap();
    let after = choose().await.unwrap();
    assert_eq!(
        after.result().options[0].course.as_deref(),
        Some("高等数学")
    );
    assert!(!json!(after.result()).to_string().contains("极限"));
    assert!(!after.result().options[0].title.contains("极限"));
    for (course, progress) in [("高等数学", 80), ("数据结构", 20), ("无关私人目标", 0)]
    {
        memories
            .save_memory(
                None,
                MemoryKind::Goal,
                course,
                "仅供本机",
                MemorySource::ExplicitRequest,
                Some(MemoryStudy {
                    progress: Some(progress),
                    ..Default::default()
                }),
            )
            .unwrap();
    }
    let next = choose().await.unwrap();
    assert_eq!(next.result().options[0].course.as_deref(), Some("数据结构"));
    assert!(!json!(next.result()).to_string().contains("仅供本机"));
}

#[tokio::test]
async fn crossing_sunday_uses_both_weeks_without_repeating_the_first_course() {
    use ubaa_core::facade::Week;
    let mut f = Setup::new(Some(0));
    let first = f.request.from;
    let sunday = first + Days::new(6);
    school(&f, sunday, 4000);
    occupy(&f.host.store, sunday, "09:00", "12:00");
    let mut ctx = f.root.context();
    let term = ctx.term.clone();
    ctx.weeks = (0_u8..2)
        .map(|n| Week {
            term: term.clone(),
            serial_number: i32::from(n) + 1,
            start_date: (first + Days::new(u64::from(n) * 7)).to_string(),
            end_date: (sunday + Days::new(u64::from(n) * 7)).to_string(),
            ..Default::default()
        })
        .collect();
    let mut repo = OfflineRepository::open(
        &f.root.0,
        ACCOUNT,
        CacheKey::new([7; 32]),
        CacheLimits::default(),
    )
    .unwrap();
    for (query, payload) in [
        (
            CacheQuery::ScheduleWeeks { term: term.clone() },
            CachePayload::Weeks(ctx.weeks.clone()),
        ),
        (
            CacheQuery::ScheduleWeek { term, week: 2 },
            CachePayload::Week(WeeklySchedule {
                arranged_list: vec![CourseClass {
                    course_code: "内部课程1".into(),
                    course_name: "数据结构".into(),
                    day_of_week: Some(1),
                    begin_section: Some(1),
                    end_section: Some(1),
                    ..Default::default()
                }],
                ..Default::default()
            }),
        ),
    ] {
        let ticket = repo
            .begin_read(CacheScope {
                route: ctx.route,
                query,
            })
            .unwrap();
        assert_eq!(
            repo.publish(
                &ticket,
                payload,
                Utc::now().timestamp(),
                CacheCompleteness::Complete
            )
            .unwrap(),
            CachePublication::Stored
        );
    }
    let tool = StudyTool::new(
        crate::CampusTool::new(ctx, || false, |_| panic!()),
        None,
        |_| panic!(),
    );
    f.request.before_next_exam = false;
    f.request.from = sunday;
    f.request.to = sunday + Days::new(2);
    f.request.sessions = 3;
    let plan = tool.plan(f.request).await.unwrap();
    let options = &plan.result().options;
    assert_eq!(options.len(), 2, "{:?}", plan.result());
    assert_eq!(options[0].course.as_deref(), Some("高等数学"));
    assert_eq!(options[1].course.as_deref(), Some("数据结构"));
    assert!(options[1].interval.start >= at(sunday + Days::new(1), "08:45").recurrence_id());
    assert_eq!(plan.result().state, StudyState::Insufficient);
}

#[tokio::test]
async fn four_sessions_across_two_days_rotate_courses_without_same_day_duplicates() {
    let mut f = Setup::new(Some(0));
    let day = f.request.from;
    school(&f, day + Days::new(5), 0);
    f.request.before_next_exam = false;
    f.request.to = day + Days::new(2);
    f.request.sessions = 4;
    let plan = f.tool.plan(f.request).await.unwrap();
    assert_eq!(plan.result().state, StudyState::Ready);
    for date in [day, day + Days::new(1)] {
        let mut names: Vec<_> = plan
            .result()
            .options
            .iter()
            .filter(|o| o.interval.start.starts_with(&date.to_string()))
            .map(|o| o.course.as_deref().unwrap())
            .collect();
        names.sort_unstable();
        assert_eq!(names, ["数据结构", "高等数学"]);
    }
}

#[tokio::test]
async fn saved_study_uses_only_the_local_window_from_a_different_conversation() {
    use crate::{History, MemoryTurn, PersonalMemories, tests::memory_tools::audit};
    let mut f = Setup::new(Some(0));
    let db = History::open(&f.root.0, ACCOUNT).unwrap();
    let memories = PersonalMemories::open(&db, [7; 32]).unwrap();
    memories.set_memory_enabled(true).unwrap();
    let first = db.create("demo", "习惯").unwrap();
    let other = db.create("demo", "本周安排").unwrap();
    f.request.before_next_exam = false;
    f.request.from += chrono::Duration::days(1);
    f.request.sessions = 1;
    let call = |name: &str, args: Value| {
        turn(
            &json!({"role":"assistant","tool_calls":[{"index":0,"id":name,"type":"function","function":{"name":name,"arguments":args.to_string()}}]}),
            "tool_calls",
        )
    };
    let (mut ai, client) = model([
        call(
            "personal_memory",
            json!({"action":"remember","kind":"preference","topic":"早八","text":"我不喜欢早八","directive":"记住","study_window":{"start_minute":540,"end_minute":1440}}),
        ),
        audit("remember", "记住", "早八", Some("我不喜欢早八")),
        super::super::assistant::answer(),
        call(StudyTool::NAME, json!(f.request)),
        super::super::assistant::answer(),
    ]);
    ai.bind_account(f.root.context().guard);
    let ai = ai.with_campus(f.campus.clone()).with_study(f.tool.clone());
    for (id, user) in [
        (&first, "我不喜欢早八，以后安排自习时记住这一点。"),
        (&other, "根据课表和考试时间，安排本周复习计划。"),
    ] {
        ai.with_memory(
            MemoryTurn::Regular {
                memories: memories.clone(),
                account: f.root.context().guard,
                user,
                reference: None,
                recall_scope: None,
            },
            |_| async { panic!("不需要手选记忆") },
        )
        .stream_with_history(&db, "demo", id, user, |_| true)
        .await
        .unwrap();
        assert_eq!(db.messages(id).unwrap().len(), 2);
    }
    assert_eq!(client.requests().len(), 5);
    for i in [3, 4] {
        assert!(!body(&client, i)["messages"].to_string().contains("早八"));
    }
    assert_eq!(
        f.plan().result().options[0].interval.start,
        at(f.request.from, "09:00").recurrence_id()
    );
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn one_requested_session_is_complete_unless_every_course_was_requested() {
    let mut f = Setup::new(Some(0));
    let day = f.request.from;
    school(&f, day, 0);
    f.request.before_next_exam = false;
    f.request.sessions = 1;
    f.request.to = day + Days::new(2);
    let plan = f.tool.plan(f.request.clone()).await.unwrap();
    assert_eq!(plan.result().options.len(), 1);
    assert_eq!(plan.result().state, StudyState::Ready);
    let mut request = json!(f.request);
    request["all_courses"] = json!(true);
    let plan = f
        .tool
        .plan(serde_json::from_value(request.clone()).unwrap())
        .await
        .unwrap();
    assert_eq!(plan.result().state, StudyState::Insufficient);
    request["sessions"] = json!(2);
    let complete = f
        .tool
        .plan(serde_json::from_value(request).unwrap())
        .await
        .unwrap();
    assert_eq!(complete.result().state, StudyState::Ready);
    assert!(
        complete
            .result()
            .options
            .iter()
            .all(|slot| slot.course.is_some())
    );
    f.request.subjects = vec!["高等数学".into(), "数据结构".into()];
    let named = f.tool.plan(f.request).await.unwrap();
    assert_eq!(named.result().state, StudyState::Insufficient);
}

mod exams;
