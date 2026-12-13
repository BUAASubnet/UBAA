use super::fixture::{ACCOUNT, Root, insert_personal, request};
use crate::campus::{Answer, CampusQuery, CampusTask, Coverage, ModelResult};
use crate::{Assistant, CampusTool};
use futures_util::StreamExt;
use rig_agent::{AgentBuilder, agent::MultiTurnStreamItem};
use rig_core::tool::Tool;
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use serde_json::{Value, json};
use std::sync::{Arc, Mutex};

pub(super) fn turn(delta: &Value, stop: &str) -> MockHttpResponse {
    let frame = json!({"id":"test", "object":"chat.completion.chunk", "created":1, "model":"demo",
        "choices":[{"index":0,"delta":delta,"finish_reason":stop}]});
    MockHttpResponse::success_typed(
        format!("data: {frame}\n\ndata: [DONE]\n\n"),
        "text/event-stream",
    )
}

pub(super) fn ask(id: &str, query: &CampusQuery) -> MockHttpResponse {
    turn(
        &json!({"role":"assistant", "tool_calls":[{"index":0,"id":id,"type":"function",
        "function":{"name":CampusTool::NAME,"arguments":json!(query).to_string()}}]}),
        "tool_calls",
    )
}

#[tokio::test]
async fn rig_stream_returns_only_relevant_timing_and_coverage_on_follow_up_turns() {
    let root = Root::new();
    let context = root.context();
    let id = insert_personal(&context.agenda, "2026-12-12T17:00:00+08:00");
    insert_personal(&context.agenda, "2026-12-13T01:00:00+08:00");
    let cards = Arc::new(Mutex::new(Vec::new()));
    let received = cards.clone();
    let tool = CampusTool::new(
        context,
        || false,
        move |card| {
            received.lock().unwrap().push(card);
            true
        },
    );
    let client = SequencedHttpClient::new([
        ask("personal", &request(CampusTask::Personal)),
        ask("exams", &request(CampusTask::Exams)),
        turn(
            &json!({"role":"assistant","content":"有一项安排，考试信息不全。"}),
            "stop",
        ),
    ]);
    let ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    let agent = AgentBuilder::new(ai.provider.chat(&ai.model))
        .tool(tool)
        .build();
    let mut stream = agent.prompt("当天的个人安排和考试？").max_turns(3).stream();
    let mut committed = 0;
    let mut final_text = None;
    while let Some(item) = stream.next().await {
        let event = item.unwrap();
        if matches!(event, MultiTurnStreamItem::ToolExecutionCommitted { .. }) {
            committed += 1;
        } else if let MultiTurnStreamItem::FinalResponse(response) = event {
            final_text = Some(response.output().clone());
        }
    }
    assert_eq!(committed, 2);
    assert_eq!(final_text.as_deref(), Some("有一项安排，考试信息不全。"));
    let cards = cards.lock().unwrap();
    assert_eq!(cards.len(), 2);
    assert_eq!(cards[0].result.ui.len(), 1);
    assert_eq!(cards[0].result.ui[0].title, "合成事项");
    assert_eq!(cards[1].request.task, CampusTask::Exams);
    let requests = client.requests();
    assert_eq!(requests.len(), 3);
    for (index, request) in requests.iter().enumerate() {
        let body: Value = serde_json::from_slice(&request.body).unwrap();
        assert_eq!(body["tools"][0]["function"]["name"], CampusTool::NAME);
        assert_eq!(
            body["tools"][0]["function"]["parameters"]["additionalProperties"],
            false
        );
        let wire = body.to_string();
        for private in [
            &id,
            ACCOUNT,
            "私人备注",
            "私人地点",
            "合成事项",
            "合成学期",
            "合成账号",
            "2026-12-13T01:00",
        ] {
            assert!(!wire.contains(private));
        }
        let tools: Vec<_> = body["messages"]
            .as_array()
            .unwrap()
            .iter()
            .filter(|m| m["role"] == "tool")
            .collect();
        assert_eq!(tools.len(), index);
        for (message, card) in tools.iter().zip(cards.iter()) {
            let result: Value = serde_json::from_str(message["content"].as_str().unwrap()).unwrap();
            assert_eq!(result, json!(card.result.model));
        }
    }
    assert!(matches!(&cards[0].result.model.answer, Answer::Items{ items } if items.len() == 1));
    assert!(
        matches!(&cards[1].result.model, ModelResult { sources, answer: Answer::Unknown } if sources[0].state == Coverage::Missing)
    );
}

#[tokio::test]
async fn dropping_rig_stream_at_dispatch_does_not_read_or_send_a_second_request() {
    let root = Root::new();
    let tool = CampusTool::new(
        root.context(),
        || panic!("不应执行查询"),
        |_| panic!("不应生成卡片"),
    );
    let client = SequencedHttpClient::new([ask("exams", &request(CampusTask::Exams))]);
    let ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    let agent = AgentBuilder::new(ai.provider.chat(&ai.model))
        .tool(tool)
        .build();
    let mut stream = agent.prompt("考试？").max_turns(2).stream();
    loop {
        if matches!(
            stream.next().await.unwrap().unwrap(),
            MultiTurnStreamItem::ToolExecutionStarted { .. }
        ) {
            drop(stream);
            break;
        }
    }
    assert_eq!(client.requests().len(), 1);
}

#[tokio::test]
async fn rig_can_answer_an_exam_location_question_from_cache_without_a_refresh() {
    let root = Root::new();
    super::fixture::cache_exam(&root.0, 0);
    let tool = CampusTool::new(
        root.context(),
        || false,
        |card| {
            assert_eq!(card.result.ui[0].location.as_deref(), Some("合成考场"));
            true
        },
    )
    .with_refresh(|_| async { panic!("不应刷新") });
    let mut query = request(CampusTask::Exams);
    query.include_locations = true;
    let client = SequencedHttpClient::new([
        ask("exams", &query),
        turn(
            &json!({"role":"assistant","content":"10 点在合成考场。"}),
            "stop",
        ),
    ]);
    let ai =
        Assistant::with_http("https://example.org", "demo", "demo".into(), client.clone()).unwrap();
    let agent = AgentBuilder::new(ai.provider.chat(&ai.model))
        .tool(tool)
        .build();
    let mut stream = agent.prompt("当天考试在哪儿？").max_turns(2).stream();
    let mut answer = None;
    while let Some(event) = stream.next().await {
        if let MultiTurnStreamItem::FinalResponse(response) = event.unwrap() {
            answer = Some(response.output().clone());
        }
    }
    assert_eq!(answer.as_deref(), Some("10 点在合成考场。"));
    let requests = client.requests();
    assert_eq!(requests.len(), 2);
    let body: Value = serde_json::from_slice(&requests[1].body).unwrap();
    let feedback = body["messages"].as_array().unwrap().last().unwrap();
    assert_eq!(feedback["role"], "tool");
    let result: Value = serde_json::from_str(feedback["content"].as_str().unwrap()).unwrap();
    assert_eq!(result["sources"][0]["state"], "complete");
    let item = &result["answer"]["items"][0];
    assert_eq!(item["location"], "合成考场");
    assert_eq!(item["timing"]["start"], "2026-12-12T10:00:00+08:00");
    assert!(item.get("title").is_none());
    for private in ["合成考试", "内部考试键", "座位号", "合成学期"] {
        assert!(!body.to_string().contains(private));
    }
}
