mod wire;

use crate::task::mock::{answer, calls, scripted, tool};
use crate::{AiError, task::*};
use chrono::NaiveDateTime;
use rig_http::test_utils::{MockHttpResponse, SequencedHttpClient};
use serde_json::{Value, json};

fn now() -> NaiveDateTime {
    "2026-12-13T08:00:00".parse().unwrap()
}

fn model(
    responses: impl IntoIterator<Item = MockHttpResponse>,
) -> (ModelTask, SequencedHttpClient) {
    let (ai, http) = scripted(responses);
    let limits = Limits {
        requests: 5,
        tools: 8,
    };
    (
        ModelTask::new(&ai, "查查个人安排", now(), limits).unwrap(),
        http,
    )
}

fn body(http: &SequencedHttpClient, index: usize) -> Value {
    serde_json::from_slice(&http.requests()[index].body).unwrap()
}

fn empty(id: u32) -> ReadReply {
    ReadReply {
        id,
        status: Coverage::Complete,
        rows: vec![],
    }
}

fn loans() -> Value {
    tool("loans", "query_loans", json!({}))
}

#[tokio::test]
async fn batch_pauses_once_and_correlates_out_of_order_replies_on_the_wire() {
    let exam = tool("exam", "query_calendar", json!({"kind":"exams"}));
    let (mut task, http) = model([calls([exam, loans()]), answer("借阅查询暂不支持。")]);
    let Decision::Read(batch) = task.next().await.unwrap() else {
        panic!()
    };
    assert_eq!(batch.len(), 2);
    assert_eq!(
        batch[0].query,
        ReadQuery::Calendar {
            kind: CalendarKind::Exams,
            date: None
        }
    );
    assert_eq!(batch[1].query, ReadQuery::Loans);
    let (a, b) = (batch[0].id, batch[1].id);
    assert_eq!(task.next().await, Err(TaskError::Waiting));
    for invalid in [
        vec![empty(a)],
        vec![empty(b), empty(b)],
        vec![empty(a), empty(999)],
    ] {
        assert_eq!(task.resume_reads(invalid), Err(TaskError::InvalidReply));
    }
    assert_eq!(http.requests().len(), 1);
    let first = body(&http, 0);
    assert_eq!(first["tools"].as_array().unwrap().len(), 5);
    assert!(!first["tools"].to_string().contains("allow_choice"));
    assert_ne!(first["tool_choice"], "required");
    assert!(first["messages"].to_string().contains("2026-12-13"));
    let restricted = ReadReply {
        status: Coverage::Unsupported,
        ..empty(b)
    };
    task.resume_reads(vec![restricted, empty(a)]).unwrap();
    assert!(task.resume_reads(vec![empty(a), empty(b)]).is_err());
    assert_eq!(
        task.next().await.unwrap(),
        Decision::Answer("借阅查询暂不支持。".into())
    );
    assert_eq!(task.next().await, Err(TaskError::Finished));
    assert_eq!(
        task.usage(),
        TaskUsage {
            requests: 2,
            tools: 2,
            input_tokens: Some(20),
            output_tokens: Some(14)
        }
    );
    let second = body(&http, 1);
    let replies: Vec<_> = second["messages"]
        .as_array()
        .unwrap()
        .iter()
        .filter(|m| m["role"] == "tool")
        .collect();
    assert_eq!(replies.len(), 2);
    assert_eq!(replies[0]["tool_call_id"], "exam");
    assert!(replies[0]["content"].to_string().contains("complete"));
    assert_eq!(replies[1]["tool_call_id"], "loans");
    assert!(replies[1]["content"].to_string().contains("unsupported"));
}

