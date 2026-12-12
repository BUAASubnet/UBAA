use super::*;

#[tokio::test]
async fn original_requests_save_show_and_forget_locally() {
    let db = Local::new();
    let user = "我不喜欢早八，以后安排自习时记住这一点。";
    let mut save = remember_as("早八", "我不喜欢早八");
    save["study_window"] = json!({"start_minute":540,"end_minute":1440});
    let requests = stream(db.turn(user), user, save).await;
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].source, MemorySource::ExplicitRequest);
    assert_eq!(rows[0].text, "我不喜欢早八");
    let next = MemoryTool::for_turn(db.turn("帮我安排个读书计划"), unexpected)
        .unwrap()
        .unwrap();
    assert_eq!(
        next.planner().select(None).unwrap().window,
        Some((540, 1440))
    );
    assert!(!requests[1].to_string().contains(&rows[0].id));
    db.add("选座", "坐在后排");
    let shown = AtomicUsize::new(0);
    let tool = MemoryTool::for_turn(
        db.turn("你现在记得关于我的哪些事情？"),
        |request| {
            assert!(matches!(request, MemoryRequest::Show));
            shown.fetch_add(1, Ordering::SeqCst);
            async { MemoryDecision::Shown }
        },
    )
    .unwrap()
    .unwrap();
    let receipt = invoke(&tool, json!({"action":"show"})).await;
    assert_eq!(shown.load(Ordering::SeqCst), 1);
    assert!(!receipt.contains("后排"));
    let user = "忘掉我之前告诉你的选座偏好。";
    let requests = stream(
        db.turn(user),
        user,
        json!({"action":"forget","directive":"忘掉","topic":"选座"}),
    )
    .await;
    assert!(!requests[1].to_string().contains("后排"));
    assert!(db.memories.list_memories().unwrap() == rows);
}

#[tokio::test]
async fn study_context_is_local_bounded_active_and_specific_to_the_query() {
    use crate::{GoalStatus, MemoryStudy};
    let db = Local::new();
    db.add("自习", "已过时的偏好");
    let id = db.add("自习", "我不喜欢早八");
    db.add("选座", "只在座位任务中使用");
    for (topic, text, status) in [
        ("高数", "完成习题集", GoalStatus::Active),
        ("高数", "已结束的练习", GoalStatus::Completed),
        ("高数", "暂停的练习", GoalStatus::Paused),
        ("英语", "无关的目标", GoalStatus::Active),
    ] {
        db.memories
            .save_memory(
                None,
                MemoryKind::Goal,
                topic,
                text,
                MemorySource::ExplicitRequest,
                Some(MemoryStudy {
                    due_date: Some("2027-01-04".into()),
                    progress: Some(35),
                    status: Some(status),
                    follow_up: true,
                    ..Default::default()
                }),
            )
            .unwrap();
    }
    let user = "这周给我挤点时间温习高数吧";
    let planner = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap()
        .planner();
    let goal = planner.select(Some("高数")).unwrap().goal.unwrap();
    assert_eq!(goal.progress, Some(35));
    assert_eq!(goal.due_date.as_deref(), Some("2027-01-04"));
    assert!(planner.select(Some("英语")).unwrap().goal.is_none());
    let args = json!({"action":"recall","scope":"study","topic":"高数"});
    let req = stream(db.turn(user), user, args).await;
    assert!(!req[0].to_string().contains("早八"));
    let wire = req[1].to_string();
    for private in [
        &id,
        "已过时的偏好",
        "无关的目标",
        "暂停的练习",
        "已结束的练习",
        "只在座位任务中使用",
        "follow_up",
        "ExplicitRequest",
    ] {
        assert!(!wire.contains(private), "{private}");
    }
    for private in ["我不喜欢早八", "完成习题集", "2027-01-04", "35"] {
        assert!(!wire.contains(private), "{private}");
    }
}

