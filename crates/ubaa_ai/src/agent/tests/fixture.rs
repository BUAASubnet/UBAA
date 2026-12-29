use super::*;
use rig_core::completion::ToolDefinition;
use std::sync::atomic::{AtomicUsize, Ordering};

use tokio::sync::Notify;
use ubaa_tools::backend::{CampusBackend, CampusOutcome, CampusStub, CampusWrite, PreparedWrite};
pub fn writes(
    session: &AgentSession,
    read: impl Fn(ReadQuery) -> CampusFacts + Send + Sync + 'static,
    handler: impl Fn(Value) -> bool + Send + Sync + 'static,
) {
    session.set_backend(write_stub(read, handler, None), None);
}
pub fn write_stub(
    read: impl Fn(ReadQuery) -> CampusFacts + Send + Sync + 'static,
    handler: impl Fn(Value) -> bool + Send + Sync + 'static,
    signal: Option<Arc<(Notify, Notify)>>,
) -> CampusBackend {
    let handler = Arc::new(handler);
    let stub = CampusStub {
        read: Box::new(move |account, generation, query| {
            assert_eq!((account, generation), ("甲", 1));
            Box::pin(std::future::ready(Ok(read(query))))
        }),
        prepare: Box::new(|account, generation, command| {
            assert_eq!((account, generation), ("甲", 1));
            let mut command = command;
            if let CampusWrite::ExerciseAuto(options) = &command {
                let share = options.share_to_square.unwrap_or(false);
                let photo = options.photo.clone().unwrap_or_default();
                command = CampusWrite::Exercise(Arc::new(ubaa_tools::backend::ExerciseInput {
                    route: ubaa_core::facade::ConnectionMode::Direct,
                    request: ubaa_core::facade::YgdkClockinSubmitRequest {
                        share_to_square: share,
                        photo,
                        ..Default::default()
                    },
                }));
            }
            if let CampusWrite::Appeal(change) = &mut command {
                change.route = Some(ubaa_core::facade::ConnectionMode::Direct);
            }
            Ok(PreparedWrite {
                action_label: "办理".into(),
                command,
                target: "本机".into(),
                consequence: "提交".into(),
                conflicts: vec![],
                baseline: None,
            })
        }),
        submit: Box::new(move |account, generation, prepared| {
            assert_eq!((account, generation), ("甲", 1));
            let signal = signal.clone();
            let handler = handler.clone();
            Box::pin(async move {
                if let Some(signal) = signal {
                    signal.0.notify_one();
                    signal.1.notified().await;
                }
                let (value, date, share_link, extract_code) = stub_submit_payload(prepared.command);
                if handler(value) {
                    CampusOutcome::Applied {
                        id: "本机事项".into(),
                        date,
                        share_link,
                        extract_code,
                        created_file: None,
                    }
                } else {
                    CampusOutcome::Uncertain
                }
            })
        }),
    };
    CampusBackend::stub(stub)
}

fn stub_submit_payload(
    command: CampusWrite,
) -> (
    Value,
    Option<chrono::NaiveDate>,
    Option<String>,
    Option<String>,
) {
    match command {
        CampusWrite::Academic(action, target) => {
            (json!({"action":action,"target":target}), None, None, None)
        }
        CampusWrite::Booking(change) => (json!(change.space), None, None, None),
        CampusWrite::Scan(_) => (json!("scan"), None, None, None),
        CampusWrite::Appeal(change) => (json!([change.reaction, change.enabled]), None, None, None),
        CampusWrite::ExerciseAuto(_) | CampusWrite::Mail(_) => panic!(),
        CampusWrite::Exercise(input) => (
            json!({
                "kind": "exercise",
                "photo_name": input.request.photo.file_name,
                "photo_mime": input.request.photo.mime_type,
                "photo_len": input.request.photo.bytes.len(),
            }),
            None,
            None,
            None,
        ),
        CampusWrite::SpocSubmit(change) => (json!(change), None, None, None),
        CampusWrite::Files(change) => {
            let share_link = matches!(
                change.action,
                ubaa_tools::backend::FileAction::CreateShare
                    | ubaa_tools::backend::FileAction::UpdateShare
            )
            .then(|| "https://bhpan.buaa.edu.cn/link/fixture-share".into());
            let extract_code =
                matches!(change.action, ubaa_tools::backend::FileAction::UpdateShare)
                    .then(|| "a1b2".into());
            let mut value = json!(change);
            if let Some(settings) = change.settings {
                value["settings"] = json!({
                    "title": settings.title,
                    "limited_times": settings.limited_times,
                    "permissions": settings.permissions,
                    "expires_at": settings.expires_at,
                    "keep_password": settings.keep_password,
                    "has_password": !settings.password.expose_secret().is_empty()
                });
            }
            if let Some(print) = change.print_options {
                value["print_options"] = json!({
                    "color": print.color,
                    "paper": print.paper,
                    "duplex": print.duplex,
                    "copies": print.copies,
                    "pages": print.pages,
                });
            }
            (value, None, share_link, extract_code)
        }
        CampusWrite::Agenda(row) => (json!(row), None, None, None),
        CampusWrite::Renew(loan) => (
            json!({"loan":loan}),
            Some("2027-01-20".parse().unwrap()),
            None,
            None,
        ),
    }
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
        agenda: None,
        share_link: None,
        extract_code: None,
        created_file: None,
    }
}

