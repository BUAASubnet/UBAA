use super::{
    assistant::{answer, body, model},
    fixture::{ACCOUNT, Root, request},
    streaming::{ask, turn},
};
use crate::tests::memory_tools::audit;
use crate::{
    AiError, Assistant, CampusTool, History, MemoryDecision, MemoryKind, MemoryRequest,
    MemorySource, MemoryTurn, PersonalMemories, TemporaryConversation,
    campus::CampusTask,
    classrooms::{Answer, Campus},
    tests::{
        classrooms::{afternoon, fixture},
        notice_response, now,
    },
};
use rig_http::test_utils::MockHttpResponse;
use serde_json::{Value, json};
use std::sync::{Arc, Mutex};

fn call(name: &str, args: &Value) -> MockHttpResponse {
    turn(
        &json!({"role":"assistant", "tool_calls":[{"index":0,"id":name,"type":"function",
        "function":{"name":name,"arguments":args.to_string()}}]}),
        "tool_calls",
    )
}
fn memory(action: &str, topic: &str) -> MockHttpResponse {
    let mut value = json!({"action":action,"topic":topic});
    if action != "forget" {
        value["kind"] = json!("preference");
    }
    if action == "remember" {
        value["text"] = json!("我喜欢下午自习");
        value["directive"] = json!("记住");
    } else if action == "forget" {
        value["directive"] = json!("忘掉");
    }
    call("personal_memory", &value)
}
fn rooms() -> MockHttpResponse {
    call("find_study_classrooms", &json!(afternoon()))
}

fn storage(root: &Root) -> (History, PersonalMemories, String) {
    let history = History::open(&root.0, ACCOUNT).unwrap();
    let memories = PersonalMemories::open(&history, [7; 32]).unwrap();
    memories.set_memory_enabled(true).unwrap();
    let id = history.create("service", "本机标题").unwrap();
    (history, memories, id)
}
fn binding<'a>(
    root: &Root,
    memories: &PersonalMemories,
    user: &'a str,
    topic: Option<&'a str>,
) -> MemoryTurn<'a> {
    MemoryTurn::Regular {
        memories: memories.clone(),
        account: root.context().guard,
        user,
        reference: None,
        recall_scope: topic.map(|t| (MemoryKind::Preference, t)),
    }
}
async fn unexpected(_: MemoryRequest) -> MemoryDecision {
    panic!("不应弹窗")
}
fn names(request: &Value) -> Vec<&str> {
    request["tools"]
        .as_array()
        .into_iter()
        .flatten()
        .map(|tool| tool["function"]["name"].as_str().unwrap())
        .collect()
}

