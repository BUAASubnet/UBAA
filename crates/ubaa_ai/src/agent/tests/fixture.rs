use super::*;
use rig_core::completion::ToolDefinition;
use std::sync::atomic::{AtomicUsize, Ordering};

pub const LIMITS: AgentLimits = AgentLimits {
    max_rounds: 8,
    max_requests: 10,
    max_tools: 16,
};

pub fn binding(generation: u64) -> AgentBinding {
    AgentBinding {
        account_id: "甲".into(),
        auth_generation: generation,
        recipient_id: "模型甲".into(),
        session_id: "对话甲".into(),
        guard: None,
    }
}

pub fn session(
    responses: impl IntoIterator<Item = MockHttpResponse>,
) -> (AgentSession, SequencedHttpClient) {
    let http = SequencedHttpClient::new(responses);
    let assistant = Assistant::with_http(
        "https://example.org/v1",
        "demo",
        "fixture-model-credential".into(),
        http.clone(),
    )
    .unwrap();
    (AgentSession::new(assistant, binding(1)), http)
}

pub fn response(actions: &[Value]) -> MockHttpResponse {
    reply_frame(actions, "结束")
}

pub fn reply_frame(actions: &[Value], answer: &str) -> MockHttpResponse {
    named_frame("example", actions, answer)
}

pub fn named_frame(name: &str, actions: &[Value], answer: &str) -> MockHttpResponse {
    tool_frame(
        &actions
            .iter()
            .map(|args| (name, args.clone()))
            .collect::<Vec<_>>(),
        answer,
    )
}
pub fn tool_frame(actions: &[(&str, Value)], answer: &str) -> MockHttpResponse {
    let calls:Vec<_>=actions.iter().enumerate().map(|(index,(name,args))|json!({"index":index,"id":format!("call_{index}"),"type":"function","function":{"name":name,"arguments":args.to_string()}})).collect();
    let (message, reason) = if actions.is_empty() {
        (json!({"role":"assistant","content":answer}), "stop")
    } else {
        (
            json!({"role":"assistant","content":"不可交付","tool_calls":calls}),
            "tool_calls",
        )
    };
    let frame = json!({"id":"test","object":"chat.completion.chunk","created":1,"model":"demo","choices":[{"index":0,"finish_reason":reason,"delta":message}],"usage":{"prompt_tokens":10,"completion_tokens":7,"total_tokens":17}});
    MockHttpResponse::success_typed(
        format!("data: {frame}\n\ndata: [DONE]\n\n"),
        "text/event-stream",
    )
}

pub fn call(action: &str) -> Value {
    json!({"action":action})
}
pub fn request(http: &SequencedHttpClient, index: usize) -> Value {
    serde_json::from_slice(&http.requests()[index].body).unwrap()
}

pub fn receipt() -> Receipt {
    Receipt {
        start: None,
        end: None,
        date: Some(from_value(json!("2026-12-14")).unwrap()),
        local: json!({"id":"本机回执"}),
    }
}

pub fn action(key: &str, effect: &str) -> PreparedAction {
    PreparedAction {
        canonical_object_key: key.into(),
        effect_key: effect.into(),
        route: "原路线".into(),
        confirmation: Confirmation {
            target: format!("本机目标{key}"),
            conflicts: vec!["冲突".into()],
            consequence: "修改".into(),
        },
        resource: None,
        local: json!({"key":key}),
    }
}

#[derive(Default, Clone)]
pub struct Example {
    pub alias: Option<&'static str>,
    pub seen: Arc<Mutex<Vec<String>>>,
    pub reads: Arc<AtomicUsize>,
}

impl Example {
    pub fn registry(&self) -> ToolRegistry {
        let mut registry = ToolRegistry::default();
        registry.register(self.clone());
        registry
    }
}

