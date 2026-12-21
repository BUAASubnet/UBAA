use super::*;
use std::sync::atomic::{AtomicUsize, Ordering};

fn follow_fixture() -> (
    ubaa_test_support::TestTempDir,
    ubaa_tools::backend::CoreCampusBackend,
    ubaa_test_support::MockTransport,
) {
    use ubaa_core::facade::{ConnectionMode, NetworkState, UbaaClient};
    use ubaa_test_support::{
        DualSessionSnapshot, ExpectedRequest, FileSessionStore, GatewayProbe, HttpMethod,
        HttpResponse, MockTransport, RouteSessionSnapshot, test_temp_dir,
    };
    use ubaa_tools::backend::{
        CampusClient, CampusClientSource, CoreCampusBackend, ReadError, ReadResult,
    };

    struct NoProbe;
    impl GatewayProbe for NoProbe {
        fn probe(&self, _: std::time::Duration) -> NetworkState {
            panic!("固定路线不探测")
        }
    }
    struct Source(Arc<UbaaClient>);
    impl CampusClientSource for Source {
        fn borrow(&self, account: &str, generation: u64) -> ReadResult<CampusClient> {
            if (account, generation) != ("甲", 1) {
                return Err(ReadError::Stale);
            }
            Ok(CampusClient {
                client: self.0.clone(),
                cache: None,
                agenda: None,
                campus: "北京".into(),
                route: ConnectionMode::Direct,
                online: true,
            })
        }
    }
    let root = test_temp_dir("confirmed_follow").unwrap();
    let store = FileSessionStore::new(&root).unwrap();
    let now = chrono::Utc::now().timestamp();
    let slot = RouteSessionSnapshot {
        cookies: vec![],
        authenticated_at: now,
        last_activity: now,
    };
    store
        .save_dual(&DualSessionSnapshot::new(Some(slot), None))
        .unwrap();
    let redirect = |url: &str, location: &str| {
        let mut response = HttpResponse::new(302, url, vec![]);
        response
            .headers
            .insert("Location".into(), vec![location.into()]);
        ExpectedRequest::new(HttpMethod::Get, url, response)
    };
    let detail = |followed: bool| {
        let url = "https://i.buaa.edu.cn/api/appeal/42";
        let body = json!({"code":20000,"success":true,"data":{"id":42,"content":"测试诉求","is_follow":i32::from(followed)}});
        ExpectedRequest::new(
            HttpMethod::Get,
            url,
            HttpResponse::new(200, url, serde_json::to_vec(&body).unwrap()),
        )
    };
    let callback = "https://i.buaa.edu.cn/api/authLogin?ticket=fixture-ticket";
    let follow = "https://i.buaa.edu.cn/api/appeal_follow/42";
    let transport = MockTransport::new([
        redirect(
            "https://sso.buaa.edu.cn/login?service=http%3A%2F%2Fi.buaa.edu.cn%2Fapi%2FauthLogin",
            callback,
        ),
        redirect(
            callback,
            "https://i.buaa.edu.cn/web/#/login?type=0&token=fixture-token",
        ),
        detail(false),
        detail(false),
        ExpectedRequest::new(
            HttpMethod::Post,
            follow,
            HttpResponse::new(200, follow, vec![]),
        ),
        detail(true),
    ]);
    let client = UbaaClient::with_routing(
        transport.clone(),
        MockTransport::new([]),
        store,
        Some(ConnectionMode::Direct),
        NoProbe,
    )
    .unwrap();
    let backend = CoreCampusBackend(Arc::new(Source(Arc::new(client))));
    (root, backend, transport)
}

#[tokio::test]
async fn confirmed_follow_submits_once_without_an_extra_detail_preflight() {
    use ubaa_core::facade::IhomeReaction;
    use ubaa_tools::backend::{AppealChange, CampusOutcome, CampusWrite, CampusWriteBackend};
    let (_root, backend, transport) = follow_fixture();
    let change = CampusWrite::Appeal(AppealChange {
        id: 42,
        mine: false,
        reaction: IhomeReaction::Follow,
        enabled: true,
        route: None,
    });
    let prepared = backend.prepare("甲", 1, change).await.unwrap();
    assert!(matches!(
        backend.submit("甲", 2, prepared.clone()).await,
        CampusOutcome::Rejected
    ));
    assert_eq!(transport.requests().unwrap().len(), 3);
    assert!(matches!(
        backend.submit("甲", 1, prepared).await,
        CampusOutcome::Applied { .. }
    ));
    assert_eq!(transport.requests().unwrap().len(), 6);
    assert_eq!(transport.write_requests().unwrap().len(), 1);
    transport.assert_exhausted().unwrap();
}

