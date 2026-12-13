use super::*;

fn fixture() -> Setup {
    let mut f = Setup::new(Some(0));
    let r = &mut f.request;
    r.to = r.from + Days::new(2);
    r.sessions = 2;
    r.minutes = 35;
    r.start_minute = 495;
    r.end_minute = 685;
    r.explicit_window = true;
    f
}

fn two_subjects() -> Setup {
    let mut f = fixture();
    f.request.before_next_exam = false;
    f.request.subjects = vec!["课程标题".into(), "考试标题".into()];
    f
}

fn sides(f: &Setup, prompt: &str) -> [Value; 2] {
    [
        json!({"task":"study","directive":"安排复习","instruction":prompt,"reading":{"force":"request","limits":[]},"request":f.request}),
        json!({"intent":"schedule","directive":"帮我安排复习","instruction":prompt,"reading":{"force":"command","limits":[]},"request":f.request,"unresolved":[]}),
    ]
}

async fn run(f: &Setup, prompt: &str, [first, second]: [Value; 2]) -> Actions {
    let (mut ai, http) = model([propose(&first), checked(&second)]);
    ai.bind_account(f.root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    ai.with_actions(gate.clone())
        .with_study(f.tool.clone())
        .with_campus(f.campus.clone())
        .stream_temporary(
            &crate::TemporaryConversation::default(),
            prompt,
            |_| panic!(),
        )
        .await
        .unwrap();
    assert_eq!(http.requests().len(), 2);
    assert_eq!(f.host.writes.load(Ordering::SeqCst), 0);
    gate
}

#[tokio::test]
async fn redundant_window_on_either_side_keeps_both_actual_study_events() {
    for side in [0, 1] {
        let mut f = fixture();
        f.request.daily_once = Some(true);
        let first = f.request.from;
        let last = first + Days::new(1);
        let prompt = format!("{first}、{last}，每天 08:15 到 11:25 各学35分钟，帮我安排复习");
        let mut input = sides(&f, &prompt);
        input[side]["reading"]["limits"] =
            json!([{"parameter":"window","evidence":"08:15 到 11:25"}]);
        let gate = run(&f, &prompt, input).await;
        let plan = gate.take_plan().expect("同一正向窗口已由两次请求落实");
        assert!(gate.take_plan().is_none());
        let tool = plan.select(Permission::ConfirmEach, &[1, 2]).await.unwrap();
        let mut ctx = ToolContext::new();
        for (step, day) in tool.steps().into_iter().zip([first, last]) {
            let report = tool.call(&mut ctx, step).await.unwrap();
            assert_eq!(report.status, Status::Applied);
            let row = f.host.store.get(report.item_id.unwrap()).unwrap().unwrap();
            let start = row.content.start.unwrap().datetime;
            let end = row.content.end.unwrap().datetime;
            assert!(start >= at(day, "08:15").datetime && end <= at(day, "11:25").datetime);
            assert_eq!((end - start).num_minutes(), 35);
        }
        assert_eq!(f.host.confirmations.load(Ordering::SeqCst), 2);
        assert_eq!(f.host.writes.load(Ordering::SeqCst), 2);
    }
}

#[tokio::test]
async fn matching_labels_are_not_proof_that_the_window_can_be_executed() {
    let f = fixture();
    for raw in [
        "09:15 至 11:25",
        "只要建议",
        "二楼靠窗",
        "08:15 到 11:25 且限校内",
    ] {
        let prompt = format!("帮我安排复习，{raw}");
        let mut input = sides(&f, &prompt);
        for read in &mut input {
            read["reading"]["limits"] = json!([{"parameter":"window","evidence":raw}]);
        }
        assert!(run(&f, &prompt, input).await.take_plan().is_none(), "{raw}");
    }
}

#[tokio::test]
async fn both_sides_may_bind_the_same_dates_and_window_differently() {
    let f = fixture();
    let dates = format!("{}、{}", f.request.from, f.request.to.pred_opt().unwrap());
    let prompt = format!("帮我安排复习，{dates}，8:15–11:25");
    for reversed in [false, true] {
        let mut input = sides(&f, &prompt);
        let side = usize::from(reversed);
        input[side]["reading"]["limits"] = json!([
            {"parameter":"day", "evidence":dates},
            {"parameter":"window", "evidence":"8:15–11:25"}
        ]);
        input[1 - side]["reading"]["limits"] =
            json!([{"parameter":"period", "evidence":"8:15–11:25"}]);
        assert!(run(&f, &prompt, input).await.take_plan().is_some());
    }
}

#[tokio::test]
async fn either_reading_can_block_an_unsupported_or_changed_study_order() {
    let f = fixture();
    let prompt = format!("帮我安排复习，{}，08:15 到 11:25，场地待定", f.request.to);
    let window = json!({"parameter":"window", "evidence":"08:15 到 11:25"});
    for side in [0, 1] {
        for other in [
            json!({"parameter":"day", "evidence":f.request.to}),
            json!({"parameter":"unsupported", "evidence":"场地待定"}),
            json!({"parameter":"window", "evidence":"场地待定"}),
            json!({"parameter":"window", "evidence":"08:15-11:25"}),
            json!({"parameter":"exclude", "evidence":"08:15 到 11:25"}),
        ] {
            let mut input = sides(&f, &prompt);
            input[side]["reading"]["limits"] = json!([window, other]);
            assert!(run(&f, &prompt, input).await.take_plan().is_none());
        }
        for (key, change) in [
            ("explicit_window", json!(false)),
            ("sessions", json!(1)),
            ("minutes", json!(30)),
            ("from", json!(f.request.from.pred_opt().unwrap())),
            ("to", json!(f.request.to.succ_opt().unwrap())),
            ("start_minute", json!(490)),
            ("end_minute", json!(690)),
        ] {
            let mut input = sides(&f, &prompt);
            input[0]["reading"]["limits"] = json!([window]);
            input[side]["request"][key] = change;
            assert!(run(&f, &prompt, input).await.take_plan().is_none(), "{key}");
        }
        for force in ["selection", "negated", "consultation", "uncertain"] {
            let mut input = sides(&f, &prompt);
            input[0]["reading"]["limits"] = json!([window]);
            input[side]["reading"]["force"] = json!(force);
            assert!(run(&f, &prompt, input).await.take_plan().is_none());
        }
    }
}

#[tokio::test]
async fn a_real_window_never_grants_an_action() {
    let f = fixture();
    for prompt in [
        "不要帮我安排复习，08:15 到 11:25",
        "帮我安排复习，08:15 到 11:25，只要建议",
        "“帮我安排复习，08:15 到 11:25”",
    ] {
        let mut input = sides(&f, prompt);
        input[0]["reading"]["limits"] =
            json!([{"parameter":"window", "evidence":"08:15 到 11:25"}]);
        assert!(run(&f, prompt, input).await.take_plan().is_none());
    }
}

#[tokio::test]
async fn a_window_cannot_substitute_for_an_unverified_hard_condition() {
    let mut f = fixture();
    f.request.ignore_habit = Some(true);
    let prompt = "帮我安排复习，08:15 到 11:25，限在图书馆";
    for side in [0, 1] {
        let mut input = sides(&f, prompt);
        input[side]["reading"]["limits"] = json!([
            {"parameter":"window", "evidence":"08:15 到 11:25"},
            {"parameter":"ignore_habit", "evidence":"限在图书馆"}
        ]);
        assert!(run(&f, prompt, input).await.take_plan().is_none());
    }
}

#[tokio::test]
async fn named_dates_cannot_be_collapsed_onto_a_single_free_day() {
    let f = two_subjects();
    let last = f.request.from + Days::new(1);
    occupy(&f.host.store, last, "08:00", "12:00");
    let dates = format!("{}、{last}", f.request.from);
    let prompt = format!("{dates} 各一次，08:15 到 11:25，课程标题和考试标题，帮我安排复习");
    for limits in [
        json!([{"parameter":"day", "evidence":dates}]),
        json!([{"parameter":"window", "evidence":"08:15 到 11:25"}]),
        json!([]),
    ] {
        let mut input = sides(&f, &prompt);
        input[1]["reading"]["limits"] = limits;
        let gate = run(&f, &prompt, input).await;
        assert!(gate.take_plan().is_none());
        assert!(gate.study_clarification().is_some());
    }
}

#[tokio::test]
async fn split_positive_dates_have_to_cover_the_whole_scope() {
    let f = fixture();
    let first = f.request.from;
    let last = first.succ_opt().unwrap();
    let prompt = format!("{first} 和 {last} 各学习一次，帮我安排复习");
    for (date, allowed) in [(last, true), (first, false)] {
        let mut input = sides(&f, &prompt);
        input[0]["reading"]["limits"] = json!([
            {"parameter":"day", "evidence":first}, {"parameter":"day", "evidence":date}
        ]);
        assert_eq!(run(&f, &prompt, input).await.take_plan().is_some(), allowed);
    }
}

#[tokio::test]
async fn a_shared_habit_limit_still_applies_with_one_extra_time_annotation() {
    let mut f = fixture();
    f.request.ignore_habit = Some(true);
    let prompt = "帮我安排复习，08:15–11:25，本轮不参考习惯";
    let mut input = sides(&f, prompt);
    let habit = json!({"parameter":"ignore_habit", "evidence":"本轮不参考习惯"});
    input[0]["reading"]["limits"] = json!([habit]);
    input[1]["reading"]["limits"] =
        json!([{"parameter":"window", "evidence":"08:15–11:25"}, habit]);
    assert!(run(&f, prompt, input).await.take_plan().is_some());
}

#[tokio::test]
async fn flexible_scope_with_matching_counts_does_not_require_one_session_each_day() {
    let f = two_subjects();
    occupy(
        &f.host.store,
        f.request.from.succ_opt().unwrap(),
        "08:00",
        "12:00",
    );
    let prompt = "帮我安排复习，两天内找两个空档，课程标题和考试标题可以排在同一天";
    let gate = run(&f, prompt, sides(&f, prompt)).await;
    assert!(gate.take_plan().is_some());
}

#[tokio::test]
async fn daily_range_cannot_move_a_busy_days_session_to_another_day() {
    let mut f = two_subjects();
    f.request.daily_once = Some(true);
    let last = f.request.to.pred_opt().unwrap();
    occupy(&f.host.store, last, "08:00", "12:00");
    let dates = format!("{} 至 {last}", f.request.from);
    let prompt =
        format!("{dates}，每天一次，每次35分钟，08:15 到 11:25，课程标题和考试标题，帮我安排复习");
    for annotated in [true, false] {
        let mut input = sides(&f, &prompt);
        if annotated {
            input[0]["reading"]["limits"] = json!([{"parameter":"day","evidence":dates}]);
        }
        let gate = run(&f, &prompt, input.clone()).await;
        assert!(gate.take_plan().is_none(), "不能把第二天的复习移到第一天");
        let partial = gate.study_result().unwrap();
        assert_eq!(partial.state, StudyState::Insufficient);
        assert_eq!(partial.options.len(), 1);
        // 两次提取都漏掉频次时，原始提议也不能签发会挤到同一天的计划。
        for side in &mut input {
            side["request"]
                .as_object_mut()
                .unwrap()
                .remove("daily_once");
        }
        let gate = run(&f, &prompt, input).await;
        assert!(gate.take_plan().is_none());
        assert!(gate.study_clarification().is_some());
    }
}

#[tokio::test]
async fn a_continuous_range_and_a_daily_window_do_not_distribute_a_total() {
    let f = two_subjects();
    let last = f.request.to.pred_opt().unwrap();
    occupy(&f.host.store, last, "08:00", "12:00");
    let dates = format!("{} 至 {last}", f.request.from);
    for total in ["总共两次，每次35分钟", "一共70分钟"] {
        let prompt =
            format!("{dates}，每天 08:15 到 11:25 有空，{total}，课程标题和考试标题，帮我安排复习");
        let mut input = sides(&f, &prompt);
        input[1]["reading"]["limits"] = json!([{"parameter":"day","evidence":dates}]);
        let gate = run(&f, &prompt, input).await;
        let plan = gate.take_plan().unwrap();
        assert_eq!(plan.numbers(), [1, 2]);
        assert!(
            plan.result()
                .options
                .iter()
                .all(|o| o.interval.start.starts_with(&f.request.from.to_string()))
        );
    }
}

#[tokio::test]
async fn daily_frequency_needs_agreement_and_one_slot_per_date() {
    let mut f = two_subjects();
    f.request.daily_once = Some(true);
    let prompt = "接下来两天各留一段，帮我安排复习，课程标题和考试标题，每段35分钟";
    for side in [0, 1] {
        let mut input = sides(&f, prompt);
        input[side]["request"]["daily_once"] = json!(false);
        assert!(run(&f, prompt, input).await.take_plan().is_none());
    }
    let gate = run(&f, prompt, sides(&f, prompt)).await;
    let plan = gate.take_plan().unwrap();
    assert!(gate.take_plan().is_none());
    let dates = [f.request.from, f.request.to.pred_opt().unwrap()];
    assert_eq!(plan.numbers(), [1, 2]);
    for (slot, day) in plan.result().options.iter().zip(dates) {
        assert!(slot.interval.start.starts_with(&day.to_string()));
    }
    f.request.sessions = 3;
    let gate = run(&f, prompt, sides(&f, prompt)).await;
    assert!(gate.take_plan().is_none());
    assert!(gate.study_clarification().is_some());
}

#[tokio::test]
async fn matching_extractions_cannot_move_this_week_to_next_week() {
    let f = fixture();
    for week in ["本周", "这周", "下周"] {
        let prompt = format!("{week}帮我安排复习，每次35分钟");
        let gate = run(&f, &prompt, sides(&f, &prompt)).await;
        assert_eq!(gate.take_plan().is_some(), week == "下周", "{week}");
    }
}

#[tokio::test]
async fn matching_extractions_cannot_shorten_two_hours_or_shift_an_explicit_window() {
    let mut f = fixture();
    f.request.sessions = 1;
    let prompt = "帮我安排复习，14:00-16:00 两小时";
    for (from, minutes, allowed) in [
        (840, 90, false),
        (840, 95, false),
        (830, 120, false),
        (840, 120, true),
    ] {
        f.request.start_minute = from;
        f.request.end_minute = from + 120;
        f.request.minutes = minutes;
        let gate = run(&f, prompt, sides(&f, prompt)).await;
        assert_eq!(gate.take_plan().is_some(), allowed, "{from} {minutes}");
    }
}

#[test]
fn this_week_includes_sunday_and_stops_at_the_next_monday() {
    let mut f = fixture();
    let sunday = f.request.from.pred_opt().unwrap();
    f.request.from = sunday;
    f.request.to = sunday.succ_opt().unwrap();
    f.request.sessions = 1;
    assert!(f.request.matches_time("本周帮我安排复习", sunday));
    f.request.to = f.request.to.succ_opt().unwrap();
    assert!(!f.request.matches_time("本周帮我安排复习", sunday));
}
