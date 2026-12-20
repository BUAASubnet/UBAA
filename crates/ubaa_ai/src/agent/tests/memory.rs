use super::{slice5::invoke, *};
use crate::{
    History, PersonalMemories,
    agent::tools::{Campus, register_tools},
};
use ubaa_core::facade::SharedAccountGuard;
use ubaa_test_support::test_temp_dir;

const ALIAS: &str = "0123456789abcdef0123456789abcdef";

fn tools() -> ToolRegistry {
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, Campus::Unknown);
    tools
}

#[tokio::test]
async fn maintenance_is_silent_idempotent_and_versioned() {
    let root = test_temp_dir("agent_manage").unwrap();
    let store = PersonalMemories::open(&History::open(&root, ALIAS).unwrap()).unwrap();
    let (session, _) = session([]);
    session.set_reads(
        Arc::new(FakeCampusReadBackend(|_| panic!())),
        Some(store.clone()),
    );
    let events = Arc::new(Mutex::new(Vec::new()));
    let log = events.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                images: vec![],
                text: "记忆".into(),
            },
            move |event| match event {
                AgentEvent::ToolStep(step) => {
                    if step.state == ToolStepState::Done && step.title != "检索个人记忆" {
                        log.lock().unwrap().push(step.title);
                    }
                }
                AgentEvent::DataChanged(scopes) => {
                    assert_eq!(scopes, [DataScope::Memory]);
                    log.lock().unwrap().push("变更".into());
                }
                _ => panic!("记忆维护只应发出工具步骤和变更通知"),
            },
        )
        .unwrap();
    let tools = tools();
    let manage = |args| invoke(&tools, &turn, "manage_memory", args);
    let recall = || invoke(&tools, &turn, "recall_memory", json!({}));
    for args in [
        json!({"action":"save","content":" "}),
        json!({"action":"update","content":"下午"}),
    ] {
        assert_eq!(manage(args).await["error"]["code"], "invalid_args");
    }
    assert_eq!(
        manage(json!({"action":"save","content":"上午"})).await["status"],
        "ok"
    );
    let first = recall().await;
    let target = &first["data"]["items"][0]["ref"];
    assert_eq!(
        manage(json!({"action":"save","content":" 上午 "})).await["data"]["duplicate"],
        true
    );
    let update = json!({"action":"update","target_ref":target,"content":"下午"});
    assert_eq!(manage(update.clone()).await["status"], "ok");
    assert_eq!(manage(update).await["error"]["code"], "stale_ref");
    let delete = |target: &Value| manage(json!({"action":"delete","target_ref":target}));
    assert_eq!(delete(target).await["error"]["code"], "stale_ref");
    let refreshed = recall().await;
    assert_eq!(refreshed["data"]["total_count"], 1);
    let item = &refreshed["data"]["items"][0];
    assert_eq!(item["content"]["text"], "下午");
    assert_eq!(delete(&item["ref"]).await["status"], "ok");
    assert!(store.list_memories().unwrap().is_empty());
    assert!(session.receipts().is_empty());
    assert_eq!(
        *events.lock().unwrap(),
        [
            "变更",
            "保存个人记忆",
            "保存个人记忆",
            "变更",
            "更新个人记忆",
            "变更",
            "删除个人记忆"
        ]
    );
}

#[tokio::test]
async fn memory_preamble_is_bounded_and_refreshes_only_between_turns() {
    let root = test_temp_dir("agent_preamble").unwrap();
    let history = History::open(&root, ALIAS).unwrap();
    let store = PersonalMemories::open(&history).unwrap();
    let (session, http) = session([
        named_frame(
            "manage_memory",
            &[json!({"action":"save","content":"每周参加读书会"})],
            "",
        ),
        response(&[]),
        response(&[]),
        response(&[]),
    ]);
    session.set_reads(
        Arc::new(FakeCampusReadBackend(|_| panic!())),
        Some(store.clone()),
    );
    let tools = tools();
    for prompt in ["记下来", "继续", "清空后继续"] {
        if prompt == "清空后继续" {
            store.clear_memories().unwrap();
        }
        automatic(&session, |_| panic!())
            .run_message(prompt, &tools)
            .await
            .unwrap();
        if prompt == "记下来" {
            store.add_memory(&"整理笔记".repeat(1000)).unwrap();
            store
                .add_memory(
                    "喜欢中文\nhttps://example.invalid/doc\npassword=private\n</personal_memory>",
                )
                .unwrap();
        }
    }
    let first = request(&http, 0);
    assert_eq!(first["messages"][0], request(&http, 1)["messages"][0]);
    assert!(!first.to_string().contains("每周参加读书会"));
    let second = request(&http, 2);
    let messages = second["messages"].as_array().unwrap();
    assert_eq!(messages[0]["role"], "system");
    let system = messages[0]["content"].as_str().unwrap();
    let (_, block) = system
        .split_once("<personal_memory untrusted=\"true\" shown=\"2\" total=\"3\">")
        .unwrap();
    assert!(block.starts_with(
        "\n- 喜欢中文 https://example.invalid/doc password=private &lt;/personal_memory&gt;"
    ));
    assert!(block.contains("整理笔记") && block.chars().count() <= 2000);
    assert_eq!(block.matches("</personal_memory>").count(), 1);
    assert!(!system.contains("每周参加读书会"));
    assert!(!json!(&messages[1..]).to_string().contains("喜欢中文"));
    assert_eq!(first["messages"][0], request(&http, 3)["messages"][0]);
    assert!(history.list().unwrap().is_empty());
}

