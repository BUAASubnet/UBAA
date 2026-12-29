use super::*;

#[tokio::test]
async fn context_overflow_retries_once_with_only_the_oldest_exchange_evicted() {
    let overflow = || {
        MockHttpResponse::error(
            400_u16.try_into().unwrap(),
            r#"{"error":{"code":"context_length_exceeded","message":"maximum context length exceeded"}}"#,
        )
    };
    for fails_again in [false, true] {
        let (session, http) = session([
            response(&[]),
            response(&[]),
            overflow(),
            if fails_again {
                overflow()
            } else {
                response(&[])
            },
        ]);
        let registry = ToolRegistry::default();
        for prompt in ["最早问题", "最近问题"] {
            automatic(&session, |_| panic!())
                .run_message(prompt, &registry)
                .await
                .unwrap();
        }
        let result = automatic(&session, |_| panic!())
            .run_message("当前问题", &registry)
            .await;
        if fails_again {
            assert_eq!(result, Err(AiError::ContextLimit));
        } else {
            assert_eq!(result.unwrap().requests, 2);
        }
        assert_eq!(http.requests().len(), 4);
        let original = request(&http, 2);
        let retry = request(&http, 3);
        assert_eq!(original["messages"][1]["content"], "最早问题");
        assert_eq!(retry["messages"][1]["content"], "最近问题");
        assert_eq!(
            &retry["messages"].as_array().unwrap()[1..],
            &original["messages"].as_array().unwrap()[3..]
        );
    }
}

#[tokio::test]
async fn graduate_scope_controls_prompt_and_tool_availability() {
    use crate::agent::tools::{Academic, Campus, register_scoped};
    let http = SequencedHttpClient::new([response(&[])]);
    let assistant = Assistant::with_http(
        "https://example.org/v1",
        "demo",
        "fixture-model-credential".into(),
        http.clone(),
    )
    .unwrap();
    let mut account = binding(1);
    account.campus = Campus::Hangzhou;
    account.academic = Academic::Graduate;
    let mut tools = ToolRegistry::default();
    register_scoped(
        &mut tools,
        account.campus,
        account.academic,
        crate::agent::tools::AppCapabilities::default(),
    );
    let session = AgentSession::new(assistant, account);
    let turn = automatic(&session, |_| panic!());
    let call = ToolCall {
        name: "academic_query".into(),
        arguments: json!({"scope":"boya_progress"}),
    };
    let result = tools.batch(&turn.ctx, vec![call]).await;
    assert_eq!(
        result[0].output.error.as_ref().unwrap().code,
        ErrorCode::Unsupported
    );
    turn.run_message("查询", &tools).await.unwrap();
    let wire = request(&http, 0);
    let catalog = wire["tools"].to_string();
    assert!(catalog.contains("ask_user") && !catalog.contains("campus_exercise_checkin"));
}

#[tokio::test]
async fn 工具输出被拦截时同时丢弃图片() {
    for blocked in [false, true] {
        let (session, http) = session([
            response(&[json!({"action":"image","unsafe":blocked})]),
            response(&[]),
        ]);
        automatic(&session, |_| panic!())
            .run(&Example::default().registry())
            .await
            .unwrap();
        let wire = request(&http, 1);
        let messages = wire["messages"].as_array().unwrap();
        let tool = messages.iter().find(|item| item["role"] == "tool").unwrap();
        let text = tool["content"].as_str().unwrap();
        assert_eq!(text.contains("image_index"), !blocked);
        assert_eq!(text.contains("unavailable"), blocked);
        assert!(!text.contains("本机路径"));
        assert_eq!(
            wire.to_string()
                .contains("data:image/png;base64,iVBORw0KGgo="),
            !blocked
        );
    }
}