struct ReceiptReader(RefId);

impl ToolHandler for ReceiptReader {
    fn definition(&self) -> rig_core::completion::ToolDefinition {
        rig_core::completion::ToolDefinition::new(
            "reader".try_into().unwrap(),
            "读取已核实回执日期",
            json!({"type":"object"}),
        )
    }

    fn plan(&self, arguments: Value) -> Result<CallPlan, ToolError> {
        Ok(CallPlan {
            mode: ExecutionMode::ReadOnly,
            title: "读取回执日期",
            summary: None,
            refs: vec![self.0.clone()],
            arguments,
        })
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let record = &call.records[0];
            assert_eq!(record.ref_id, self.0);
            let OpaqueLocal::Receipt(receipt) = &record.local_payload else {
                panic!()
            };
            ToolProjection::new(ToolOutput::ok(json!({"date":receipt.date})))
        })
    }
}

#[tokio::test]
async fn verified_receipt_is_an_immutable_anchor_for_another_tool() {
    let (session, http) = session([
        response(&[call("create")]),
        response(&[]),
        named_frame("reader", &[json!({})], ""),
        response(&[]),
    ]);
    let mut registry = Example::default().registry();
    automatic(&session, |need| approve(&need))
        .run_message("办理", &registry)
        .await
        .unwrap();
    let WriteState::Succeeded { receipt_ref } = &session.receipts()[0].state else {
        panic!()
    };
    registry.register(ReceiptReader(receipt_ref.clone()));
    automatic(&session, |_| panic!())
        .run_message("查看日期", &registry)
        .await
        .unwrap();
    let wire = request(&http, 3).to_string();
    assert!(wire.contains("2026-12-14"));
    assert!(!wire.contains("本机回执"));
}