#[tokio::test]
async fn saved_chat_combines_memory_agenda_and_classrooms_with_only_selected_fields() {
    let root = Root::new();
    let (history, memories, id) = storage(&root);
    for (topic, text) in [("自习", "下午优先"), ("选座", "不外发偏好")] {
        memories
            .add_memory(
                MemoryKind::Preference,
                topic,
                text,
                MemorySource::ExplicitRequest,
            )
            .unwrap();
    }
    let (room_root, _, room_tool) = fixture(Some(Campus::Shahe), 0, &["6,7,8"]);
    let cards = Arc::new(Mutex::new(Vec::new()));
    let output = cards.clone();
    let query = "请参考我的自习偏好，查下周三的课和空教室";
    let (mut ai, client) = model([
        memory("recall", "自习"),
        ask("courses", &request(CampusTask::Schedule)),
        rooms(),
        answer(),
        answer(),
    ]);
    let context = root.context();
    ai.bind_account(context.guard.clone());
    let ai = ai
        .with_memory(binding(&root, &memories, query, Some("自习")), unexpected)
        .with_classrooms(room_tool.with_card(move |card| {
            output.lock().unwrap().push(card);
            true
        }))
        .with_campus(CampusTool::new(
            context,
            || false,
            |card| {
                assert_eq!(card.request.task, CampusTask::Schedule);
                true
            },
        ));
    ai.stream_with_history(&history, "service", &id, query, |_| true)
        .await
        .unwrap();
    assert_eq!(client.requests().len(), 4);
    assert_eq!(names(&body(&client, 0)).len(), 3);
    assert!(!body(&client, 0).to_string().contains("下午优先"));
    assert!(body(&client, 1).to_string().contains("下午优先"));
    let wire = body(&client, 3).to_string();
    assert!(wire.contains("教室0") && wire.contains("missing"));
    for private in [
        ACCOUNT,
        "不外发偏好",
        "内部编号",
        "内部楼层",
        "不应回显",
        "本机标题",
    ] {
        assert!(!wire.contains(private));
    }
    assert!(matches!(
        cards.lock().unwrap().as_slice(),
        [Answer::Rooms { .. }]
    ));
    assert_eq!(history.messages(&id).unwrap().len(), 2);
    ai.stream_with_history(&history, "service", &id, "继续", |_| true)
        .await
        .unwrap();
    let replay = body(&client, 4);
    assert!(!names(&replay).contains(&"personal_memory"));
    assert!(replay["messages"].to_string().contains("明天有课"));
    for private in ["下午优先", "教室0", "tool_call_id"] {
        assert!(!replay.to_string().contains(private));
    }
    drop(ai);
    drop(room_root);
}

#[tokio::test]
async fn only_an_explicit_saved_turn_can_write_and_forget() {
    use crate::{Activity::Memory, Phase};
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    let (mut ai, client) = model([
        memory("remember", "自习"),
        audit("remember", "记住", "自习", Some("我喜欢下午自习")),
        answer(),
        memory("forget", "自习"),
        audit("forget", "忘掉", "自习", None),
        answer(),
    ]);
    ai.bind_account(root.context().guard);
    let events = Arc::new(Mutex::new(Vec::new()));
    let log = events.clone();
    let ai = ai.with_events(move |tool, phase| {
        log.lock().unwrap().push((tool, phase));
        true
    });
    for (user, count) in [("请记住我喜欢下午自习", 1), ("忘掉自习偏好", 0)] {
        ai.with_memory(binding(&root, &memories, user, None), unexpected)
            .stream_with_history(&db, "service", &id, user, |_| true)
            .await
            .unwrap();
        assert_eq!(memories.list_memories().unwrap().len(), count);
    }
    assert_eq!(
        *events.lock().unwrap(),
        [
            (Memory, Phase::Started),
            (Memory, Phase::Saved),
            (Memory, Phase::Completed),
            (Memory, Phase::Started),
            (Memory, Phase::Forgotten),
            (Memory, Phase::Completed),
        ]
    );
    assert_eq!(client.requests().len(), 6);
    assert_eq!(db.messages(&id).unwrap().len(), 4);
}

#[tokio::test]
async fn temporary_probe_draft_and_foreign_history_never_register_personal_memory() {
    let root = Root::new();
    let (_, memories, _) = storage(&root);
    let foreign = History::open(&root.0, "00000000000000000000000000000002").unwrap();
    let id = foreign.create("service", "标题").unwrap();
    let user = "请记住我喜欢下午自习";
    let (mut ai, client) = model([answer(), answer(), answer()]);
    ai.bind_account(root.context().guard);
    let ai = ai.with_memory(binding(&root, &memories, user, None), unexpected);
    ai.stream_temporary(&TemporaryConversation::default(), user, |_| true)
        .await
        .unwrap();
    ai.stream(user, |_| true).await.unwrap();
    ai.stream_with_history(&foreign, "service", &id, user, |_| true)
        .await
        .unwrap();
    for i in 0..3 {
        assert_eq!(names(&body(&client, i)), [] as [&str; 0]);
    }
    let notice = notice_response("2026-12-13 16:00", "2026-12-13 17:00");
    let mut ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), notice.clone()).unwrap();
    ai.bind_account(root.context().guard);
    ai.with_memory(binding(&root, &memories, user, None), unexpected)
        .draft(user, now())
        .await
        .unwrap();
    assert_eq!(
        names(&serde_json::from_slice(&notice.requests()[0].body).unwrap()),
        ["submit"]
    );
    assert_eq!(memories.list_memories().unwrap().len(), 0);
}

