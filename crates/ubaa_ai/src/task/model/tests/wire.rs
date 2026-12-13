use super::{body, empty, loans, model, now};
use crate::{
    AiError, Assistant,
    provider::{Dialect, ProviderOptions, StreamMode},
    task::{
        Answer, Decision, Limits, ModelTask, ReadReply, Row, TaskError,
        mock::{answer, calls, scripted, tool},
    },
};
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use serde_json::{Value, json};

const LIMITS: Limits = Limits {
    requests: 4,
    tools: 8,
};

#[tokio::test]
async fn date_only_has_no_invented_time_and_prose_never_becomes_a_receipt() {
    let (mut task, http) = model([
        calls([tool("exam", "query_calendar", json!({"kind":"exams"}))]),
        answer("我已成功预约并创建了待办。"),
    ]);
    let Decision::Read(reads) = task.next().await.unwrap() else {
        panic!()
    };
    task.resume_reads(vec![ReadReply {
        rows: vec![Row::Calendar {
            name: "考试".into(),
            date: Some(now().date()),
            start: None,
            end: None,
            not_arranged: false,
        }],
        ..empty(reads[0].id)
    }])
    .unwrap();
    assert_eq!(task.next().await, Ok(Decision::Answer(Answer::Unverified)));
    let request = body(&http, 1);
    let message = request["messages"].as_array().unwrap().last().unwrap();
    let value: Value = serde_json::from_str(message["content"].as_str().unwrap()).unwrap();
    let exam = &value["rows"][0];
    assert_eq!(exam["date"], "2026-12-13");
    assert!(exam["start"].is_null() && exam["end"].is_null());
    assert_eq!(exam["not_arranged"], false);
    assert_eq!(task.next().await, Err(TaskError::Finished));
}

#[tokio::test]
async fn provider_configuration_applies_to_every_round_without_a_probe() {
    let response = MockHttpResponse::success(json!({
        "id":"t", "object":"chat.completion", "model":"demo", "created":1,
        "choices":[{"index":0,"finish_reason":"tool_calls","message":{
            "role":"assistant", "content":null, "reasoning_content":"合成推理", "tool_calls":[loans()]
        }}]
    }).to_string());
    let http = SequencedHttpClient::new([response, answer("只读")]);
    let options = ProviderOptions {
        dialect: Dialect::DeepSeek,
        stream: StreamMode::NonStreaming,
        tool_temperature: Some(0.3),
        max_output_tokens: Some(512),
        ..ProviderOptions::default()
    };
    let ai = Assistant::configured(
        "https://example.org/v1",
        "demo",
        "fixture-model-credential".into(),
        options,
        http.clone(),
    )
    .unwrap();
    let mut task = ModelTask::new(&ai, "我的借阅", now(), false, LIMITS).unwrap();
    let Decision::Read(reads) = task.next().await.unwrap() else {
        panic!()
    };
    task.resume_reads(vec![empty(reads[0].id)]).unwrap();
    assert_eq!(task.next().await, Ok(Decision::Answer(Answer::ReadOnly)));
    assert_eq!(task.usage().input_tokens, None);
    assert_eq!(task.usage().output_tokens, None);
    assert_eq!(http.requests().len(), 2);
    for round in 0..2 {
        let request = body(&http, round);
        assert!(request["messages"][0]["content"].is_string());
        assert_ne!(request["stream"], true);
        assert_ne!(request["tool_choice"], "required");
        assert_eq!(request["temperature"], 0.3);
        assert_eq!(request["max_tokens"], 512);
    }
    let request = body(&http, 1);
    let history = request["messages"].as_array().unwrap();
    let turn = history
        .iter()
        .find(|msg| msg["role"] == "assistant")
        .unwrap();
    assert_eq!(turn["reasoning_content"], "合成推理");
}

#[tokio::test]
async fn blocked_transmission_does_not_count_as_http_but_rate_limiting_does() {
    let (ai, http) = scripted([MockHttpResponse::error(
        429_u16.try_into().unwrap(),
        "合成错误",
    )]);
    let mut blocked =
        ModelTask::new(&ai, "fixture-model-credential", now(), false, LIMITS).unwrap();
    assert_eq!(
        blocked.next().await,
        Err(TaskError::Model(AiError::SensitiveInput))
    );
    assert_eq!(blocked.usage().requests, 0);
    assert_eq!(http.requests().len(), 0);
    let mut limited = ModelTask::new(&ai, "问候", now(), false, LIMITS).unwrap();
    assert_eq!(
        limited.next().await,
        Err(TaskError::Model(AiError::RateLimited))
    );
    assert_eq!(limited.next().await, Err(TaskError::Finished));
    assert_eq!(limited.usage().requests, 1);
    assert_eq!(http.requests().len(), 1);
}

#[tokio::test]
async fn a_declaration_cannot_conflict_with_its_batch_or_expand_after_reading() {
    let first = tool(
        "x",
        "query_loans",
        json!({"independent":true,"school":"renew"}),
    );
    let extra = tool(
        "y",
        "query_calendar",
        json!({"independent":true,"kind":"exams","agenda":"event"}),
    );
    let (ai, _) = scripted([calls([first.clone(), extra.clone()])]);
    let mut task = ModelTask::new(&ai, "查一下", now(), true, LIMITS).unwrap();
    assert_eq!(task.next().await, Err(TaskError::InvalidCall));
    assert_eq!(task.declaration(), None);
    let (ai, _) = scripted([calls([first]), calls([extra])]);
    let mut task = ModelTask::new(&ai, "查一下", now(), true, LIMITS).unwrap();
    let Decision::Read(reads) = task.next().await.unwrap() else {
        panic!()
    };
    task.resume_reads(vec![empty(reads[0].id)]).unwrap();
    assert_eq!(task.next().await, Err(TaskError::InvalidCall));
    assert_eq!(task.declaration().unwrap().agenda, None);
}