#[tokio::test]
async fn only_the_verified_target_can_be_used_for_a_follow_up() {
    let (ai, http) = scripted([
        calls([tool("s", "search_venues", json!({"date":"2026-12-13"}))]),
        calls([tool(
            "p",
            "propose_school_action",
            json!({"action":"reserve", "target":"v2"}),
        )]),
        calls([tool(
            "t",
            "propose_agenda",
            json!({"kind":"todo", "title":"整理资料", "source":"v2", "anchor":"start", "offset_minutes":-15}),
        )]),
    ]);
    let mut task = ModelTask::new(
        &ai,
        "查场地并办理，成功后建待办",
        now(),
        Limits {
            requests: 6,
            tools: 8,
        },
    )
    .unwrap();
    let Decision::Read(batch) = task.next().await.unwrap() else {
        panic!()
    };
    let start = now() + chrono::Duration::hours(6);
    let end = start + chrono::Duration::hours(2);
    task.resume_reads(vec![ReadReply {
        id: batch[0].id,
        status: Coverage::Complete,
        rows: vec![Row::Venue {
            reference: "v2".into(),
            levels: vec!["研讨室".into()],
            start,
            end,
            available: true,
            restriction: None,
        }],
    }])
    .unwrap();
    let Decision::Propose { id, proposal } = task.next().await.unwrap() else {
        panic!()
    };
    assert_eq!(
        proposal,
        Proposal::School {
            action: SchoolKind::Reserve,
            target: "v2".into()
        }
    );
    let actual = start + chrono::Duration::minutes(10);
    let receipt = |r: &str| VerifiedReceipt::Reserved {
        reference: r.into(),
        start: actual,
        end,
    };
    assert_eq!(
        task.resume_verified(id, receipt("v1")),
        Err(TaskError::InvalidReply)
    );
    assert_eq!(
        task.resume_verified(id + 1, receipt("v2")),
        Err(TaskError::InvalidReply)
    );
    task.resume_verified(id, receipt("v2")).unwrap();
    assert!(task.resume_verified(id, receipt("v2")).is_err());
    assert!(
        matches!(task.next().await, Ok(Decision::Propose { proposal:Proposal::Agenda{source:Some(r), ..}, .. }) if r=="v2")
    );
    assert_eq!(http.requests().len(), 3);
    let final_body = body(&http, 2);
    assert!(final_body["messages"].to_string().contains("14:10:00"));
    assert!(!final_body["tools"].to_string().contains("allow_choice"));
    assert!(!final_body.to_string().contains("order_id"));
}

#[tokio::test]
async fn bad_args_and_mixed_batches_return_recoverable_tool_errors_and_never_propose() {
    for bad in [
        tool("x", "query_calendar", json!({"kind":"busy"})),
        tool("x", "query_loans", json!({"user_id":"fake"})),
        tool("x", "propose_agenda", json!({"kind":"todo","title":"准备"})),
    ] {
        let (mut task, http) = model([calls([bad]), answer("参数已核对。")]);
        assert_eq!(
            task.next().await,
            Ok(Decision::Answer("参数已核对。".into()))
        );
        assert_eq!(http.requests().len(), 2);
        let msg = body(&http, 1)["messages"]
            .as_array()
            .unwrap()
            .last()
            .unwrap()["content"]
            .as_str()
            .unwrap()
            .to_owned();
        assert!(msg.contains("invalid_args"));
    }
    let (mut task, http) = model([
        calls([
            loans(),
            tool(
                "x",
                "propose_agenda",
                json!({"kind":"todo","title":"准备","anchor":"next_exam"}),
            ),
        ]),
        answer("请分开执行。"),
    ]);
    assert_eq!(
        task.next().await,
        Ok(Decision::Answer("请分开执行。".into()))
    );
    assert_eq!(http.requests().len(), 2);
    assert!(body(&http, 1).to_string().contains("invalid_batch"));
}

#[tokio::test]
async fn one_read_answers_two_identical_calls_even_when_the_provider_reuses_ids() {
    let (mut task, http) = model([calls([loans(), loans()]), answer("暂无借阅")]);
    let Decision::Read(batch) = task.next().await.unwrap() else {
        panic!()
    };
    assert_eq!(batch.len(), 1);
    task.resume_reads(vec![empty(batch[0].id)]).unwrap();
    assert!(matches!(task.next().await, Ok(Decision::Answer(_))));
    let request = body(&http, 1);
    let messages = request["messages"].as_array().unwrap();
    let calls = messages
        .iter()
        .find_map(|m| m["tool_calls"].as_array())
        .unwrap();
    let replies: Vec<_> = messages.iter().filter(|m| m["role"] == "tool").collect();
    assert_eq!(replies.len(), 2);
    assert_ne!(replies[0]["tool_call_id"], replies[1]["tool_call_id"]);
    for (call, reply) in calls.iter().zip(replies) {
        assert_eq!(call["id"], reply["tool_call_id"]);
    }
}