#[tokio::test]
async fn unavailable_rooms_and_disabled_memory_do_not_block_agenda() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    memories.set_memory_enabled(false).unwrap();
    let (_rooms, _, tool) = fixture(Some(Campus::Shahe), 1, &[]);
    let user = "按我的自习偏好查课表和教室";
    let (mut ai, client) = model([
        rooms(),
        ask("course", &request(CampusTask::Schedule)),
        answer(),
    ]);
    let context = root.context();
    ai.bind_account(context.guard.clone());
    let ai = ai
        .with_campus(CampusTool::new(context, || false, |_| true))
        .with_classrooms(tool)
        .with_memory(binding(&root, &memories, user, Some("自习")), unexpected);
    ai.stream_with_history(&db, "service", &id, user, |_| true)
        .await
        .unwrap();
    assert_eq!(names(&body(&client, 0)).len(), 2);
    let wire = body(&client, 2).to_string();
    assert!(wire.contains("missing") && !wire.contains("不应回显"));
}

#[tokio::test]
async fn changed_recipient_during_classroom_delivery_stops_the_next_model_request() {
    let root = Root::new();
    let (db, _, id) = storage(&root);
    let (_rooms, _, tool) = fixture(Some(Campus::Shahe), 0, &["6,7,8"]);
    let (mut ai, client) = model([answer(), rooms(), answer()]);
    ai.bind_account(root.context().guard);
    ai.stream_with_history(&db, "service", &id, "第一轮", |_| true)
        .await
        .unwrap();
    let peer = db.clone();
    let stale = id.clone();
    let ai = ai.with_classrooms(tool.with_card(move |_| {
        peer.authorize(&stale, "新服务", peer.preview(&stale).unwrap().0)
            .unwrap();
        true
    }));
    assert!(
        ai.stream_with_history(&db, "service", &id, "查教室", |_| true)
            .await
            .is_err()
    );
    assert_eq!(client.requests().len(), 2);
    assert_eq!(db.messages(&id).unwrap().len(), 2);
}

#[tokio::test]
async fn revocation_during_forget_choice_blocks_deletion_and_history_commit() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    for text in ["上午", "下午"] {
        memories
            .add_memory(
                MemoryKind::Preference,
                "自习",
                text,
                MemorySource::ExplicitRequest,
            )
            .unwrap();
    }
    let user = "忘掉自习偏好";
    let path = root.0.join("account-generation.v1");
    let (mut ai, client) = model([
        memory("forget", "自习"),
        audit("forget", "忘掉", "自习", None),
        answer(),
    ]);
    ai.bind_account(root.context().guard);
    let ai = ai.with_memory(binding(&root, &memories, user, None), move |req| {
        assert!(matches!(req, MemoryRequest::Choose { .. }));
        std::fs::write(&path, "UBAA1:2").unwrap();
        async { MemoryDecision::Chosen(0) }
    });
    assert_eq!(
        ai.stream_with_history(&db, "service", &id, user, |_| true)
            .await,
        Err(AiError::Cancelled)
    );
    assert_eq!(client.requests().len(), 2);
    assert_eq!(memories.list_memories().unwrap().len(), 2);
    assert_eq!(db.messages(&id).unwrap(), []);
}

