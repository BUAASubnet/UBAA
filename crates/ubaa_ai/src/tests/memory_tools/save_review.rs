use super::*;
use crate::{Activity, Phase};
use std::sync::{Arc, Mutex};

const PROMPT: &str = "请记住我选座偏好临窗。";

fn propose() -> Value {
    json!({"action":"remember","kind":"preference","topic":"提议侧标签",
        "text":"我选座偏好临窗","scope":"seating","directive":"记住"})
}

fn approved() -> Value {
    json!({"action":"remember","directive":"记住","topic":"选座",
        "text":"我选座偏好临窗","seating":true,"seat_name":"临窗"})
}

fn assistant(client: &SequencedHttpClient) -> Assistant {
    Assistant::with_http(
        "https://example.invalid",
        "demo",
        "demo".into(),
        client.clone(),
    )
    .unwrap()
}

#[tokio::test]
async fn 保存复核只用本人原话及单层工具且不要求填满无关字段() {
    let db = Local::new();
    db.add("运动", "合成对照内容");
    let client = SequencedHttpClient::new([audit_fields(&approved())]);
    let mut tool = MemoryTool::for_turn(db.turn(PROMPT), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&assistant(&client));
    let status = invoke(&tool, propose()).await;
    let requests = client.requests();
    assert_eq!(requests.len(), 1);
    let body: Value = serde_json::from_slice(&requests[0].body).unwrap();
    let messages = body["messages"].as_array().unwrap();
    assert_eq!(messages.len(), 2);
    assert_eq!(messages[1]["content"], PROMPT);
    for text in ["提议侧标签", "合成对照内容", "fill out every field"] {
        assert!(!body.to_string().contains(text));
    }
    let function = &body["tools"][0]["function"];
    assert_eq!(function["name"], "submit");
    let schema = &function["parameters"];
    assert_eq!(schema["additionalProperties"], false);
    let fields = schema["properties"].as_object().unwrap();
    assert!(fields.contains_key("seat_name") && fields.contains_key("start_minute"));
    assert!(!fields.contains_key("seat_preference") && !fields.contains_key("study_window"));
    assert!(status.contains("已记住"));
    assert_eq!(
        db.memories
            .seat_preference()
            .unwrap()
            .unwrap()
            .name
            .as_deref(),
        Some("临窗")
    );
}

#[tokio::test]
async fn 破损复核发送原生失败及未保存回执而非用户拒绝() {
    let db = Local::new();
    let id = db.history.create("service", "本地验证").unwrap();
    let mut broken = approved().to_string();
    broken.pop();
    let client = SequencedHttpClient::new([
        MockHttpResponse::success_typed(tool_sse(&propose()), "text/event-stream"),
        audit_arguments(&broken),
        MockHttpResponse::success_typed(answer_sse(), "text/event-stream"),
    ]);
    let events = Arc::new(Mutex::new(Vec::new()));
    let log = events.clone();
    let mut ai = assistant(&client);
    ai.bind_account(db.account.clone());
    ai.with_events(move |activity, phase| {
        if activity == Activity::Memory {
            log.lock().unwrap().push(phase);
        }
        true
    })
    .with_memory(db.turn(PROMPT), unexpected)
    .stream_with_history(&db.history, "service", &id, PROMPT, |_| true)
    .await
    .unwrap();
    assert!(db.memories.list_memories().unwrap().is_empty());
    let requests = client.requests();
    assert_eq!(requests.len(), 3);
    assert_eq!(
        *events.lock().unwrap(),
        [Phase::Started, Phase::Failed, Phase::Completed]
    );
    let next: Value = serde_json::from_slice(&requests[2].body).unwrap();
    let receipt = next["messages"]
        .as_array()
        .unwrap()
        .iter()
        .find(|m| m["role"] == "tool")
        .unwrap()["content"]
        .to_string();
    assert!(receipt.contains("未保存") && receipt.contains("个人记忆"));
    assert!(!receipt.contains("临窗") && !receipt.contains("拒绝"));
}

#[tokio::test]
async fn 无效复核不补字段不重试且只允许用户新一轮再发起() {
    for bad in [
        "{\"action\":\"remember\"",
        "{\"action\":\"remember\",\"start_minute\":420}",
        "{\"action\":\"remember\",\"extra\":true}",
    ] {
        let db = Local::new();
        let client = SequencedHttpClient::new([audit_arguments(bad), audit_fields(&approved())]);
        let checker = assistant(&client);
        let mut tool = MemoryTool::for_turn(db.turn(PROMPT), unexpected)
            .unwrap()
            .unwrap();
        tool.verify_with(&checker);
        for _ in 0..2 {
            assert!(invoke(&tool, propose()).await.contains("未保存"));
        }
        let mut inferred = propose();
        inferred["action"] = json!("suggest");
        assert!(invoke(&tool, inferred).await.contains("未保存"));
        assert_eq!(client.requests().len(), 1);
        assert!(db.memories.list_memories().unwrap().is_empty());
        let mut next = MemoryTool::for_turn(db.turn(PROMPT), unexpected)
            .unwrap()
            .unwrap();
        next.verify_with(&checker);
        assert!(invoke(&next, propose()).await.contains("已记住"));
        assert_eq!(db.memories.list_memories().unwrap().len(), 1);
    }
}

#[tokio::test]
async fn 核实为无委托时不报格式失败且不能靠本轮重复提议改判() {
    let db = Local::new();
    let client = SequencedHttpClient::new([
        audit_fields(&json!({"action":"none"})),
        audit_fields(&approved()),
    ]);
    let mut tool = MemoryTool::for_turn(db.turn(PROMPT), unexpected)
        .unwrap()
        .unwrap();
    tool.verify_with(&assistant(&client));
    for _ in 0..2 {
        assert!(invoke(&tool, propose()).await.contains("未执行"));
    }
    assert_eq!(client.requests().len(), 1);
    assert!(db.memories.list_memories().unwrap().is_empty());
}