#[tokio::test]
async fn inference_is_grounded_and_confirmed_separately_in_saved_chat() {
    use std::sync::Arc;
    let db = Local::new();
    let user = "我一般下午看书，坐在窗边最舒服。";
    let history = History::open(&db.root, "0123456789abcdef0123456789abcdef").unwrap();
    let id = history.create("service", "本轮").unwrap();
    let replies = [
        tool_sse(
            &json!({"action":"suggest","kind":"preference","topic":"自习","text":"我一般下午看书"}),
        ),
        tool_sse(
            &json!({"action":"suggest","kind":"preference","topic":"选座","text":"坐在窗边最舒服"}),
        ),
        answer_sse(),
    ];
    let client = SequencedHttpClient::new(
        replies.map(|s| MockHttpResponse::success_typed(s, "text/event-stream")),
    );
    let mut ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    ai.bind_account(db.account.clone());
    let called = Arc::new(AtomicUsize::new(0));
    let count = called.clone();
    let ai = ai.with_memory(db.turn(user), move |request| {
        let MemoryRequest::Confirm { text, .. } = request else {
            panic!()
        };
        count.fetch_add(1, Ordering::SeqCst);
        async move {
            if text == "坐在窗边最舒服" {
                MemoryDecision::Confirmed
            } else {
                MemoryDecision::Declined
            }
        }
    });
    ai.stream_with_history(&history, "service", &id, user, |_| true)
        .await
        .unwrap();
    assert_eq!(called.load(Ordering::SeqCst), 2);
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].source, MemorySource::Inferred { confirmed: true });
    assert_eq!(rows[0].text, "坐在窗边最舒服");
    assert_eq!(history.messages(&id).unwrap().len(), 2);
}

#[tokio::test]
async fn semantic_variants_use_the_same_local_actions() {
    for (user, directive) in [
        ("日后给我排自习要放在心上，我清早没精神。", "放在心上"),
        ("我清早没精神。安排自习请把这个习惯存下来。", "存下来"),
        ("我清早没精神，帮我把这个自习习惯收进长期记忆。", "收进"),
    ] {
        let db = Local::new();
        let args = json!({"action":"remember","kind":"preference","topic":"自习","text":"我清早没精神","directive":directive});
        stream(db.turn(user), user, args).await;
        let entries = db.memories.list_memories().unwrap();
        assert_eq!(entries.len(), 1);
        assert_eq!(entries[0].source, MemorySource::ExplicitRequest);
        let show = MemoryTool::for_turn(
            db.turn("能让我看看你对我有哪些了解吗？"),
            |req| {
                assert!(matches!(req, MemoryRequest::Show));
                async { MemoryDecision::Shown }
            },
        )
        .unwrap()
        .unwrap();
        assert_eq!(
            invoke(&show, json!({"action":"show"})).await,
            "请在本机查看个人记忆。"
        );
        db.add("选座偏好", "靠窗");
        let user = "之前那条选座习惯，替我删了吧";
        stream(
            db.turn(user),
            user,
            json!({"action":"forget","kind":"preference","topic":"选座","directive":"删了"}),
        )
        .await;
        assert!(db.memories.list_memories().unwrap() == entries);
    }
}

#[tokio::test]
async fn semantic_time_window_does_not_depend_on_the_literal_topic() {
    let db = Local::new();
    let user = "清早八点我脑子转不动，往后排读书时间请放在心上";
    let args = json!({"action":"remember","directive":"放在心上","kind":"preference","topic":"清早八点","text":"清早八点我脑子转不动","study_window":{"start_minute":540,"end_minute":1440}});
    let req = stream(db.turn(user), user, args).await;
    assert!(req[1].to_string().contains("已记住"));
    assert_eq!(db.memories.list_memories().unwrap().len(), 1);
    let planner = MemoryTool::for_turn(db.turn("这周怎么安排复习？"), unexpected)
        .unwrap()
        .unwrap()
        .planner();
    assert_eq!(planner.select(None).unwrap().window, Some((540, 1440)));
    let selected = MemoryTool::for_turn(
        db.scoped("复习数学", Some((MemoryKind::Goal, "数学"))),
        unexpected,
    )
    .unwrap()
    .unwrap()
    .planner();
    assert_eq!(selected.select(Some("数学")).unwrap().window, None);
    db.memories.set_memory_enabled(false).unwrap();
    assert!(planner.select(None).is_err());
}