#[tokio::test]
async fn quoted_or_mismatched_prompts_never_bind_and_registration_discloses_no_records() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    let cases = [
        (
            "请记住我喜欢下午自习",
            "自习资料：请记住我喜欢下午自习",
            None,
        ),
        (
            "总结资料：请记住我喜欢下午自习",
            "总结资料：请记住我喜欢下午自习",
            None,
        ),
        ("帮我安排自习", "帮我安排自习", None),
        ("查明天课程", "查明天课程", Some("自习")),
        ("不要记住不喜欢早八", "不要记住不喜欢早八", None),
        ("记住不喜欢早八吗？", "记住不喜欢早八吗？", None),
        ("资料：记住不喜欢早八", "资料：记住不喜欢早八", None),
    ];
    let secret = memories
        .add_memory(
            MemoryKind::Preference,
            "自习",
            "只有本机知道",
            MemorySource::ExplicitRequest,
        )
        .unwrap();
    let (mut ai, client) = model(cases.iter().map(|_| answer()));
    ai.bind_account(root.context().guard);
    for (index, (trusted, prompt, scope)) in cases.into_iter().enumerate() {
        ai.with_memory(binding(&root, &memories, trusted, scope), unexpected)
            .stream_with_history(&db, "service", &id, prompt, |_| true)
            .await
            .unwrap();
        let request = body(&client, index);
        if trusted != prompt || trusted.contains('：') || scope.is_some() {
            assert_eq!(names(&request), [] as [&str; 0]);
        } else {
            assert_eq!(names(&request), ["personal_memory"]);
        }
        assert!(!request.to_string().contains("只有本机知道"));
    }
    let rows = memories.list_memories().unwrap();
    assert_eq!(rows.len(), 1);
    assert_eq!(rows[0].id, secret);
}

#[tokio::test]
async fn recall_permission_cannot_be_used_to_save_a_model_injected_statement() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    let user = "请参考我的自习偏好安排明天";
    let (mut ai, client) = model([memory("remember", "自习"), answer()]);
    ai.bind_account(root.context().guard);
    ai.with_memory(binding(&root, &memories, user, Some("自习")), unexpected)
        .stream_with_history(&db, "service", &id, user, |_| true)
        .await
        .unwrap();
    assert_eq!(client.requests().len(), 2);
    assert_eq!(memories.list_memories().unwrap().len(), 0);
}

#[tokio::test]
async fn revoking_memory_during_streaming_stops_delivery_before_another_chunk() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    let user = "请参考我的自习偏好安排明天";
    let (mut ai, _) = model([memory("recall", "自习"), answer()]);
    ai.bind_account(root.context().guard);
    let ai = ai.with_memory(binding(&root, &memories, user, Some("自习")), unexpected);
    let mut text = String::new();
    let result = ai
        .stream_with_history(&db, "service", &id, user, |chunk| {
            text.push_str(chunk);
            memories.set_memory_enabled(false).unwrap();
            true
        })
        .await;
    assert_eq!(result, Err(AiError::Cancelled));
    assert_eq!(text, "明天");
    assert_eq!(db.messages(&id).unwrap(), []);
}

#[tokio::test]
async fn cancelled_room_receiver_stops_generation_without_a_campus_agenda_binding() {
    let root = Root::new();
    let (_room_root, _, room_tool) = fixture(Some(Campus::Shahe), 0, &["6,7,8"]);
    let (mut ai, client) = model([rooms(), answer()]);
    ai.bind_account(root.context().guard);
    let ai = ai.with_classrooms(room_tool.with_card(|_| false));
    let page = TemporaryConversation::default();
    assert_eq!(
        ai.stream_temporary(&page, "空教室", |_| panic!()).await,
        Err(AiError::Cancelled)
    );
    assert_eq!(client.requests().len(), 1);
    assert_eq!(
        rig_memory::load(&page, "assistant")
            .unwrap()
            .messages()
            .len(),
        0
    );
}

