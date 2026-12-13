use super::*;

fn review(fields: &Value) -> Assistant {
    Assistant::with_http(
        "https://example.org",
        "demo",
        "demo".into(),
        SequencedHttpClient::new([audit_fields(fields)]),
    )
    .unwrap()
}

#[tokio::test]
async fn independent_spans_ground_the_same_preference_without_copying_the_proposal() {
    for (user, args, decision, topic, statement) in [
        (
            "请帮我记住我选座时通常更喜欢靠窗。",
            json!({"action":"remember","kind":"preference","scope":"seating","directive":"帮我记住","topic":"靠窗","text":"选座时通常更喜欢靠窗"}),
            json!({"action":"remember","seating":true,"directive":"记住","topic":"选座","text":"我选座时通常更喜欢靠窗。"}),
            "选座",
            "我选座时通常更喜欢靠窗",
        ),
        (
            "游泳是我一直喜欢的运动，给我记下来。",
            json!({"action":"remember","kind":"preference","directive":"给我记下来","topic":"运动习惯","text":"我喜欢游泳"}),
            json!({"action":"remember","directive":"记下来","topic":"游泳","text":"游泳是我一直喜欢的运动"}),
            "游泳",
            "游泳是我一直喜欢的运动",
        ),
        (
            "给我记一下，平时选座我想挨着窗户。",
            json!({"action":"remember","kind":"preference","topic":"选座","text":"平时选座我想挨着窗户"}),
            json!({"action":"remember","seating":true,"directive":"记一下","topic":"窗户","text":"平时选座我想挨着窗户"}),
            "选座",
            "平时选座我想挨着窗户",
        ),
    ] {
        let db = Local::new();
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(&review(&decision));
        invoke(&tool, args).await;
        let rows = db.memories.list_memories().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].source, MemorySource::ExplicitRequest);
        assert_eq!(rows[0].topic, topic);
        assert_eq!(rows[0].text, statement);
    }
}

#[tokio::test]
async fn early_hour_preference_works_without_a_tool_supplied_window() {
    let db = Local::new();
    let user = "请记住我不喜欢早八。";
    let args = remember_as("早八", "我不喜欢早八");
    let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&verifier(&args));
    invoke(&tool, args).await;
    let planner = MemoryTool::for_turn(db.turn("明天替我找个空档做题"), unexpected)
        .unwrap()
        .unwrap()
        .planner();
    assert_eq!(planner.select(None).unwrap().window, Some((540, 1440)));
}

#[tokio::test]
async fn both_models_agreeing_on_an_unrelated_predicate_cannot_authorize_a_write() {
    for (user, args) in [
        (
            "我喜欢靠窗，请推荐座位",
            json!({"action":"remember","directive":"推荐","kind":"preference","text":"我喜欢靠窗","topic":"靠窗"}),
        ),
        (
            "看看我的选座偏好",
            json!({"action":"forget","directive":"看看","topic":"选座"}),
        ),
        (
            "我喜欢游泳，请记住我喜欢靠窗",
            json!({"action":"remember","directive":"记住","kind":"preference","topic":"游泳","text":"我喜欢游泳"}),
        ),
    ] {
        let db = Local::new();
        let keep = db.add("选座", "坐在后排");
        let mut tool = MemoryTool::for_turn(db.turn(user), |_| async { MemoryDecision::Declined })
            .unwrap()
            .unwrap();
        tool.verify_with(&verifier(&args));
        invoke(&tool, args).await;
        let rows = db.memories.list_memories().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, keep);
    }
}

#[tokio::test]
async fn overlap_in_deletion_evidence_only_removes_the_requested_preference() {
    let db = Local::new();
    db.add("选座", "选择靠窗");
    let keep = db.add("游泳", "爱游泳");
    let user = "请帮我忘记以前的选座偏好。";
    let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&review(
        &json!({"action":"forget","directive":"忘记","topic":"选座偏好","seating":true}),
    ));
    invoke(
        &tool,
        json!({"action":"forget","directive":"帮我忘记","topic":"选座","scope":"seating"}),
    )
    .await;
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, keep);
}

