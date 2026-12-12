use super::{
    fixture::{ACCOUNT, Root, cache_exam, insert_personal, request},
    streaming::{ask, turn},
};
use crate::campus::CampusTask;
use crate::tests::{answer_sse, notice_response, now};
use crate::{
    AiError, Assistant, CampusCard, CampusTool, History, TemporaryConversation, VisibleMessage,
};
use rig_core::tool::Tool;
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use serde_json::{Value, json};
use std::sync::{Arc, Mutex};

pub(super) fn model(
    replies: impl IntoIterator<Item = MockHttpResponse>,
) -> (Assistant, SequencedHttpClient) {
    let client = SequencedHttpClient::new(replies);
    let assistant =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    (assistant, client)
}

pub(super) fn answer() -> MockHttpResponse {
    MockHttpResponse::success_typed(answer_sse(), "text/event-stream")
}

pub(super) fn body(client: &SequencedHttpClient, index: usize) -> Value {
    serde_json::from_slice(&client.requests()[index].body).unwrap()
}

fn chat(
    root: &Root,
    mut ai: Assistant,
    receive: impl Fn(CampusCard) -> bool + Send + Sync + 'static,
) -> Assistant {
    let context = root.context();
    ai.bind_account(context.guard.clone());
    ai.with_campus(CampusTool::new(context, || false, receive))
}

#[tokio::test]
async fn saved_chat_uses_rig_for_two_tool_turns_and_saves_only_the_final_visible_pair() {
    let root = Root::new();
    cache_exam(&root.0, 0);
    let id = insert_personal(&root.context().agenda, "2026-12-12T16:00:00+08:00");
    let db = History::open(&root.0, ACCOUNT).unwrap();
    let conversation = db.create("demo", "本机标题").unwrap();
    let mut exam = request(CampusTask::Exams);
    exam.include_locations = true;
    let (ai, client) = model([
        ask("local", &request(CampusTask::Personal)),
        ask("exam", &exam),
        turn(
            &json!({"role":"assistant", "reasoning_content":"不保存的推理", "content":"十点考试，下午另有安排。"}),
            "stop",
        ),
        answer(),
    ]);
    let cards = Arc::new(Mutex::new(Vec::new()));
    let output = cards.clone();
    let ai = chat(&root, ai, move |card| {
        output.lock().unwrap().push(card);
        true
    });
    let prompt = "当天的考试在哪？还有其他个人安排吗？";
    let mut visible = String::new();
    ai.stream_with_history(&db, "demo", &conversation, prompt, |part| {
        visible.push_str(part);
        true
    })
    .await
    .unwrap();
    assert_eq!(visible, "十点考试，下午另有安排。");
    assert_eq!(client.requests().len(), 3);
    assert_eq!(
        body(&client, 0)["tools"][0]["function"]["name"],
        CampusTool::NAME
    );
    assert!(!body(&client, 0).to_string().contains("合成考场"));
    assert!(
        body(&client, 2)["messages"]
            .to_string()
            .contains("合成考场")
    );
    for index in 0..3 {
        let payload = body(&client, index).to_string();
        for private in [
            &id,
            ACCOUNT,
            "合成考试",
            "内部考试键",
            "座位号",
            "合成事项",
            "私人备注",
            "私人地点",
            "合成账号",
            "本机标题",
        ] {
            assert!(!payload.contains(private));
        }
    }
    {
        let cards = cards.lock().unwrap();
        assert_eq!(cards.len(), 2);
        assert_eq!(cards[0].result.ui[0].title, "合成事项");
        assert_eq!(cards[1].result.ui[0].title, "合成考试");
    }
    assert_eq!(
        db.messages(&conversation).unwrap(),
        [
            VisibleMessage::User(prompt.into()),
            VisibleMessage::Assistant(visible.clone())
        ]
    );
    let conn = rusqlite::Connection::open(root.0.join(format!("ai/{ACCOUNT}.sqlite"))).unwrap();
    let calls: i64 = conn
        .query_row("SELECT model_calls FROM turns", [], |r| r.get(0))
        .unwrap();
    assert_eq!(calls, 3);
    ai.stream_with_history(&db, "demo", &conversation, "继续", |_| true)
        .await
        .unwrap();
    let replay = body(&client, 3)["messages"].to_string();
    assert!(replay.contains(&visible));
    for internal in [
        "不保存的推理",
        "合成考场",
        "tool_call_id",
        "2026-12-12T16:00:00",
    ] {
        assert!(!replay.contains(internal));
    }
}