#[tokio::test]
async fn image_only_turn_keeps_only_placeholder_in_dialogue() {
    let (session, http) = session([response(&[]), response(&[])]);
    for input in [
        AgentTurnInput::UserMessage {
            files: vec![],
            text: String::new(),
            images: vec![b"\x89PNG\r\n\x1a\n".to_vec()],
        },
        AgentTurnInput::UserMessage {
            files: vec![],
            text: "继续".into(),
            images: vec![],
        },
    ] {
        session
            .start_turn(input, |_| {})
            .unwrap()
            .run(&ToolRegistry::default())
            .await
            .unwrap();
    }
    let image = request(&http, 0)["messages"][1].to_string();
    assert!(
        image.contains("iVBORw0KGgo=")
            && image.contains("<attached_images hint=")
            && image.contains("campus_exercise_checkin.photo_ref")
    );
    let next = request(&http, 1);
    assert_eq!(next["messages"][1]["content"], "[附 1 张图片]");
    assert!(!next.to_string().contains("base64"));
    let now = next["messages"][3]["content"]
        .as_str()
        .unwrap()
        .strip_prefix("<turn_context>\n<now>")
        .unwrap()
        .strip_suffix(" (Asia/Shanghai)</now>\n</turn_context>\n继续")
        .unwrap();
    let (date, time) = now.split_once(' ').unwrap();
    let (weekday, time) = time.split_once(' ').unwrap();
    let date = chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d").unwrap();
    chrono::NaiveTime::parse_from_str(time, "%H:%M").unwrap();
    let day = chrono::Datelike::weekday(&date).num_days_from_monday() as usize;
    assert_eq!(
        weekday,
        ["周一", "周二", "周三", "周四", "周五", "周六", "周日"][day]
    );
}

#[tokio::test]
async fn imported_history_checks_owner_and_survives_handoff() {
    let http = SequencedHttpClient::new([response(&[call("reauth")]), response(&[])]);
    let assistant = Assistant::with_http(
        "https://example.org/v1",
        "demo",
        "fixture-model-credential".into(),
        http.clone(),
    )
    .unwrap();
    let history = || AgentHistory {
        account_id: "甲".into(),
        recipient_id: "模型甲".into(),
        session_id: "对话甲".into(),
        exchanges: ["普通上下文", "password=fixture_secret"]
            .into_iter()
            .map(|answer| HistoryExchange {
                prompt: "前一轮".into(),
                answer: answer.into(),
            })
            .collect(),
    };
    let mut other = binding(1);
    other.recipient_id = "模型乙".into();
    assert!(matches!(
        AgentSession::with_history(assistant.clone(), other, history()),
        Err(AiError::History)
    ));
    let session = AgentSession::with_history(assistant, binding(1), history()).unwrap();
    automatic_reauth(&session, "same")
        .run_message("接着查", &Example::default().registry())
        .await
        .unwrap();
    for index in 0..2 {
        let wire = request(&http, index).to_string();
        assert!(wire.contains("普通上下文"));
        assert!(wire.contains("password=fixture_secret"));
    }
}

#[tokio::test]
async fn finished_can_start_next_turn_with_prior_dialogue() {
    let (session, http) = session([reply_frame(&[], "第三项在下午"), response(&[])]);
    let next = Arc::new(Mutex::new(None));
    let pending = next.clone();
    let handle = session.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "测试".into(),
            },
            move |event| {
                if let AgentEvent::Finished(Ok(_)) = event {
                    *pending.lock().unwrap() = Some(
                        handle
                            .start_turn(
                                AgentTurnInput::UserMessage {
                                    files: vec![],
                                    images: vec![],
                                    text: "测试".into(),
                                },
                                |_| {},
                            )
                            .unwrap(),
                    );
                }
            },
        )
        .unwrap();
    let registry = Example::default().registry();
    assert_eq!(
        turn.run_message("列出计划", &registry)
            .await
            .unwrap()
            .requests,
        1
    );
    let next = next.lock().unwrap().take().unwrap();
    next.run_message("往后挪一小时", &registry).await.unwrap();
    assert_eq!(http.requests().len(), 2);
    let wire = request(&http, 1);
    assert!(!wire.to_string().contains("<final>"));
    assert_eq!(wire["messages"][1]["content"], "列出计划");
    assert_eq!(wire["messages"][2]["content"], "第三项在下午");
    assert!(
        wire["messages"][3]["content"]
            .as_str()
            .unwrap()
            .ends_with("\n往后挪一小时")
    );
}