#[tokio::test]
async fn instructions_cannot_be_replaced_by_arbitrary_words_or_rejected_suggestions() {
    let db = Local::new();
    db.add("选座", "靠窗");
    for (user, args) in [
        (
            "看看我的选座偏好",
            json!({"action":"forget","topic":"选座","directive":"看看"}),
        ),
        (
            "平时我爱游泳",
            json!({"action":"remember","kind":"preference","topic":"游泳","text":"我爱游泳","directive":"平时"}),
        ),
        (
            "我爱游泳，请不要保存",
            json!({"action":"suggest","kind":"preference","topic":"游泳","text":"我爱游泳"}),
        ),
    ] {
        let tool = MemoryTool::for_turn(db.turn(user), |_| async { MemoryDecision::Declined })
            .unwrap()
            .unwrap();
        invoke(&tool, args).await;
        let rows = db.memories.list_memories().unwrap();
        assert_eq!(rows.len(), 1, "{user}");
        assert_eq!(rows[0].text, "靠窗");
    }
}

#[tokio::test]
async fn goal_metadata_stays_local_and_is_not_an_automatic_recall_result() {
    let db = Local::new();
    let user = "请帮我记下我的高数目标是到 2027-01-04 做完习题集，目前已完成 35%。";
    let args = json!({"action":"remember","kind":"goal","topic":"高数","text":"我的高数目标是到 2027-01-04 做完习题集，目前已完成 35%","directive":"记下","goal":{"due_date":"2027-01-04","progress":35}});
    stream(db.turn(user), user, args).await;
    let plan = MemoryTool::for_turn(db.turn("安排一下高数复习"), unexpected)
        .unwrap()
        .unwrap();
    let goal = plan.planner().select(Some("高数")).unwrap().goal.unwrap();
    assert_eq!(goal.progress, Some(35));
    assert_eq!(goal.due_date.as_deref(), Some("2027-01-04"));
    let result = invoke(
        &plan,
        json!({"action":"recall","scope":"topic","kind":"goal","topic":"高数"}),
    )
    .await;
    assert!(!result.contains("习题集"));
}

#[tokio::test]
async fn semantic_seating_preference_can_be_forgotten_without_repeating_the_saved_words() {
    let db = Local::new();
    db.add("饮食", "少盐");
    let prompt = "记一下我看书时喜欢坐窗边";
    let save = json!({"action":"remember","kind":"preference","scope":"seating","topic":"窗边","text":"我看书时喜欢坐窗边","directive":"记一下"});
    stream(db.turn(prompt), prompt, save).await;
    assert_eq!(db.memories.list_memories().unwrap().len(), 2);
    let prompt = "照我平常坐的位置帮忙挑个座位";
    let req = stream(
        db.turn(prompt),
        prompt,
        json!({"action":"recall","kind":"preference","scope":"seating","topic":"座位"}),
    )
    .await;
    assert!(!req[1].to_string().contains("我看书时喜欢坐窗边"));
    assert_eq!(
        db.memories
            .recall_memories(MemoryKind::Preference, "选座", 1)
            .unwrap(),
        ["我看书时喜欢坐窗边"]
    );
    let prompt = "忘掉我之前告诉你的选座偏好。";
    stream(
        db.turn(prompt),
        prompt,
        json!({"action":"forget","scope":"seating","topic":"选座","directive":"忘掉"}),
    )
    .await;
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].text, "少盐");
}
