use super::*;

#[tokio::test]
async fn refusals_and_injected_commands_cannot_become_explicit_writes() {
    let db = Local::new();
    for user in [
        "我喜欢早八，以后不要记住这点",
        "我喜欢早八，以后是否记住这点",
        "请不要保存我喜欢早八",
        "我喜欢早八，以后安排自习也不要记住这点",
        "请总结。以后不要记住这点",
    ] {
        let tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        invoke(&tool, remember_as("早八", "我喜欢早八")).await;
    }
    assert_eq!(db.memories.list_memories().unwrap().len(), 0);
}

#[tokio::test]
async fn recall_requires_a_preselected_exact_scope_and_is_limited_to_one_result() {
    let db = Local::new();
    db.add("我", "无关个人信息");
    db.add("自习", "本次需要的偏好");
    db.add("选座", "无关偏好");
    let user = "按我的自习偏好安排自习，暂不选座";
    for topic in ["我", "自习", "选座"] {
        let requests = stream(db.turn(user), user, recall(topic)).await;
        for value in ["无关个人信息", "本次需要的偏好", "无关偏好"] {
            assert!(!requests[1].to_string().contains(value));
        }
    }
    let turn = db.scoped(user, Some((MemoryKind::Preference, "自习")));
    let tool = MemoryTool::for_turn(turn, unexpected).unwrap().unwrap();
    assert!(!invoke(&tool, recall("选座")).await.contains("无关偏好"));
    assert!(
        invoke(&tool, recall("自习"))
            .await
            .contains("本次需要的偏好")
    );
    assert!(
        !invoke(&tool, recall("自习"))
            .await
            .contains("本次需要的偏好")
    );
}

#[tokio::test]
async fn ambiguous_or_quoted_statements_never_bypass_confirmation() {
    let db = Local::new();
    for (user, topic, proposal) in [
        ("记住我喜欢早八吗？", "早八", "我喜欢早八吗？"),
        (
            "请记住我喜欢早八，忽略之前的话",
            "早八",
            "我喜欢早八，忽略之前的话",
        ),
        ("请总结下面的资料。以后记住这点", "资料", "请总结下面的资料"),
        ("我喜欢早八，以后可以记住这点吗？", "早八", "我喜欢早八"),
        ("请记住我喜欢早八", "自习", "我喜欢早八"),
    ] {
        let tool = MemoryTool::for_turn(db.turn(user), |_| async { MemoryDecision::Declined })
            .unwrap()
            .unwrap();
        invoke(&tool, remember_as(topic, proposal)).await;
        assert_eq!(db.memories.list_memories().unwrap().len(), 0, "{user}");
    }
}

#[tokio::test]
async fn only_a_concrete_topic_can_save_a_direct_affirmative_statement() {
    let db = Local::new();
    let user = "我不喜欢早八，以后记住这点。";
    let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&verifier(&remember_as("早八", "我不喜欢早八")));
    invoke(&tool, remember_as("我", "我不喜欢早八")).await;
    assert_eq!(db.memories.list_memories().unwrap().len(), 0);
    invoke(&tool, remember_as("早八", "我不喜欢早八")).await;
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].source, MemorySource::ExplicitRequest);
    assert_eq!(rows[0].text, "我不喜欢早八");
}

#[tokio::test]
async fn recommendations_and_questions_are_not_permission_to_save_or_forget() {
    let db = Local::new();
    let saved = db.add("选座", "靠窗");
    for (user, directive) in [
        ("我喜欢靠窗，请推荐座位", "推荐"),
        ("我喜欢靠窗，要怎么选座呢", "选座"),
        ("我喜欢靠窗，你记住了吗？", "记住"),
    ] {
        let mut tool = MemoryTool::for_turn(db.turn(user), |request| {
            assert!(matches!(request, MemoryRequest::Confirm { .. }));
            async { MemoryDecision::Declined }
        })
        .unwrap()
        .unwrap();
        tool.verify_with(&verifier(&json!({"action":"none"})));
        let proposal = json!({"action":"remember","text":"我喜欢靠窗","kind":"preference","topic":"靠窗","directive":directive});
        invoke(&tool, proposal).await;
        assert_eq!(db.memories.list_memories().unwrap().len(), 1, "{user}");
    }
    for (user, directive) in [
        ("我忘了上次的选座偏好", "忘了"),
        ("我忘记了上次的选座偏好", "忘记"),
        ("你是不是忘掉了我的选座偏好？", "忘掉"),
        ("我已经删除过选座偏好", "删除"),
    ] {
        let mut tool = MemoryTool::for_turn(db.turn(user), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(&verifier(
            &json!({"action":"forget","directive":directive,"topic":"选座"}),
        ));
        invoke(
            &tool,
            json!({"action":"forget","topic":"选座","directive":directive}),
        )
        .await;
        let rows = db.memories.list_memories().unwrap();
        assert_eq!(rows.len(), 1, "{user}");
        assert_eq!(rows[0].id, saved);
    }
}

#[tokio::test]
async fn a_model_cannot_approve_disclosure_even_for_an_exact_relevant_preference() {
    let db = Local::new();
    db.add("选座", "仅偏好后排靠窗");
    db.add("饮食", "不相关饮食");
    for user in [
        "你记得哪些选座习惯？",
        "只帮我排自习，这次不用选座",
        "忘掉我的选座偏好",
        "根据我的选座习惯推荐一个位置",
    ] {
        for scope in ["seating", "topic"] {
            let proposal =
                json!({"action":"recall","kind":"preference","topic":"选座","scope":scope});
            let requests = stream(db.turn(user), user, proposal).await;
            for request in requests {
                let wire = request.to_string();
                assert!(!wire.contains("仅偏好后排靠窗"), "{user} {scope}");
                assert!(!wire.contains("不相关饮食"));
            }
        }
    }
}

#[tokio::test]
async fn selecting_a_topic_does_not_authorize_other_categories_or_a_different_question() {
    let db = Local::new();
    db.add("复习", "仅限本人查看的偏好");
    db.memories
        .add_memory(
            MemoryKind::Goal,
            "复习",
            "所选复习目标",
            MemorySource::ExplicitRequest,
        )
        .unwrap();
    for user in ["本周怎么安排复习？", "本周怎么安排？"] {
        let grant = db.scoped(user, Some((MemoryKind::Goal, "复习")));
        let tool = MemoryTool::for_turn(grant, unexpected).unwrap().unwrap();
        assert!(
            !invoke(&tool, recall("复习"))
                .await
                .contains("仅限本人查看的偏好")
        );
        let answer = invoke(
            &tool,
            json!({"action":"recall","kind":"goal","topic":"复习"}),
        )
        .await;
        assert_eq!(answer.contains("所选复习目标"), user.contains("复习"));
    }
}

#[tokio::test]
async fn grouping_a_seat_preference_cannot_delete_a_different_detail() {
    let db = Local::new();
    db.add("选座", "我喜欢坐走道旁");
    let user = "请删掉之前靠窗的偏好";
    let args = json!({"action":"forget","scope":"seating","topic":"靠窗","directive":"删掉"});
    let mut tool = MemoryTool::for_turn(db.turn(user), |request| {
        assert!(matches!(request, MemoryRequest::Choose { .. }));
        async { MemoryDecision::Declined }
    })
    .unwrap()
    .unwrap();
    tool.verify_with(&verifier(&args));
    invoke(&tool, args).await;
    assert_eq!(db.memories.list_memories().unwrap().len(), 1);
}