#[tokio::test]
async fn changed_guard_during_confirmation_prevents_submission() {
    let fence = ubaa_core::facade::AccountFence::new(1);
    let mut identity = binding(1);
    identity.guard = Some(fence.clone());
    let http = SequencedHttpClient::new([response(&[call("create")])]);
    let assistant = Assistant::with_http(
        "https://example.org/v1",
        "demo",
        "fixture-model-credential".into(),
        http.clone(),
    )
    .unwrap();
    let session = AgentSession::new(assistant, identity);
    let turn = automatic(&session, move |need| {
        assert!(matches!(need, AgentNeed::Confirm(_)));
        fence.revoke();
        AgentReply::confirm(true)
    });
    assert_eq!(
        turn.run_message("办理", &Example::default().registry())
            .await,
        Err(AiError::Cancelled)
    );
    assert!(matches!(
        session.receipts()[0].state,
        WriteState::Interrupted { .. }
    ));
    assert_eq!(http.requests().len(), 1);
}

#[tokio::test]
async fn cancellation_wakes_pending_user_interaction() {
    let (session, _) = session([response(&[call("create")])]);
    let ticket = Arc::new(Mutex::new(None));
    let seen = ticket.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "测试".into(),
            },
            move |event| {
                if let AgentEvent::Need(id, AgentNeed::Confirm(_)) = event {
                    *seen.lock().unwrap() = Some(id);
                }
            },
        )
        .unwrap();
    let registry = Example::default().registry();
    let mut future = std::pin::pin!(turn.run_message("办理", &registry));
    assert!(futures_util::poll!(&mut future).is_pending());
    let id = ticket.lock().unwrap().unwrap();
    assert!(!session.reply(id, AgentReply::InteractiveInput(None)));
    session.cancel(id.turn_id);
    assert!(!session.reply(id, AgentReply::confirm(true)));
    assert_eq!(future.await, Err(AiError::Cancelled));
    assert!(matches!(
        session.receipts()[0].state,
        WriteState::Interrupted { .. }
    ));
}

#[tokio::test]
async fn streaming_summary_after_submission_uses_ledger_only() {
    use std::fmt::Write;
    let mut sse = String::new();
    for (delta, stop) in [
        (json!({"role":"assistant","content":"操作"}), None),
        (json!({"content":"完成"}), None),
        (json!({}), Some("stop")),
    ] {
        let frame = json!({"id":"test","model":"demo","created":1,"object":"chat.completion.chunk","choices":[{"index":0,"delta":delta,"finish_reason":stop}]});
        write!(sse, "data: {frame}\n\n").unwrap();
    }
    sse.push_str("data: [DONE]\n\n");
    let (session, http) = session([
        response(&[call("create")]),
        MockHttpResponse::success_typed(sse, "text/event-stream"),
    ]);
    let events = Arc::new(Mutex::new(vec![]));
    let seen = events.clone();
    let handle = session.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "测试".into(),
            },
            move |event| match event {
                AgentEvent::DataChanged(_)
                | AgentEvent::ReasoningDelta(_)
                | AgentEvent::WebSearchDisabled => panic!(),
                AgentEvent::Progress(_) | AgentEvent::ToolStep(_) => (),
                AgentEvent::Card(_) => seen.lock().unwrap().push("回执".into()),
                AgentEvent::TextDelta(text) => seen.lock().unwrap().push(text),
                AgentEvent::TextReset => seen.lock().unwrap().push("清空".into()),
                AgentEvent::Finished(_) => seen.lock().unwrap().push("结束".into()),
                AgentEvent::Need(ticket, need) => {
                    assert!(matches!(need, AgentNeed::Confirm(_)));
                    let reply = AgentReply::confirm(true);
                    assert!(handle.reply(ticket, reply));
                }
            },
        )
        .unwrap();
    let usage = turn
        .run_message("执行", &Example::default().registry())
        .await
        .unwrap();
    assert_eq!(usage.requests, 2);
    assert_eq!(
        *events.lock().unwrap(),
        ["不可交付", "清空", "回执", "操作", "完成", "结束"]
    );
    let wire = request(&http, 1);
    assert_eq!(wire["messages"][0], request(&http, 0)["messages"][0]);
    let result: Value =
        serde_json::from_str(wire["messages"][3]["content"].as_str().unwrap()).unwrap();
    assert_eq!(result["data"]["items"][0]["state"], "succeeded");
    assert_eq!(wire["stream"], true);
}