impl ToolHandler for Example {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            self.alias.unwrap_or("example").try_into().unwrap(),
            "示例",
            json!({"type":"object"}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let mut plan = CallPlan {
            mode: ExecutionMode::ReadOnly,
            required_categories: vec![],
            refs: vec![],
            arguments: args.clone(),
            check_operation: None,
        };
        match args["action"].as_str() {
            Some("shared") => plan
                .required_categories
                .push(DataCategory::Daily("甲".into())),
            Some("dependent") => {
                plan.mode = ExecutionMode::Mutating;
                plan.refs
                    .push(from_value(args["target_ref"].clone()).unwrap());
            }
            Some("create" | "batch" | "prepare" | "expired") => plan.mode = ExecutionMode::Mutating,
            Some("draft" | "fail" | "parallel" | "reauth") => (),
            Some("private" | "host") => {
                plan.required_categories = vec![
                    DataCategory::Daily("甲".into()),
                    DataCategory::Sensitive("乙".into()),
                ];
            }
            Some("detail") => {
                plan.required_categories
                    .push(DataCategory::Detail("正文".into()));
                plan.refs
                    .push(from_value(args["target_ref"].clone()).map_err(|_| ToolError::stale())?);
            }
            Some("check") => plan.check_operation = args["operation"].as_u64(),
            _ => return Err(ToolError::new(ErrorCode::InvalidArgs, "动作错误")),
        }
        Ok(plan)
    }
    fn read<'call>(
        &'call self,
        invocation: &'call Invocation<'_>,
    ) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let count = self.reads.fetch_add(1, Ordering::Relaxed);
            let name = invocation.arguments["action"].as_str().unwrap();
            self.seen.lock().unwrap().push(name.into());
            match name {
                "fail" => return Err(ToolError::unavailable()),
                "host" => return invocation.context.host_read(json!({})).await,
                "reauth" if count == 0 => {
                    return Err(ToolError::new(ErrorCode::AuthRequired, "需认证"));
                }
                "parallel" => {
                    tokio::task::yield_now().await;
                    assert!(self.reads.load(Ordering::Relaxed) >= 2);
                }
                "detail" => {
                    return ToolProjection::new(ToolOutput::ok(
                        json!({"ref":invocation.records[0].ref_id,"body":UntrustedContent::new("外部资料")}),
                    ));
                }
                _ => (),
            }
            let record = RefRecord::new(
                RefKind::Object("示例".into()),
                "真实对象".into(),
                OpaqueLocal::Object(json!("本机明细")),
            );
            let mut projection = ToolProjection::new(ToolOutput::ok(json!({"ref":record.ref_id})))?;
            projection.ui_cards.push(UiCard::Info {
                title: record.ref_id.0.clone(),
                rows: vec![],
            });
            projection.local_refs.push(record);
            Ok(projection)
        })
    }
    fn revalidate<'call>(
        &'call self,
        _ctx: &'call TurnContext,
        record: &'call RefRecord,
    ) -> ToolFuture<'call, OpaqueLocal> {
        Box::pin(async move {
            self.seen
                .lock()
                .unwrap()
                .push(record.canonical_object_key.clone());
            Ok(record.local_payload.clone())
        })
    }
    fn prepare<'call>(
        &'call self,
        invocation: &'call Invocation<'_>,
    ) -> ToolFuture<'call, Vec<PreparedAction>> {
        Box::pin(async move {
            self.seen.lock().unwrap().push("准备".into());
            let args = &invocation.arguments;
            match args["action"].as_str() {
                Some("batch") => Ok(vec![
                    action("甲", "一"),
                    action("甲", "二"),
                    action("乙", "一"),
                ]),
                Some("prepare") => {
                    let resource = invocation.context.host_input("输入".into()).await?;
                    invocation
                        .context
                        .host_prepare(json!({}), Some(resource))
                        .await
                }
                Some("expired") => Ok(vec![action("过期", "一")]),
                _ => Ok(vec![action(
                    args["key"].as_str().unwrap_or("甲"),
                    args["effect"].as_str().unwrap_or("一"),
                )]),
            }
        })
    }
    fn preflight<'call>(
        &'call self,
        _ctx: &'call TurnContext,
        prepared: &'call PreparedAction,
    ) -> ToolFuture<'call, ()> {
        Box::pin(async move {
            if prepared.canonical_object_key == "过期" {
                return Err(ToolError::new(ErrorCode::AuthRequired, "未发送"));
            }
            Ok(())
        })
    }
    fn check<'call>(
        &'call self,
        _ctx: &'call TurnContext,
        clue: CheckClue,
    ) -> ToolFuture<'call, CheckOutcome> {
        Box::pin(async move {
            assert_eq!(clue.route, "原路线");
            if matches!(clue.state, WriteState::PendingApproval { .. }) {
                assert_eq!(clue.pending_receipt.unwrap().local, receipt().local);
                Ok(CheckOutcome::Rejected("未通过".into()))
            } else {
                Ok(CheckOutcome::Verified(receipt()))
            }
        })
    }
}

pub fn automatic(
    session: &AgentSession,
    need: impl Fn(AgentNeed) -> AgentReply + Send + Sync + 'static,
) -> AgentTurn {
    let handle = session.clone();
    session
        .start_turn(LIMITS, move |event| {
            if let AgentEvent::Need(ticket, request) = event {
                assert!(handle.reply(ticket, need(request)));
            }
        })
        .unwrap()
}
