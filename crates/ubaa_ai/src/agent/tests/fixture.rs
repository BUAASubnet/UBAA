use super::*;
use rig_core::completion::ToolDefinition;
use std::sync::atomic::{AtomicUsize, Ordering};

pub const LIMITS: AgentLimits = AgentLimits {
    max_rounds: 8,
    max_requests: 10,
    max_tools: 16,
};

use tokio::sync::Notify;
use ubaa_tools::backend::{
    CampusOutcome, CampusWrite, CampusWriteBackend, PreparedWrite, ReadResult, WriteFuture,
};
struct Writes<Handler>(Handler, Option<Arc<(Notify, Notify)>>);

pub fn delayed_write(session: &AgentSession) -> Arc<(Notify, Notify)> {
    let signal = Arc::new((Notify::new(), Notify::new()));
    session.set_writes(Arc::new(Writes(|_: Value| true, Some(signal.clone()))));
    signal
}
impl<Handler: Fn(Value) -> bool + Send + Sync> CampusWriteBackend for Writes<Handler> {
    fn prepare<'call>(
        &'call self,
        account: &'call str,
        generation: u64,
        command: CampusWrite,
    ) -> WriteFuture<'call, ReadResult<PreparedWrite>> {
        assert_eq!((account, generation), ("甲", 1));
        Box::pin(async move {
            let mut command = command;
            let mut consequence = "提交后不可撤回".to_owned();
            if let CampusWrite::ExerciseAuto(options) = &command {
                let share = options.share_to_square.unwrap_or(false);
                consequence = if share {
                    "公开分享到广场"
                } else {
                    "不分享到广场"
                }
                .into();
                command = CampusWrite::Exercise(Arc::new(ubaa_tools::backend::ExerciseInput {
                    route: ubaa_core::facade::ConnectionMode::Direct,
                    request: ubaa_core::facade::YgdkClockinSubmitRequest {
                        share_to_square: share,
                        ..Default::default()
                    },
                }));
            }
            if let CampusWrite::Appeal(change) = &mut command {
                change.route = Some(ubaa_core::facade::ConnectionMode::Direct);
            }
            Ok(PreparedWrite {
                command,
                target: "本机".into(),
                consequence,
                conflicts: vec!["冲突".into()],
                baseline: None,
            })
        })
    }
    fn submit<'call>(
        &'call self,
        account: &'call str,
        generation: u64,
        prepared: PreparedWrite,
    ) -> WriteFuture<'call, CampusOutcome> {
        assert_eq!((account, generation), ("甲", 1));
        Box::pin(async move {
            if let Some(signal) = &self.1 {
                signal.0.notify_one();
                signal.1.notified().await;
            }
            let (value, date) = match prepared.command {
                CampusWrite::Academic(action, target) => {
                    (json!({"action":action,"target":target}), None)
                }
                CampusWrite::Booking(change) => (json!(change.space), None),
                CampusWrite::Scan(_) => (json!("scan"), None),
                CampusWrite::Appeal(change) => (json!([change.reaction, change.enabled]), None),
                CampusWrite::ExerciseAuto(_) => panic!(),
                CampusWrite::Exercise(_) => (json!("exercise"), None),
                CampusWrite::Files(change) => {
                    let mut value = json!(change);
                    if let Some(settings) = change.settings {
                        value["settings"] = json!({"title":settings.title,"limited_times":settings.limited_times,"permissions":settings.permissions,"expires_at":settings.expires_at});
                    }
                    (value, None)
                }
                CampusWrite::Agenda(row) => (json!(row), None),
                CampusWrite::Renew(loan) => {
                    (json!({"loan":loan}), Some("2027-01-20".parse().unwrap()))
                }
            };
            if (self.0)(value) {
                CampusOutcome::Applied {
                    id: "本机事项".into(),
                    date,
                }
            } else {
                CampusOutcome::Uncertain
            }
        })
    }
}
pub fn writes(session: &AgentSession, handler: impl Fn(Value) -> bool + Send + Sync + 'static) {
    session.set_writes(Arc::new(Writes(handler, None)));
}