#[tokio::test]
async fn repeated_reads_reuse_cached_result_until_budget_is_reached() {
    let (mut task, http) = model([calls([loans()]), calls([loans()]), answer("目前没有借阅。")]);
    let Decision::Read(batch) = task.next().await.unwrap() else {
        panic!()
    };
    task.resume_reads(vec![empty(batch[0].id)]).unwrap();
    assert_eq!(
        task.next().await,
        Ok(Decision::Answer("目前没有借阅。".into()))
    );
    assert_eq!(http.requests().len(), 3);
    let cached_msg = body(&http, 2)["messages"]
        .as_array()
        .unwrap()
        .last()
        .unwrap()["content"]
        .as_str()
        .unwrap()
        .to_owned();
    assert!(cached_msg.contains("\"cached\":true"));
}

#[tokio::test]
async fn cancellation_and_private_facts_stop_before_the_next_request() {
    let (mut task, http) = model([calls([loans()])]);
    let Decision::Read(batch) = task.next().await.unwrap() else {
        panic!()
    };
    let mut reply = empty(batch[0].id);
    reply.rows.push(Row::Loan {
        reference: "b1".into(),
        title: "密码：不可外发".into(),
        due_date: None,
        can_renew_times: None,
    });
    assert_eq!(
        task.resume_reads(vec![reply]),
        Err(TaskError::Model(AiError::SensitiveInput))
    );
    task.cancel();
    assert!(task.resume_reads(vec![empty(batch[0].id)]).is_err());
    assert_eq!(task.next().await, Err(TaskError::Finished));
    assert_eq!(http.requests().len(), 1);
}

#[tokio::test]
async fn recovery_does_not_reset_the_request_or_tool_limit() {
    for limits in [
        Limits {
            requests: 2,
            tools: 8,
        },
        Limits {
            requests: 5,
            tools: 1,
        },
    ] {
        let (ai, http) = scripted([
            calls([loans()]),
            calls([tool("e", "query_calendar", json!({"kind":"exams"}))]),
        ]);
        let mut task = ModelTask::new(&ai, "查一下", now(), limits).unwrap();
        let Decision::Read(batch) = task.next().await.unwrap() else {
            panic!()
        };
        task.resume_reads(vec![empty(batch[0].id)]).unwrap();
        if limits.tools > 1 {
            let Decision::Read(last) = task.next().await.unwrap() else {
                panic!()
            };
            task.resume_reads(vec![empty(last[0].id)]).unwrap();
        }
        assert_eq!(task.next().await, Err(TaskError::Budget));
        assert_eq!(task.next().await, Err(TaskError::Finished));
        assert_eq!(http.requests().len(), 2);
        assert_eq!(task.usage().tools, 2);
    }
}

#[tokio::test]
async fn no_forged_target_or_unverified_dependency_reaches_policy() {
    for call in [
        tool(
            "x",
            "propose_school_action",
            json!({"action":"reserve", "target":"b1"}),
        ),
        tool(
            "x",
            "propose_school_action",
            json!({"action":"renew", "target":"b2"}),
        ),
        tool(
            "x",
            "propose_agenda",
            json!({"kind":"todo", "title":"复习", "source":"b1", "anchor":"due", "due_time":"20:00"}),
        ),
        tool(
            "x",
            "propose_school_action",
            json!({"action":"renew", "target":"b1", "agenda":"todo"}),
        ),
    ] {
        let (mut task, _) = model([calls([loans()]), calls([call]), answer("已核对。")]);
        let Decision::Read(batch) = task.next().await.unwrap() else {
            panic!()
        };
        let mut reply = empty(batch[0].id);
        reply.rows.push(Row::Loan {
            reference: "b1".into(),
            title: "资料".into(),
            due_date: None,
            can_renew_times: Some(1),
        });
        task.resume_reads(vec![reply]).unwrap();
        assert_eq!(task.next().await, Ok(Decision::Answer("已核对。".into())));
    }
}