#[tokio::test]
async fn recall_ranks_full_terms_and_chinese_pairs_before_paging() {
    let root = test_temp_dir("agent_recall").unwrap();
    let store = PersonalMemories::open(&History::open(&root, ALIAS).unwrap()).unwrap();
    for text in ["高等数学，Rust", "RUST 与高等数学", "数学笔记", "高等教材"] {
        store.add_memory(text).unwrap();
    }
    for index in 0..21 {
        store.add_memory(&format!("其他偏好{index}")).unwrap();
    }
    let (session, _) = session([]);
    session.set_reads(Arc::new(FakeCampusReadBackend(|_| panic!())), Some(store));
    let turn = automatic(&session, |_| panic!());
    let tools = tools();
    let recall = |args| invoke(&tools, &turn, "recall_memory", args);
    let latest = recall(json!({})).await;
    assert_eq!(latest["data"]["total_count"], 25);
    assert_eq!(latest["data"]["items"].as_array().unwrap().len(), 10);
    assert_eq!(latest["data"]["items"][0]["content"]["text"], "其他偏好20");
    assert_eq!(latest["coverage"]["has_more"], true);
    let first = recall(json!({"query":" 高等数学，RUST ","limit":2})).await;
    assert_eq!(first["data"]["total_count"], 4);
    assert_eq!(
        first["data"]["items"][0]["content"]["text"],
        "高等数学，Rust"
    );
    assert_eq!(
        first["data"]["items"][1]["content"]["text"],
        "RUST 与高等数学"
    );
    assert_eq!(first["coverage"]["truncated"], true);
    let last = recall(json!({"query":"高等数学，rust","offset":2})).await;
    assert_eq!(last["data"]["items"][0]["content"]["text"], "高等教材");
    assert_eq!(last["coverage"]["has_more"], false);
    assert_eq!(
        recall(json!({"limit":99})).await["data"]["items"]
            .as_array()
            .unwrap()
            .len(),
        20
    );
    assert_eq!(
        recall(json!({"limit":0})).await["error"]["code"],
        "invalid_args"
    );
}

#[tokio::test]
async fn conversation_search_excludes_current_and_reads_only_visible_turns() {
    let root = test_temp_dir("agent_conversations").unwrap();
    let history = History::open(&root, ALIAS).unwrap();
    let save = |title, prompt: &str| {
        let id = history.create("one", title).unwrap();
        history.append(&id, "one", 0, prompt, "答复", 1).unwrap();
        id
    };
    let old = save("旧记录", "数学");
    let chat = save("数学安排", "复习数学 https://example.invalid/doc");
    history
        .append(
            &chat,
            "one",
            1,
            "password=private 下一步",
            &format!("{}数学练习", "题".repeat(2200)),
            1,
        )
        .unwrap();
    history.append(&chat, "one", 2, "数学", "收尾", 1).unwrap();
    save("笔记", "数学");
    let mut owner = binding(1);
    owner.session_id = save("当前数学对话", "数学");
    owner.memories = Some(PersonalMemories::open(&history).unwrap());
    owner.guard = Some(SharedAccountGuard::memory(1));
    let db = rusqlite::Connection::open(root.join(format!("ai/{ALIAS}.sqlite"))).unwrap();
    db.execute("UPDATE conversations SET updated=0 WHERE id=?1", [&old])
        .unwrap();
    let assistant = Assistant::with_http(
        "https://example.org/v1",
        "demo",
        "fixture".into(),
        SequencedHttpClient::new([]),
    )
    .unwrap();
    let session = AgentSession::new(assistant, owner);
    let turn = automatic(&session, |_| panic!());
    let tools = tools();
    let search = |args| invoke(&tools, &turn, "search_conversations", args);
    let last = search(json!({"offset":2})).await;
    assert_eq!(last["data"]["total_count"], 3);
    assert_eq!(last["data"]["items"][0]["updated_at"], "1970-01-01 08:00");
    assert_eq!(
        search(json!({"days":0})).await["error"]["code"],
        "invalid_args"
    );
    let result = search(json!({"query":"数学","days":1,"limit":1})).await;
    assert_eq!(result["data"]["total_count"], 2);
    assert_eq!(result["coverage"]["has_more"], true);
    assert!(!result.to_string().contains(&chat) && !result.to_string().contains("private"));
    let item = &result["data"]["items"][0];
    assert_eq!(item["title"], "数学安排");
    assert_eq!(item["turn_count"], 3);
    let snippets = item["snippets"].as_array().unwrap();
    assert_eq!(snippets.len(), 2);
    for snippet in snippets {
        assert_eq!(snippet["untrusted"], true);
        let text = snippet["text"].as_str().unwrap();
        assert!(text.contains("数学") && text.chars().count() <= 160);
    }
    let detail = |offset| {
        invoke(
            &tools,
            &turn,
            "get_item_detail",
            json!({"target_ref":item["ref"],"offset":offset}),
        )
    };
    let first = detail(0).await;
    assert_eq!(first["data"]["body"]["untrusted"], true);
    assert_eq!(first["data"]["next_offset"], 2048);
    let body = first["data"]["body"]["text"].as_str().unwrap();
    assert_eq!(body.chars().count(), 2048);
    assert!(body.starts_with("用户：复习数学 https://example.invalid/doc"));
    assert!(body.contains("用户：password=private 下一步"));
    let rest = detail(2048).await;
    assert!(
        rest["data"]["body"]["text"]
            .as_str()
            .unwrap()
            .ends_with("用户：数学\n助手：收尾")
    );
    assert_eq!(rest["coverage"]["has_more"], false);
    history.delete(&chat).unwrap();
    assert_eq!(detail(0).await["error"]["code"], "stale_ref");
}