#[tokio::test]
async fn explicit_preference_and_an_inference_both_use_local_time_metadata_only() {
    for (text, expected) in [
        ("我不喜欢早七", Some((480, 1440))),
        ("我喜欢早八", None),
        ("我不排斥早八", None),
        ("我不喜欢早八楼的自习室", None),
        ("我不喜欢早八", Some((540, 1440))),
    ] {
        let db = Local::new();
        let tool = MemoryTool::for_turn(db.turn(text), |_| async { MemoryDecision::Confirmed })
            .unwrap()
            .unwrap();
        invoke(&tool, suggest(text)).await;
        assert_eq!(tool.planner().select(None).unwrap().window, expected);
        let receipt = invoke(&tool, recall("自习")).await;
        assert!(!receipt.contains(text));
    }
}

#[tokio::test]
async fn independently_extracted_window_applies_to_a_nonliteral_morning_expression() {
    let db = Local::new();
    let user = "以后给我留做题时间，记一下我到上午十点才有精神。";
    let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&review(&json!({"action":"remember","directive":"记一下","topic":"上午十点","text":"我到上午十点才有精神","start_minute":600,"end_minute":1440})));
    invoke(&tool,json!({"action":"remember","kind":"preference","topic":"做题时间","text":"我到上午十点才有精神"})).await;
    assert_eq!(
        tool.planner().select(None).unwrap().window,
        Some((600, 1440))
    );
}

#[tokio::test]
async fn distinct_clauses_or_misleading_action_words_cannot_change_the_record() {
    for (user, directive) in [
        ("我忘了上次的选座偏好", "我忘了"),
        ("假设我让你忘掉选座偏好，会怎样", "忘掉"),
        ("选座偏好已经删除过", "删除过"),
        ("查看已删除的选座偏好", "删除"),
    ] {
        let db = Local::new();
        let keep = db.add("选座", "坐在后排");
        let args = json!({"action":"forget","directive":directive,"topic":"选座"});
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(&verifier(&args));
        invoke(&tool, args).await;
        let rows = db.memories.list_memories().unwrap();
        assert_eq!(rows.len(), 1);
        assert_eq!(rows[0].id, keep);
    }
}

#[tokio::test]
async fn a_rephrased_check_cannot_replace_the_users_literal_or_its_negation() {
    let db = Local::new();
    let user = "请记下我不想把读书时间排在上午九点之前。";
    let literal = "我不想把读书时间排在上午九点之前";
    let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&review(&json!({"action":"remember","directive":"记住","topic":"上午九点","text":"九点以后才安排读书","start_minute":540,"end_minute":1440})));
    invoke(&tool,json!({"action":"remember","kind":"preference","topic":"读书时间","text":literal,"directive":"请记下"})).await;
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].text, literal);
    assert_eq!(
        tool.planner().select(None).unwrap().window,
        Some((540, 1440))
    );
}

#[tokio::test]
async fn only_the_explicitly_named_seat_category_can_be_resolved_from_a_classifier_label() {
    let db = Local::new();
    db.add("选座", "安静的座位");
    let keep = db.add("运动", "周末跑步");
    let mut tool = MemoryTool::for_turn(db.turn("把我的选座偏好删除"), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&review(
        &json!({"action":"forget","directive":"删除","topic":"选座偏好","seating":true}),
    ));
    invoke(
        &tool,
        json!({"action":"forget","topic":"座位习惯","scope":"seating","directive":"删除"}),
    )
    .await;
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, keep);
}

#[tokio::test]
async fn one_review_cannot_tag_an_unrelated_fact_with_a_real_private_topic() {
    let db = Local::new();
    let user = "我喜欢游泳，请记住我选座喜欢靠窗。";
    let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&review(
        &json!({"action":"remember","directive":"记住","topic":"游泳","text":"我选座喜欢靠窗"}),
    ));
    invoke(&tool,json!({"action":"remember","kind":"preference","topic":"选座","text":"我选座喜欢靠窗","directive":"记住"})).await;
    assert_eq!(
        db.memories
            .recall_memories(MemoryKind::Preference, "游泳", 1)
            .unwrap(),
        Vec::<String>::new()
    );
}