pub fn action(key: &str, effect: &str) -> PreparedAction {
    PreparedAction {
        campus: None,
        canonical_object_key: key.into(),
        effect_key: effect.into(),
        route: "原路线".into(),
        confirmation: Confirmation {
            mail: None,
            file_write: None,
            action_label: "修改".into(),
            target: format!("本机目标{key}"),
            conflicts: vec!["冲突".into()],
            consequence: "修改".into(),
            tool: "example".into(),
            is_local: true,
            agenda: None,
        },
        file_pins: vec![],
        file_source: None,
        form_approved: None,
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
            Some("draft" | "fail" | "parallel" | "reauth" | "private" | "host" | "image") => (),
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
                "image" => {
                    use rig_core::message::{DocumentSourceKind, Image, ImageMediaType};
                    let mut result = ToolProjection::new(ToolOutput::ok(json!({"image_index":1})))?;
                    result.model_images.push(Image {
                        data: DocumentSourceKind::base64("iVBORw0KGgo="),
                        media_type: Some(ImageMediaType::PNG),
                        ..Image::default()
                    });
                    if invocation.arguments["unsafe"] == true {
                        result.model_view.data = Some(json!({"local_path":"本机路径"}));
                    }
                    return Ok(result);
                }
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
                OpaqueLocal::Object(LocalObject::Info),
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
                files: vec![],
                images: vec![],
                text: "测试".into(),
            },
            move |event| {
                if let AgentEvent::Need(ticket, request) = event {
                    assert!(handle.reply(ticket, need(request)));
                }
            },
        )
        .unwrap()
}

pub fn read_stub(
    read: impl Fn(
        &str,
        u64,
        ReadQuery,
    ) -> futures_util::future::BoxFuture<
        'static,
        ubaa_tools::backend::ReadResult<CampusFacts>,
    > + Send
    + Sync
    + 'static,
) -> CampusBackend {
    CampusBackend::stub(CampusStub {
        read: Box::new(read),
        prepare: Box::new(|_, _, _| panic!()),
        submit: Box::new(|_, _, _| panic!()),
    })
}
pub fn fake_reads(
    handler: impl Fn(ReadQuery) -> CampusFacts + Send + Sync + 'static,
) -> CampusBackend {
    read_stub(move |account, generation, query| {
        assert_eq!((account, generation), ("甲", 1));
        Box::pin(std::future::ready(Ok(handler(query))))
    })
}
pub fn backend(
    session: &AgentSession,
    handler: impl Fn(ReadQuery) -> CampusFacts + Send + Sync + 'static,
) {
    session.set_backend(fake_reads(handler), None);
}

pub(super) fn registry(campus: crate::agent::tools::Campus) -> ToolRegistry {
    let mut tools = ToolRegistry::default();
    crate::agent::tools::register_tools(&mut tools, campus);
    tools
}
pub(super) fn tool(name: &str, arguments: Value) -> ToolCall {
    ToolCall {
        name: name.into(),
        arguments,
    }
}
pub(super) async fn invoke(
    registry: &ToolRegistry,
    turn: &AgentTurn,
    name: &str,
    arguments: Value,
) -> Value {
    json!(registry.batch(&turn.ctx, vec![tool(name, arguments)]).await[0])
}
