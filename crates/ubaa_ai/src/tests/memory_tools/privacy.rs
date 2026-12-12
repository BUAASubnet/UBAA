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
    let tool = MemoryTool::for_turn(db.turn(user), unexpected)
        .unwrap()
        .unwrap();
    invoke(&tool, remember_as("我", "我不喜欢早八")).await;
    assert_eq!(db.memories.list_memories().unwrap().len(), 0);
    invoke(&tool, remember_as("早八", "我不喜欢早八")).await;
    let rows = db.memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].source, MemorySource::ExplicitRequest);
    assert_eq!(rows[0].text, "我不喜欢早八");
}