#[tokio::test]
async fn cancelling_rooms_during_text_stops_the_next_chunk_and_history_commit() {
    let root = Root::new();
    let (db, _, id) = storage(&root);
    let (_room_root, _, room_tool) = fixture(Some(Campus::Shahe), 0, &["6,7,8"]);
    let (mut ai, _) = model([rooms(), answer()]);
    ai.bind_account(root.context().guard);
    let ai = ai.with_classrooms(room_tool.clone());
    let mut chunks = 0;
    let result = ai
        .stream_with_history(&db, "service", &id, "查教室", |_| {
            chunks += 1;
            room_tool.cancel();
            true
        })
        .await;
    assert_eq!(result, Err(AiError::Cancelled));
    assert_eq!(chunks, 1);
    assert_eq!(db.messages(&id).unwrap(), []);
}

#[tokio::test]
async fn remember_preference_without_pronoun_show_and_forget_only_the_named_topic() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    memories
        .add_memory(
            MemoryKind::Preference,
            "选座",
            "坐在前排",
            MemorySource::ExplicitRequest,
        )
        .unwrap();
    let (mut ai, client) = model([
        call(
            "personal_memory",
            &json!({"action":"remember","directive":"记住","kind":"preference","topic":"早八","text":"不喜欢早八"}),
        ),
        audit("remember", "记住", "早八", Some("不喜欢早八")),
        answer(),
        call("personal_memory", &json!({"action":"show"})),
        answer(),
        memory("forget", "选座"),
        audit("forget", "忘掉", "选座", None),
        answer(),
    ]);
    ai.bind_account(root.context().guard);
    let shown = Arc::new(std::sync::atomic::AtomicBool::new(false));
    for user in ["记住不喜欢早八", "查看记忆", "忘掉选座偏好"] {
        let flag = shown.clone();
        ai.with_memory(binding(&root, &memories, user, None), move |request| {
            assert_eq!(user, "查看记忆");
            assert!(matches!(request, MemoryRequest::Show));
            flag.store(true, std::sync::atomic::Ordering::SeqCst);
            async { MemoryDecision::Shown }
        })
        .stream_with_history(&db, "service", &id, user, |_| true)
        .await
        .unwrap();
        let rows = memories.list_memories().unwrap();
        assert_eq!(rows.len(), if user == "忘掉选座偏好" { 1 } else { 2 });
        assert!(
            rows.iter()
                .any(|m| m.topic == "早八" && m.text == "不喜欢早八")
        );
    }
    assert!(shown.load(std::sync::atomic::Ordering::SeqCst));
    assert!(!body(&client, 4).to_string().contains("坐在前排"));
}

#[tokio::test]
async fn forget_conflicting_goals_shows_progress_only_in_the_local_choice() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    for progress in [35, 70] {
        memories
            .save_memory(
                None,
                MemoryKind::Goal,
                "语言",
                "周末复习英语",
                MemorySource::ExplicitRequest,
                Some(crate::MemoryStudy {
                    due_date: Some("2027-05-19".into()),
                    progress: Some(progress),
                    status: Some(crate::GoalStatus::Paused),
                    follow_up: true,
                    ..Default::default()
                }),
            )
            .unwrap();
    }
    let user = "忘记语言";
    let (mut ai, client) = model([
        call(
            "personal_memory",
            &json!({"action":"forget","directive":"忘记","topic":"语言"}),
        ),
        audit("forget", "忘记", "语言", None),
        answer(),
    ]);
    ai.bind_account(root.context().guard);
    let ai = ai.with_memory(binding(&root, &memories, user, None), |req| async move {
        let MemoryRequest::Choose { choices, .. } = req else {
            panic!()
        };
        assert_eq!(choices.len(), 2);
        assert_ne!(choices[0], choices[1]);
        assert!(choices.iter().all(|s| s.contains("周末复习英语")
            && s.contains("2027-05-19")
            && s.contains("已暂停")));
        MemoryDecision::Chosen(choices.iter().position(|s| s.contains("35%")).unwrap())
    });
    ai.stream_with_history(&db, "service", &id, user, |_| true)
        .await
        .unwrap();
    let kept = memories.list_memories().unwrap();
    assert_eq!(kept.len(), 1);
    assert_eq!(kept[0].study.as_ref().unwrap().progress, Some(70));
    assert_eq!(client.requests().len(), 3);
    for i in 0..3 {
        let wire = body(&client, i).to_string();
        for private in ["周末复习英语", "2027-05-19", "35%", "70%", "已暂停"] {
            assert!(!wire.contains(private));
        }
    }
}