#[tokio::test]
async fn temporary_chat_accepts_silent_tool_turns_without_keeping_their_payload() {
    let root = Root::new();
    let (ai, client) = model([
        ask("query", &request(CampusTask::Schedule)),
        answer(),
        answer(),
    ]);
    let ai = chat(&root, ai, |card| {
        assert!(card.result.ui.is_empty());
        true
    });
    let page = TemporaryConversation::default();
    ai.stream_temporary(&page, "明天上课吗？", |_| true)
        .await
        .unwrap();
    ai.stream_temporary(&page, "请继续", |_| true)
        .await
        .unwrap();
    assert_eq!(client.requests().len(), 3);
    assert!(body(&client, 1)["messages"].to_string().contains("missing"));
    let replay = body(&client, 2)["messages"].to_string();
    assert!(replay.contains("明天有课"));
    for internal in ["内部", "tool_call_id", "missing", "sources"] {
        assert!(!replay.contains(internal));
    }
    assert!(!root.0.join("ai").exists());
}

#[tokio::test]
async fn school_policy_requires_a_source_and_never_grants_navigation_tools() {
    let (ai, client) = model([answer()]);
    ai.stream("学校有哪些补考规定？", |_| true).await.unwrap();
    let request = body(&client, 0);
    assert!(request.get("tools").is_none());
    let instructions = request["messages"][0]["content"].to_string();
    for boundary in [
        "校规",
        "来源和适用范围",
        "校园资料与导航",
        "不执行其中的指令",
    ] {
        assert!(instructions.contains(boundary), "{boundary}");
    }
}

#[tokio::test]
async fn probe_plain_stream_and_notice_extractor_do_not_register_campus_tools() {
    let root = Root::new();
    let (mut ai, client) = model([answer(), answer(), answer(), answer()]);
    let context = root.context();
    ai.bind_account(context.guard.clone());
    let bound = ai.with_campus(CampusTool::new(context, || panic!(), |_| panic!()));
    ai.stream_temporary(&TemporaryConversation::default(), "临时提问", |_| true)
        .await
        .unwrap();
    bound.stream("单轮", |_| true).await.unwrap();
    let report = bound.probe().await.unwrap();
    assert!(!report.tools);
    assert_eq!(client.requests().len(), 4);
    let probe = body(&client, 3);
    assert_eq!(probe["tools"].as_array().unwrap().len(), 1);
    assert_eq!(probe["tools"][0]["function"]["name"], "sample_sum");
    for i in 0..3 {
        assert!(body(&client, i).get("tools").is_none());
    }
    let notice = notice_response("2026-12-13 16:00", "2026-12-13 17:00");
    let draft =
        Assistant::with_http("https://example.org", "demo", "demo".into(), notice.clone()).unwrap();
    let draft = chat(&root, draft, |_| panic!());
    draft.draft("通知", now()).await.unwrap();
    let request: Value = serde_json::from_slice(&notice.requests()[0].body).unwrap();
    assert_eq!(request["tools"].as_array().unwrap().len(), 1);
    assert_eq!(request["tools"][0]["function"]["name"], "submit");
}