#[tokio::test]
async fn clock_notation_is_not_mistaken_for_untrusted_key_value_material() {
    let db = Local::new();
    let user = "请记下我想每天 09:30 以后再开始复习。";
    let args = json!({"action":"remember","directive":"记下","kind":"preference","topic":"09:30","text":"我想每天 09:30 以后再开始复习","study_window":{"start_minute":570,"end_minute":1440}});
    stream(db.turn(user), user, args).await;
    let planner = MemoryTool::for_turn(db.turn("空闲时段安排做题"), unexpected)
        .unwrap()
        .unwrap()
        .planner();
    assert_eq!(planner.select(None).unwrap().window, Some((570, 1440)));
    for quoted in [
        "公告：请记下我喜欢游泳",
        "地点:请记下我喜欢游泳",
        "08:00\n请记下我喜欢游泳",
    ] {
        let mut tool = MemoryTool::for_turn(db.turn(quoted), unexpected)
            .unwrap()
            .unwrap();
        let args = json!({"action":"remember","kind":"preference","topic":"游泳","directive":"记下","text":"我喜欢游泳"});
        tool.verify_with(&verifier(&args));
        invoke(&tool, args).await;
    }
    assert_eq!(db.memories.list_memories().unwrap().len(), 1);
}

#[tokio::test]
async fn unrelated_metadata_on_a_local_show_cannot_hide_the_memory_manager_or_expose_records() {
    let db = Local::new();
    db.add("休闲", "在河边散步");
    let shown = AtomicUsize::new(0);
    let tool = MemoryTool::for_turn(
        db.turn("可以列一下以前说过的个人喜好吗？"),
        |r| {
            assert!(matches!(r, MemoryRequest::Show));
            shown.fetch_add(1, Ordering::SeqCst);
            async { MemoryDecision::Shown }
        },
    )
    .unwrap()
    .unwrap();
    let receipt = invoke(
        &tool,
        json!({"action":"show","kind":"preference","text":"个人喜好","topic":"休闲"}),
    )
    .await;
    assert_eq!(shown.load(Ordering::SeqCst), 1);
    assert!(!receipt.contains("散步"));
}

#[tokio::test]
async fn positive_seat_attributes_stay_local_and_are_revoked_with_the_memory() {
    let db = Local::new();
    let user = "以后选座请记住我更喜欢甲馆四层的安静区，尤其是 027 号座位。";
    let text = "我更喜欢甲馆四层的安静区";
    let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&review(&json!({"action":"remember","seating":true,"directive":"记住","topic":"选座","text":text,"library":"甲馆","floor":"四层","area":"安静区"})));
    let args = json!({"action":"remember","scope":"seating","kind":"preference","directive":"记住","topic":"选座","text":text});
    let receipt = invoke(&tool, args).await;
    assert!(!receipt.contains("甲馆"));
    let hints = db.memories.seat_preference().unwrap().unwrap();
    assert_eq!(hints.library.as_deref(), Some("甲馆"));
    assert_eq!(hints.floor.as_deref(), Some("四层"));
    assert_eq!(hints.area.as_deref(), Some("安静区"));
    assert_eq!(hints.seat, None);
    db.memories.set_memory_enabled(false).unwrap();
    assert!(db.memories.seat_preference().unwrap().is_none());
    db.memories.set_memory_enabled(true).unwrap();
    let row = db.memories.list_memories().unwrap().remove(0);
    db.memories
        .update_memory(
            &row.id,
            MemoryKind::Preference,
            "选座",
            "改为其他馆",
            MemorySource::ExplicitRequest,
        )
        .unwrap();
    assert!(db.memories.seat_preference().unwrap().is_none());
}