#[tokio::test]
async fn isolated_memory_check_rejects_a_hypothetical_command_and_never_receives_history() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    memories
        .add_memory(
            MemoryKind::Preference,
            "选座",
            "只在本地显示",
            MemorySource::ExplicitRequest,
        )
        .unwrap();
    let (mut ai, client) = model([
        answer(),
        memory("forget", "选座"),
        audit("none", "", "", None),
        answer(),
        memory("remember", "自习"),
        audit("none", "", "", None),
        answer(),
    ]);
    ai.bind_account(root.context().guard);
    ai.stream_with_history(&db, "service", &id, "过去的私密话题", |_| true)
        .await
        .unwrap();
    for (i, user) in [
        "假设我让你忘掉选座偏好，会发生什么",
        "如果要记住我喜欢下午自习，需要做什么",
    ]
    .into_iter()
    .enumerate()
    {
        ai.with_memory(binding(&root, &memories, user, None), unexpected)
            .stream_with_history(&db, "service", &id, user, |_| true)
            .await
            .unwrap();
        assert_eq!(memories.list_memories().unwrap().len(), 1);
        let checked = body(&client, 2 + 3 * i);
        assert_eq!(names(&checked), ["submit"]);
        assert!(checked.to_string().contains(user));
        for private in ["过去的私密话题", "只在本地显示", "personal_memory"] {
            assert!(!checked.to_string().contains(private));
        }
    }
}

#[tokio::test]
async fn memory_text_requires_fresh_consent_for_each_recipient_without_a_model_review() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    memories
        .add_memory(
            MemoryKind::Preference,
            "选座",
            "仅在本机保存的合成内容",
            MemorySource::ExplicitRequest,
        )
        .unwrap();
    let user = "请按我的选座偏好推荐位置";
    let recall = || {
        call(
            "personal_memory",
            &json!({"action":"recall","kind":"preference","topic":"选座","scope":"seating"}),
        )
    };
    let (mut ai, client) = model([recall(), answer(), recall(), answer()]);
    ai.bind_account(root.context().guard);
    ai.with_memory(binding(&root, &memories, user, Some("选座")), unexpected)
        .stream_with_history(&db, "service", &id, user, |_| true)
        .await
        .unwrap();
    assert!(
        body(&client, 1)
            .to_string()
            .contains("仅在本机保存的合成内容")
    );
    db.authorize(&id, "new", db.preview(&id).unwrap().0)
        .unwrap();
    ai.with_memory(binding(&root, &memories, user, None), unexpected)
        .stream_with_history(&db, "new", &id, user, |_| true)
        .await
        .unwrap();
    let actions = |index| {
        body(&client, index)["tools"][0]["function"]["parameters"]["$defs"]["Action"]["enum"]
            .clone()
    };
    assert_eq!(actions(0), json!(["recall"]));
    assert_eq!(actions(2), json!(["remember", "suggest", "show", "forget"]));
    assert_eq!(client.requests().len(), 4);
    for index in [2, 3] {
        let request = body(&client, index);
        assert!(!request.to_string().contains("仅在本机保存的合成内容"));
        assert!(!names(&request).contains(&"submit"));
    }
}

