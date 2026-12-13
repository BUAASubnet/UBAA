use super::*;

#[tokio::test]
async fn event_duration_must_fit_the_stated_hours_and_clock_range_before_writing() {
    for (start, end, allowed) in [
        ("14:00", "15:30", false),
        ("14:00", "15:35", false),
        ("14:30", "16:30", false),
        ("14:00", "16:00", true),
    ] {
        let mut plan = proposal();
        plan["start"] = json!(format!("2026-12-13 {start}"));
        plan["end"] = json!(format!("2026-12-13 {end}"));
        let (_root, host, _, chat, ai) = chat(&[plan.clone()]);
        let prompt = "明天 14:00-16:00 在教室开会两小时，加入日程";
        let result = chat
            .handle(binding(&ai), 1, Full, user(prompt, plan), now())
            .await;
        if allowed {
            assert_eq!(result.unwrap().status, Status::Applied);
        } else {
            assert_eq!(result, Err(ToolError::Clarify));
        }
        assert_eq!(host.writes.lock().unwrap().len(), usize::from(allowed));
    }
}

#[tokio::test]
async fn relative_move_checks_duration_even_for_a_short_action_phrase() {
    let mut change = moved();
    change["minutes"] = json!(90);
    let (_root, host, _, chat, ai) = chat(&[proposal(), change.clone()]);
    chat.handle(binding(&ai), 1, Full, suggested(CREATE), now())
        .await
        .unwrap();
    let result = chat
        .handle(
            binding(&ai),
            2,
            Full,
            user("把刚才的日程推迟两个小时", change),
            now(),
        )
        .await;
    assert_eq!(result, Err(ToolError::Clarify));
    assert_eq!(host.writes.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn notice_duration_is_verified_before_the_confirmation_step() {
    let client = crate::tests::notice_response("2026-12-13 14:00", "2026-12-13 15:35");
    let ai = Assistant::with_http("https://example.org/", "demo", "demo".into(), client).unwrap();
    let result = ai
        .draft("明天14:00在示例教室开组会，时长120分钟", now())
        .await;
    assert_eq!(result, Err(crate::AiError::IncompleteAgenda));
}

#[tokio::test]
async fn an_event_limited_to_this_week_cannot_be_created_next_monday() {
    let mut plan = proposal();
    plan["start"] = json!("2026-12-14 16:00");
    plan["end"] = json!("2026-12-14 17:00");
    let (_root, host, _, chat, ai) = chat(&[plan.clone()]);
    let result = chat
        .handle(
            binding(&ai),
            1,
            Full,
            user("本周在教室开会一小时，加入日程", plan),
            now(),
        )
        .await;
    assert_eq!(result, Err(ToolError::Clarify));
    assert_eq!(host.writes.lock().unwrap().len(), 0);
}

#[tokio::test]
async fn time_spelled_out_in_minutes_matches_a_two_hour_event() {
    let mut plan = proposal();
    plan["start"] = json!("2026-12-13 14:00");
    plan["end"] = json!("2026-12-13 16:00");
    let (_root, _, _, chat, ai) = chat(&[plan.clone()]);
    let result = chat
        .handle(
            binding(&ai),
            1,
            Full,
            user("明天14:00在教室开会一百二十分钟，加入日程", plan),
            now(),
        )
        .await;
    assert_eq!(result.unwrap().status, Status::Applied);
}