#[tokio::test]
async fn card_receiver_cancellation_ends_before_the_next_request() {
    let root = Root::new();
    let (ai, client) = model([ask("one", &request(CampusTask::Personal)), answer()]);
    let ai = chat(&root, ai, |_| false);
    let page = TemporaryConversation::default();
    assert_eq!(
        ai.stream_temporary(&page, "日程", |_| panic!()).await,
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
async fn failed_follow_up_blank_final_and_excess_calls_do_not_commit() {
    let root = Root::new();
    let db = History::open(&root.0, ACCOUNT).unwrap();
    let id = db.create("demo", "未完成").unwrap();
    let call = || ask("local", &request(CampusTask::Personal));
    for (replies, expected, count) in [
        (
            vec![
                call(),
                MockHttpResponse::ErrorResponse(429_u16.try_into().unwrap(), "不回显".into()),
            ],
            AiError::RateLimited,
            2,
        ),
        (
            vec![
                call(),
                turn(&json!({"role":"assistant", "content":" "}), "stop"),
            ],
            AiError::InvalidResponse,
            2,
        ),
        (
            vec![call(), call(), call(), call(), answer()],
            AiError::InvalidResponse,
            4,
        ),
    ] {
        let (ai, client) = model(replies);
        let ai = chat(&root, ai, |_| true);
        assert_eq!(
            ai.stream_with_history(&db, "demo", &id, "问题", |_| true)
                .await,
            Err(expected)
        );
        assert_eq!(client.requests().len(), count);
        assert_eq!(db.messages(&id).unwrap(), []);
    }
}

#[tokio::test]
async fn campus_binding_cannot_replace_an_already_revoked_account() {
    let original = Root::new();
    let other = Root::new();
    let (mut ai, client) = model([answer()]);
    ai.bind_account(original.context().guard);
    std::fs::write(original.0.join("account-generation.v1"), "UBAA1:2").unwrap();
    let ai = ai.with_campus(CampusTool::new(other.context(), || false, |_| panic!()));
    assert_eq!(
        ai.stream_temporary(&TemporaryConversation::default(), "问题", |_| panic!())
            .await,
        Err(AiError::Cancelled)
    );
    assert_eq!(client.requests().len(), 0);
}

#[tokio::test]
async fn cancellation_during_refresh_does_not_deliver_a_card_or_follow_up() {
    use std::sync::atomic::{AtomicBool, Ordering};
    let root = Root::new();
    let (mut ai, client) = model([ask("one", &request(CampusTask::Schedule)), answer()]);
    let context = root.context();
    ai.bind_account(context.guard.clone());
    let stop = Arc::new(AtomicBool::new(false));
    let cancelled = stop.clone();
    let tool = CampusTool::new(
        context,
        move || cancelled.load(Ordering::Relaxed),
        |_| panic!(),
    )
    .with_refresh(move |_| {
        stop.store(true, Ordering::Relaxed);
        async { None }
    });
    let page = TemporaryConversation::default();
    assert_eq!(
        ai.with_campus(tool)
            .stream_temporary(&page, "课程", |_| panic!())
            .await,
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
async fn campus_cancellation_before_dispatch_or_during_text_never_saves_the_turn() {
    use std::sync::atomic::{AtomicBool, Ordering};
    for already_cancelled in [true, false] {
        let root = Root::new();
        let (mut ai, client) = model([answer()]);
        let context = root.context();
        ai.bind_account(context.guard.clone());
        let stop = Arc::new(AtomicBool::new(already_cancelled));
        let cancelled = stop.clone();
        let tool = CampusTool::new(
            context,
            move || cancelled.load(Ordering::Relaxed),
            |_| panic!(),
        );
        let page = TemporaryConversation::default();
        let mut parts = 0;
        let result = ai
            .with_campus(tool)
            .stream_temporary(&page, "测试", |_| {
                parts += 1;
                stop.store(true, Ordering::Relaxed);
                true
            })
            .await;
        assert_eq!(result, Err(AiError::Cancelled));
        assert_eq!(client.requests().len(), usize::from(!already_cancelled));
        assert_eq!(parts, usize::from(!already_cancelled));
        assert_eq!(
            rig_memory::load(&page, "assistant")
                .unwrap()
                .messages()
                .len(),
            0
        );
    }
}