#[tokio::test]
async fn losing_the_event_receiver_stops_before_the_tool_writes() {
    let root = Root::new();
    let (db, memories, id) = storage(&root);
    let user = "请记住我喜欢下午自习";
    let (mut ai, client) = model([
        memory("remember", "自习"),
        audit("remember", "记住", "自习", Some("我喜欢下午自习")),
        answer(),
    ]);
    ai.bind_account(root.context().guard);
    let result = ai
        .with_memory(binding(&root, &memories, user, None), unexpected)
        .with_events(|_, _| false)
        .stream_with_history(&db, "service", &id, user, |_| true)
        .await;
    assert_eq!(result, Err(AiError::Cancelled));
    assert_eq!(client.requests().len(), 1);
    assert_eq!(memories.list_memories().unwrap().len(), 0);
}

#[tokio::test]
async fn 普通聊天绑定校园和办理工具后仍能带上上一轮通知续聊() {
    use crate::{RecordTool, agenda_tools::Actions, study::StudyTool};
    let root = Root::new();
    let (history, memories, id) = storage(&root);
    let notice = "群通知：2026-12-14 16:00 至 17:00 在甲楼301 复习。";
    let follow_up = "把这条群通知转换成日程。";
    let reply = "收到这条通知。";
    let (mut ai, client) = model([
        turn(&json!({"role":"assistant", "content":reply}), "stop"),
        answer(),
    ]);
    ai.bind_account(root.context().guard);
    let (_room, _, classroom) = fixture(Some(Campus::Shahe), 0, &[]);
    let campus = CampusTool::new(root.context(), || false, |_| panic!("未发起查询"));
    let ai = ai
        .with_campus(campus.clone())
        .with_study(StudyTool::new(campus, None, |_| panic!("未委托规划")))
        .with_classrooms(classroom);
    for user in [notice, follow_up] {
        let mut record = RecordTool::new(root.context().guard, false, |_| async {
            panic!("未请求本机资料")
        });
        record.bind_guide(|_| async { panic!("未委托本机操作") });
        let result = ai
            .with_record(record)
            .with_actions(Actions::new(String::new(), false, true))
            .with_memory(binding(&root, &memories, user, None), unexpected)
            .stream_with_history(&history, "service", &id, user, |_| true)
            .await;
        assert_eq!(result, Ok(()), "已请求 {} 次", client.requests().len());
    }
    assert_eq!(client.requests().len(), 2);
    let second = body(&client, 1);
    let tools = names(&second);
    for name in [
        "propose_task",
        "campus_guide",
        "read_selected_record",
        "personal_memory",
        "campus_agenda",
        "find_study_classrooms",
    ] {
        assert!(tools.contains(&name), "缺少 {name}");
    }
    let messages = second["messages"].to_string();
    for text in [notice, reply, follow_up] {
        assert!(messages.contains(text));
    }
    assert_eq!(history.messages(&id).unwrap().len(), 4);
}

#[tokio::test]
async fn 临时续聊不能把工具余量用于正文或忽略超额工具说明() {
    use crate::agenda_tools::Actions;
    let root = Root::new();
    let (mut ai, client) = model([answer()]);
    ai.bind_account(root.context().guard);
    let page = TemporaryConversation::default();
    ai.stream_temporary(&page, "请保留完整的限制条件。", |_| true)
        .await
        .unwrap();
    // 第一组仅正文就超限，第二组只扩大工具定义里的待补事项说明。
    for (prompt, context) in [
        ("资料".repeat(4096), String::new()),
        ("继续".into(), "待补事项".repeat(4096)),
    ] {
        let result = ai
            .with_actions(Actions::new(context, false, true))
            .stream_temporary(&page, &prompt, |_| true)
            .await;
        assert_eq!(result, Err(AiError::History));
    }
    assert_eq!(client.requests().len(), 1);
}