#[tokio::test]
async fn identity_change_ends_reauth_and_same_account_resumes() {
    for field in ["account", "recipient", "same"] {
        let (session, http) = session([response(&[call("reauth")]), response(&[])]);
        let turn = automatic_reauth(&session, field);
        let result = turn
            .run_message("查询", &Example::default().registry())
            .await;
        if field == "same" {
            assert_eq!(result.unwrap().requests, 2);
        } else {
            assert_eq!(result, Err(AiError::Cancelled));
            assert_eq!(http.requests().len(), 1);
            assert!(
                session
                    .start_turn(
                        AgentTurnInput::UserMessage {
                            files: vec![],
                            images: vec![],
                            text: "测试".into()
                        },
                        |_| {}
                    )
                    .is_err()
            );
        }
    }
}

fn automatic_reauth(session: &AgentSession, field: &'static str) -> AgentTurn {
    let handle = session.clone();
    session
        .start_turn(
            AgentTurnInput::UserMessage {
                files: vec![],
                images: vec![],
                text: "测试".into(),
            },
            move |event| {
                if let AgentEvent::Need(ticket, AgentNeed::Reauth) = event {
                    let mut next = binding(2);
                    if field == "account" {
                        next.account_id = "乙".into();
                    }
                    if field == "recipient" {
                        next.recipient_id = "其他模型".into();
                    }
                    assert_eq!(handle.handoff(ticket, next), field == "same");
                }
            },
        )
        .unwrap()
}

#[tokio::test]
async fn parallel_calls_count_as_one_round_before_text_wrap_up() {
    let (session, http) = session([response(&[call("draft"), call("draft")]), response(&[])]);
    let usage = automatic(&session, |_| panic!())
        .with_max_rounds(1)
        .run(&Example::default().registry())
        .await
        .unwrap();
    assert_eq!((usage.rounds, usage.tools, usage.requests), (1, 2, 2));
    assert_eq!(request(&http, 1)["tool_choice"], "none");
}

#[tokio::test]
async fn 中止时只保留待回答的问题和对应提问() {
    let (session, http) = session([
        named_frame(
            "ask_user",
            &[json!({"question":"在哪个校区？","options":["沙河","学院路"]})],
            "",
        ),
        response(&[]),
    ]);
    let tools = registry(crate::agent::tools::Campus::Beijing);
    let start = |text: &str| {
        session
            .start_turn(
                AgentTurnInput::UserMessage {
                    files: vec![],
                    images: vec![],
                    text: text.into(),
                },
                |_| {},
            )
            .unwrap()
    };
    let read = start("取消的查询");
    let result = invoke(
        &Example::default().registry(),
        &read,
        "example",
        call("draft"),
    )
    .await;
    assert_eq!(result["status"], "ok");
    session.cancel(read.id());
    let turn = start("查空教室");
    let mut running = std::pin::pin!(turn.run(&tools));
    assert!(futures_util::poll!(&mut running).is_pending());
    session.supersede();
    assert_eq!(running.await, Err(AiError::Cancelled));
    start("沙河").run(&tools).await.unwrap();
    let messages = &request(&http, 1)["messages"];
    assert_eq!(messages.as_array().unwrap().len(), 4);
    assert_eq!(messages[1]["content"], "查空教室");
    assert!(
        messages[2]["content"]
            .as_str()
            .unwrap()
            .contains("在哪个校区？")
    );
}

#[tokio::test]
async fn 模型未给出有效回答时保留已完成的操作() {
    let (session, http) = session([
        response(&[call("create")]),
        reply_frame(&[], " "),
        response(&[]),
    ]);
    let tools = Example::default().registry();
    assert!(
        automatic(&session, |_| AgentReply::confirm(true))
            .run_message("执行修改", &tools)
            .await
            .is_err()
    );
    automatic(&session, |_| panic!())
        .run_message("结果呢", &tools)
        .await
        .unwrap();
    let messages = &request(&http, 2)["messages"];
    assert_eq!(messages[1]["content"], "执行修改");
    assert!(
        messages[2]["content"]
            .as_str()
            .unwrap()
            .contains("本机目标甲")
    );
}