pub fn binding(generation: u64) -> AgentBinding {
    AgentBinding {
        campus: crate::agent::tools::Campus::Unknown,
        academic: crate::agent::tools::Academic::Unknown,
        account_id: "甲".into(),
        auth_generation: generation,
        recipient_id: "模型甲".into(),
        session_id: "对话甲".into(),
        backend: None,
        writes: None,
        memories: None,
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
        campus: None,
        canonical_object_key: key.into(),
        effect_key: effect.into(),
        route: "原路线".into(),
        confirmation: Confirmation {
            target: format!("本机目标{key}"),
            conflicts: vec!["冲突".into()],
            consequence: "修改".into(),
        },
        form_approved: None,
        local: json!({"key":key}),
    }
}

#[derive(Default, Clone)]
pub struct Example {
    pub submitter: Option<Arc<dyn Fn() -> WriteOutcome + Send + Sync>>,
    pub seen: Arc<Mutex<Vec<String>>>,
    pub reads: Arc<AtomicUsize>,
    pub record: Option<RefRecord>,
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
            "example".try_into().unwrap(),
            "示例",
            json!({"type":"object"}),
        )
    }
    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let mut plan = CallPlan {
            mode: ExecutionMode::ReadOnly,
            title: "查询示例",
            summary: Some("今天".into()),
            refs: vec![],
            arguments: args.clone(),
        };
        match args["action"].as_str() {
            Some("create" | "batch" | "prepare" | "expired") => plan.mode = ExecutionMode::Mutating,
            Some("draft" | "fail" | "parallel" | "reauth" | "private" | "host") => (),
            Some("detail") => {
                plan.refs
                    .push(from_value(args["target_ref"].clone()).map_err(|_| ToolError::stale())?);
            }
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
                "host" => {
                    let record = self.record.clone().ok_or_else(|| {
                        ToolError::new(ErrorCode::Unavailable, "obj_55 /tmp/fixture/private")
                    })?;
                    let mut result =
                        ToolProjection::new(ToolOutput::ok(json!({"ref":record.ref_id})))?;
                    result.local_refs.push(record);
                    return Ok(result);
                }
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
            projection.local_refs.push(record);
            Ok(projection)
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
                Some("prepare") => Ok(vec![action("乙", "一")]),
                Some("expired") => Ok(vec![action("过期", "一")]),
                _ => Ok(vec![action(
                    args["key"].as_str().unwrap_or("甲"),
                    args["effect"].as_str().unwrap_or("一"),
                )]),
            }
        })
    }
    fn submit<'call>(
        &'call self,
        _ctx: &'call TurnContext,
        _action: PreparedAction,
    ) -> futures_util::future::BoxFuture<'call, WriteOutcome> {
        Box::pin(async move {
            self.submitter
                .as_ref()
                .map_or_else(|| WriteOutcome::Verified(receipt()), |send| send())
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
}

pub fn automatic(
    session: &AgentSession,
    need: impl Fn(AgentNeed) -> AgentReply + Send + Sync + 'static,
) -> AgentTurn {
    let handle = session.clone();
    session
        .start_turn(
            AgentTurnInput::UserMessage {
                images: vec![],
                text: "测试".into(),
            },
            LIMITS,
            move |event| {
                if let AgentEvent::Need(ticket, request) = event {
                    assert!(handle.reply(ticket, need(request)));
                }
            },
        )
        .unwrap()
}

pub struct FakeCampusReadBackend<Handler>(pub Handler);
impl<Handler> ubaa_tools::backend::CampusReadBackend for FakeCampusReadBackend<Handler>
where
    Handler: Fn(ReadQuery) -> CampusFacts + Send + Sync,
{
    fn read<'read>(
        &'read self,
        account: &'read str,
        generation: u64,
        query: ReadQuery,
    ) -> ubaa_tools::backend::ReadFuture<'read> {
        assert_eq!(account, "甲");
        assert_eq!(generation, 1);
        Box::pin(async move { Ok((self.0)(query)) })
    }
}
pub fn backend(
    session: &AgentSession,
    handler: impl Fn(ReadQuery) -> CampusFacts + Send + Sync + 'static,
) {
    session.set_reads(Arc::new(FakeCampusReadBackend(handler)), None);
}