#[tokio::test]
async fn ledger_forwards_states_without_local_receipt_text() {
    let (session, http) = session([response(&[call("batch")]), response(&[])]);
    let count = AtomicUsize::new(0);
    let example = Example {
        submitter: Some(Arc::new(move || {
            WriteOutcome::Rejected(
                if count.fetch_add(1, Ordering::Relaxed) == 0 {
                    "条件不符"
                } else {
                    "/tmp/fixture/private"
                }
                .into(),
            )
        })),
        ..Default::default()
    };
    automatic(&session, |need| approve(&need))
        .run_message("办理", &example.registry())
        .await
        .unwrap();
    let wire = request(&http, 1);
    let result = wire["messages"][3]["content"].as_str().unwrap();
    assert!(result.contains(r#""tool":"example""#));
    assert!(result.contains(r#""state":"failed""#));
    assert!(!wire.to_string().contains("条件不符"));
    assert!(!wire.to_string().contains("/tmp/fixture/private"));
    assert!(
        matches!(&session.receipts()[1].state,WriteState::Failed{reason} if reason=="/tmp/fixture/private")
    );
}

fn approve(need: &AgentNeed) -> AgentReply {
    match need {
        AgentNeed::Confirm(_) => AgentReply::Confirm(true),
        AgentNeed::AppAction(_) | AgentNeed::InteractiveInput(_) | AgentNeed::Reauth => panic!(),
    }
}

#[tokio::test]
async fn exact_effect_dedup_and_one_shot_tickets() {
    let (session, http) = session([
        response(&[call("batch")]),
        response(&[call("create")]),
        response(&[]),
    ]);
    let handle = session.clone();
    let turn = session
        .start_turn(
            AgentTurnInput::UserMessage {
                images: vec![],
                text: "测试".into(),
            },
            move |event| {
                if let AgentEvent::Need(ticket, need) = event {
                    assert!(handle.reply(ticket, approve(&need)));
                    assert!(!handle.reply(ticket, AgentReply::Confirm(true)));
                }
            },
        )
        .unwrap();
    turn.run_message("执行", &Example::default().registry())
        .await
        .unwrap();
    let views = session.receipts();
    assert_eq!(views.len(), 3);
    assert!(
        views
            .iter()
            .all(|view| matches!(view.state, WriteState::Succeeded { .. }))
    );
    assert_eq!(session.snapshot().len(), 3);
    let wire = request(&http, 2).to_string();
    assert!(wire.contains("ineligible") && wire.contains("succeeded"));
    assert!(!wire.contains("本机目标") && !wire.contains("本机回执"));
}

#[tokio::test]
async fn unknown_stops_batch_and_informs_next_turn_without_locking() {
    let (session, http) = session([
        response(&[call("batch")]),
        response(&[call("create")]),
        response(&[]),
        response(&[call("create")]),
        response(&[]),
        response(&[]),
    ]);
    let count = AtomicUsize::new(0);
    let example = Example {
        submitter: Some(Arc::new(move || {
            if count.fetch_add(1, Ordering::Relaxed) == 1 {
                WriteOutcome::Unknown("待查".into())
            } else {
                WriteOutcome::Verified(receipt())
            }
        })),
        ..Default::default()
    };
    let registry = example.registry();
    automatic(&session, |need| approve(&need))
        .run_message("执行", &registry)
        .await
        .unwrap();
    let views = session.receipts();
    assert!(matches!(views[0].state, WriteState::Succeeded { .. }));
    assert!(matches!(views[1].state, WriteState::Uncertain { .. }));
    let wire = request(&http, 1);
    let facts = wire["messages"][3]["content"].as_str().unwrap();
    assert!(facts.contains(r#""state":"uncertain""#) && facts.contains(r#""state":"failed""#));
    assert!(!wire.to_string().contains("待查"));
    assert!(!wire.to_string().contains("前项结果未知"));
    assert_eq!(
        views[2].state,
        WriteState::Failed {
            reason: "前项结果未知，已停止后续提交".into()
        }
    );
    automatic(&session, |need| approve(&need))
        .run_message("重新确认", &registry)
        .await
        .unwrap();
    let next = request(&http, 3);
    assert_eq!(next["messages"][0], request(&http, 0)["messages"][0]);
    assert_eq!(next["messages"][1]["content"], "执行");
    let context = next["messages"][3]["content"].as_str().unwrap();
    assert!(context.starts_with("[当前北京时间："));
    assert!(context.contains("[此前操作回执：") && context.contains(r#""state":"uncertain""#));
    assert!(context.ends_with("\n重新确认"));
    automatic(&session, |_| panic!())
        .run_message("继续", &registry)
        .await
        .unwrap();
    assert_eq!(request(&http, 5)["messages"][3]["content"], "重新确认");
    assert_eq!(session.receipts().len(), 4);
}

#[tokio::test]
async fn declined_and_not_sent_allow_handoff_and_independent_submission() {
    let (session, http) = session([
        response(&[call("create")]),
        response(&[call("expired")]),
        response(&[call("prepare")]),
        response(&[]),
    ]);
    let count = AtomicUsize::new(0);
    automatic(&session, move |need| match need {
        AgentNeed::Confirm(_) if count.fetch_add(1, Ordering::Relaxed) == 0 => {
            AgentReply::Confirm(false)
        }
        AgentNeed::Reauth => AgentReply::Reauth(binding(2)),
        AgentNeed::Confirm(_) => AgentReply::Confirm(true),
        AgentNeed::AppAction(_) | AgentNeed::InteractiveInput(_) => panic!(),
    })
    .run_message("执行", &Example::default().registry())
    .await
    .unwrap();
    let views = session.receipts();
    assert_eq!(views[0].state, WriteState::Declined);
    let wire = request(&http, 1);
    let result: Value =
        serde_json::from_str(wire["messages"][3]["content"].as_str().unwrap()).unwrap();
    assert_eq!(
        result["data"]["items"][0]["message"],
        "用户取消了确认，未执行写入"
    );
    assert!(matches!(views[1].state, WriteState::Failed { .. }));
    assert!(matches!(views[2].state, WriteState::Succeeded { .. }));
}

#[tokio::test]
async fn supersede_invalidates_pending_submit_and_keeps_receipts() {
    let (session, _) = session([response(&[call("batch")])]);
    let handle = session.clone();
    let example = Example {
        submitter: Some(Arc::new(move || {
            assert_eq!(
                handle
                    .receipts()
                    .iter()
                    .filter(|item| matches!(item.state, WriteState::Uncertain { .. }))
                    .count(),
                1
            );
            if matches!(handle.receipts()[0].state, WriteState::Succeeded { .. }) {
                handle.supersede();
            }
            WriteOutcome::Verified(receipt())
        })),
        ..Default::default()
    };
    let turn = automatic(&session, |need| approve(&need));
    assert_eq!(
        turn.run_message("执行", &example.registry()).await,
        Err(AiError::Cancelled)
    );
    let views = session.receipts();
    assert!(matches!(views[0].state, WriteState::Succeeded { .. }));
    assert!(matches!(views[1].state, WriteState::Uncertain { .. }));
    assert!(matches!(views[2].state, WriteState::Failed { .. }));
}