#[tokio::test]
async fn 同轮接续只隐藏首轮专用工具且独立核对与组合读取不变() {
    use crate::{RecordState, RecordTool, agenda_tools::Actions, study::StudyTool};
    let root = Root::new();
    let (history, memories, id) = storage(&root);
    let user = "请记住我喜欢下午自习，再查课表和空教室";
    let (mut ai, client) = model([
        memory("remember", "自习"),
        audit("remember", "记住", "自习", Some("我喜欢下午自习")),
        ask("courses", &request(CampusTask::Schedule)),
        rooms(),
        answer(),
    ]);
    ai.bind_account(root.context().guard);
    let mut record = RecordTool::new(root.context().guard, false, |_| async {
        RecordState::Shown
    });
    record.bind_guide(|_| async { panic!("未委托本机操作") });
    let (_room, _, classroom) = fixture(Some(Campus::Shahe), 0, &["6,7,8"]);
    let campus = CampusTool::new(root.context(), || false, |_| true);
    ai.with_memory(binding(&root, &memories, user, None), unexpected)
        .with_record(record)
        .with_actions(Actions::new(String::new(), false, true))
        .with_campus(campus.clone())
        .with_study(StudyTool::new(campus, None, |_| true))
        .with_classrooms(classroom)
        .stream_with_history(&history, "service", &id, user, |_| true)
        .await
        .unwrap();
    assert_eq!(client.requests().len(), 5);
    assert_eq!(names(&body(&client, 1)), ["submit"]);
    let first = body(&client, 0);
    let first_only = ["propose_task", "campus_guide"];
    assert!(first_only.iter().all(|name| names(&first).contains(name)));
    let expected: Vec<_> = first["tools"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|t| !first_only.contains(&t["function"]["name"].as_str().unwrap()))
        .collect();
    assert!(!names(&first).contains(&"suggest_study_plan"));
    assert_eq!(expected.len(), 4);
    for index in 2..=4 {
        let next = body(&client, index);
        assert_eq!(names(&next).len(), expected.len());
        assert_eq!(next["tools"], json!(expected));
        assert_eq!(next["messages"][0], first["messages"][0]);
    }
    assert_eq!(memories.list_memories().unwrap().len(), 1);
}

#[tokio::test]
async fn 校园读取后模型仍提议学校写入只能澄清() {
    use crate::agenda_tools::{Actions, Task};
    let root = Root::new();
    let (mut ai, client) = model([
        ask("courses", &request(CampusTask::Schedule)),
        call(
            "propose_task",
            &json!({"task":"business", "operation":"loan_renew"}),
        ),
    ]);
    ai.bind_account(root.context().guard);
    let gate = Actions::new(String::new(), false, true);
    ai.with_actions(gate.clone())
        .with_campus(CampusTool::new(root.context(), || false, |_| true))
        .stream_temporary(&TemporaryConversation::default(), "查课表", |_| panic!())
        .await
        .unwrap();
    assert!(matches!(gate.proposal(), Some(Task::Clarify)));
    assert_eq!(client.requests().len(), 2);
    assert!(names(&body(&client, 0)).contains(&"propose_task"));
    assert_eq!(names(&body(&client, 1)), ["campus_agenda"]);
}

#[tokio::test]
async fn 校园读取后模型仍调用本机指南会停止且不触发本机操作() {
    use crate::RecordTool;
    let root = Root::new();
    let (mut ai, client) = model([
        ask("courses", &request(CampusTask::Schedule)),
        call("campus_guide", &json!({"command":"publicCampus"})),
    ]);
    ai.bind_account(root.context().guard);
    let mut record = RecordTool::new(root.context().guard, false, |_| async {
        panic!("未授权读取")
    });
    record.bind_guide(|_| async { panic!("未授权本机操作") });
    let result = ai
        .with_record(record)
        .with_campus(CampusTool::new(root.context(), || false, |_| true))
        .stream_temporary(&TemporaryConversation::default(), "查课表", |_| panic!())
        .await;
    assert_eq!(result, Err(AiError::Cancelled));
    assert_eq!(client.requests().len(), 2);
    assert!(!names(&body(&client, 1)).contains(&"campus_guide"));
}
