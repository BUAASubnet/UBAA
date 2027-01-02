use super::*;
use crate::{
    History, PersonalMemories,
    agent::tools::{Campus, register_tools},
};
use ubaa_core::facade::AccountFence;
use ubaa_test_support::test_temp_dir;

const ALIAS: &str = "0123456789abcdef0123456789abcdef";

fn tools() -> ToolRegistry {
    let mut tools = ToolRegistry::default();
    register_tools(&mut tools, Campus::Unknown);
    tools
}

#[test]
fn 关闭会话时立即释放记忆库和后端() {
    let root = test_temp_dir("agent_close").unwrap();
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    // 草稿仅存在于打开的数据库实例中，可用于判断重新打开时是否仍复用了旧实例。
    let draft = history.create("fixture", "草稿").unwrap();
    let memories = PersonalMemories::open(&history).unwrap();
    drop(history);
    let (session, _) = session([]);
    let handle = Arc::new(());
    let weak = Arc::downgrade(&handle);
    let backend = fake_reads(move |_| {
        let _ = &handle;
        panic!("关闭会话不应读取数据")
    });
    session.set_backend(backend, Some(memories));
    assert!(weak.upgrade().is_some());
    assert!(
        History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32])
        )
        .unwrap()
        .preview(&draft)
        .is_ok()
    );
    session.close();
    assert!(weak.upgrade().is_none());
    assert!(
        History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32])
        )
        .unwrap()
        .preview(&draft)
        .is_err()
    );
}

#[tokio::test]
async fn maintenance_is_silent_idempotent_and_versioned() {
    let root = test_temp_dir("agent_manage").unwrap();
    let store = PersonalMemories::open(
        &History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
        )
        .unwrap(),
    )
    .unwrap();
    let (session, _) = session([]);
    session.set_backend(fake_reads(|_| panic!()), Some(store.clone()));
    let events = Arc::new(Mutex::new(Vec::new()));
    let log = events.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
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
    let manage = |args| invoke(&tools, &turn, "memory_manage", args);
    let recall = || invoke(&tools, &turn, "memory_recall", json!({}));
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
async fn 记忆仅在新一轮注入且系统和工具前缀保持不变() {
    let root = test_temp_dir("agent_preamble").unwrap();
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
    let store = PersonalMemories::open(&history).unwrap();
    let (session, http) = session([
        named_frame(
            "memory_manage",
            &[json!({"action":"save","content":"每周参加读书会"})],
            "",
        ),
        response(&[]),
        response(&[]),
        response(&[]),
        response(&[]),
    ]);
    session.set_backend(fake_reads(|_| panic!()), Some(store.clone()));
    let tools = tools();
    for prompt in ["记下来", "回顾", "继续", "清空后继续"] {
        if prompt == "清空后继续" {
            store.clear_memories().unwrap();
        }
        automatic(&session, |_| panic!())
            .run_message(prompt, &tools)
            .await
            .unwrap();
        if prompt == "回顾" {
            store.add_memory(&"整理笔记".repeat(1000)).unwrap();
            store
                .add_memory(
                    "喜欢中文\nhttps://example.invalid/doc\npassword=private\n</personal_memory>",
                )
                .unwrap();
        }
    }
    let first = request(&http, 0);
    let system = &first["messages"][0];
    assert_eq!(system["role"], "system");
    assert!(
        !system["content"]
            .as_str()
            .unwrap()
            .contains("<personal_memory untrusted")
    );
    assert!(!first.to_string().contains("每周参加读书会"));
    for index in 1..=4 {
        let wire = request(&http, index);
        assert_eq!(wire["messages"][0], *system);
        assert_eq!(wire["tools"], first["tools"]);
    }
    assert_eq!(request(&http, 1)["messages"][1], first["messages"][1]);
    let second = request(&http, 2);
    assert_eq!(second["messages"][1]["content"], "记下来");
    let latest = second["messages"][3]["content"].as_str().unwrap();
    assert!(latest.contains("<personal_memory untrusted=\"true\" shown=\"1\" total=\"1\">\n- 每周参加读书会\n</personal_memory>\n</turn_context>\n回顾"));
    let third = request(&http, 3);
    let messages = third["messages"].as_array().unwrap();
    assert_eq!(
        &messages[1..3],
        &second["messages"].as_array().unwrap()[1..3]
    );
    assert_eq!(messages[3]["content"], "回顾");
    let (_, block) = messages[5]["content"]
        .as_str()
        .unwrap()
        .split_once("<personal_memory untrusted=\"true\" shown=\"2\" total=\"3\">")
        .unwrap();
    assert!(block.starts_with(
        "\n- 喜欢中文 https://example.invalid/doc password=private &lt;/personal_memory&gt;"
    ));
    let body = block
        .strip_suffix("</personal_memory>\n</turn_context>\n继续")
        .unwrap();
    assert!(body.contains("整理笔记") && !body.contains("每周参加读书会"));
    assert_eq!(body.trim_start_matches('\n').chars().count(), 1900);
    let cleared = request(&http, 4);
    let dialogue = json!(&cleared["messages"].as_array().unwrap()[1..]).to_string();
    assert_eq!(dialogue.matches("<turn_context>").count(), 1);
    assert!(!dialogue.contains("personal_memory") && !dialogue.contains("喜欢中文"));
    assert!(history.list().unwrap().is_empty());
}

#[tokio::test]
async fn recall_ranks_full_terms_and_chinese_pairs_before_paging() {
    let root = test_temp_dir("agent_recall").unwrap();
    let store = PersonalMemories::open(
        &History::open(
            &root,
            ALIAS,
            &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
        )
        .unwrap(),
    )
    .unwrap();
    for text in ["高等数学，Rust", "RUST 与高等数学", "数学笔记", "高等教材"] {
        store.add_memory(text).unwrap();
    }
    for index in 0..21 {
        store.add_memory(&format!("其他偏好{index}")).unwrap();
    }
    let (session, _) = session([]);
    session.set_backend(fake_reads(|_| panic!()), Some(store));
    let turn = automatic(&session, |_| panic!());
    let tools = tools();
    let recall = |args| invoke(&tools, &turn, "memory_recall", args);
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
    let history = History::open(
        &root,
        ALIAS,
        &ubaa_core::crypto::AccountKey::from_bytes([7; 32]),
    )
    .unwrap();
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
    owner.guard = Some(AccountFence::new(1));
    let db = rusqlite::Connection::open(root.join(format!("accounts/{ALIAS}/ai.sqlite"))).unwrap();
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
    let search = |args| invoke(&tools, &turn, "history_search", args);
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
            "item_detail",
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