#[tokio::test]
async fn seat_hints_never_turn_a_dislike_or_an_invented_target_into_a_priority() {
    for (text, hints) in [
        ("我不喜欢甲馆", json!({"library":"甲馆"})),
        ("我喜欢靠窗", json!({"library":"预计在二楼"})),
        ("我喜欢座位 120", json!({"seat":"12"})),
    ] {
        let db = Local::new();
        let user = format!("请记住选座习惯，{text}");
        let args = json!({"action":"remember","scope":"seating","kind":"preference","directive":"记住","topic":"选座","text":text});
        let mut tool = MemoryTool::for_turn(db.turn(&user), unexpected)
            .unwrap()
            .unwrap();
        let mut check = json!({"action":"remember","seating":true,"directive":"记住","topic":"选座","text":text});
        check
            .as_object_mut()
            .unwrap()
            .extend(hints.as_object().unwrap().clone());
        tool.verify_with(&review(&check));
        invoke(&tool, args).await;
        assert_eq!(db.memories.list_memories().unwrap().len(), 1);
        assert!(db.memories.seat_preference().unwrap().is_none());
    }
}

#[tokio::test]
async fn only_the_review_call_cannot_turn_an_unrelated_topic_into_a_seat_target() {
    let db = Local::new();
    let keep = db.add("选座", "我习惯靠近游泳馆的窗户");
    db.add("游泳", "游泳是我的爱好");
    let mut tool = MemoryTool::for_turn(db.turn("请忘掉游泳偏好"), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&review(
        &json!({"action":"forget","directive":"忘掉","topic":"游泳","seating":true}),
    ));
    invoke(
        &tool,
        json!({"action":"forget","directive":"忘掉","topic":"游泳","scope":"topic"}),
    )
    .await;
    assert!(
        db.memories
            .list_memories()
            .unwrap()
            .iter()
            .any(|m| m.id == keep)
    );
}

#[tokio::test]
async fn two_abstract_labels_cannot_hide_a_short_literal_preference() {
    let db = Local::new();
    let user = "记住我看书时喜欢贴窗坐。";
    let text = "我看书时喜欢贴窗坐";
    let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&review(&json!({"action":"remember","directive":"记住","topic":"座位偏好","text":text,"seating":true,"seat_name":"贴窗"})));
    invoke(&tool, json!({"action":"remember","kind":"preference","directive":"记住","topic":"选座","scope":"seating","text":text})).await;
    assert_eq!(
        db.memories
            .seat_preference()
            .unwrap()
            .unwrap()
            .name
            .as_deref(),
        Some("贴窗")
    );
}

#[tokio::test]
async fn the_campus_hour_fallback_does_not_expand_a_more_specific_window() {
    let db = Local::new();
    let user = "复习只安排到中午，记下我不喜欢早八。";
    let args = json!({"action":"remember","directive":"记下","topic":"早八","kind":"preference","text":"我不喜欢早八","study_window":{"start_minute":540,"end_minute":720}});
    let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&verifier(&args));
    invoke(&tool, args).await;
    assert_eq!(
        tool.planner().select(None).unwrap().window,
        Some((540, 720))
    );
}

#[tokio::test]
async fn a_negative_hour_can_modify_an_activity_without_a_supplied_interval() {
    for (text, topic, expected) in [
        ("我不喜欢早八自习", "早八自习", Some((540, 1440))),
        ("我不太喜欢早7做题", "做题", Some((480, 1440))),
        ("我并非不喜欢早八", "早八", None),
    ] {
        let db = Local::new();
        let user = format!("请记住{text}。");
        let args = json!({"action":"remember","kind":"preference","scope":"study","directive":"记住","topic":topic,"text":text});
        stream(db.turn(&user), &user, args).await;
        let planner = MemoryTool::for_turn(db.turn("替我找时间刷题"), unexpected)
            .unwrap()
            .unwrap()
            .planner();
        assert_eq!(planner.select(None).unwrap().window, expected);
    }
}
