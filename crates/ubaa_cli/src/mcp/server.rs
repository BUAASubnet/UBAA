use crate::{
    command::CommandControl,
    ops::{self, OpError, OperationContext},
    session::{Error, Session},
};
use rmcp::{
    ErrorData, RoleServer, ServerHandler, ServiceExt,
    model::{
        CallToolRequestParams, CallToolResponse, CallToolResult, ContentBlock, Implementation,
        ListToolsResult, PaginatedRequestParams, ServerCapabilities, ServerConfig, Tool,
        ToolAnnotations,
    },
    service::{QuitReason, RequestContext},
};
use serde_json::Value;
use std::{
    path::{Path, PathBuf},
    sync::Arc,
    sync::OnceLock,
};
use tokio::sync::OnceCell;
use ubaa_core::facade::UbaaClient;

const INSTRUCTIONS: &str = "\
UBAA 提供北航校园服务。按任务查找 ubaa_ 工具。登录状态看 ubaa_auth_status 的 logged_in。\
登录用 ubaa_auth_login，统一认证密码和授权只在本机输入，勿在对话中索要。\
已登录但只读查询仍需认证时，可向 ubaa_auth_login 传 for_operation 指定原工具名，仅补验所需路线。\
仅在返回验证码图片时展示给用户，按 session_id、route 和 revision 提交用户回答。\
从列表或详情取业务 ID，勿猜编号。保留账号、日期、路线等关联条件，勿回显凭据。\
按需读取工具定义。支持 Code Mode 时，在客户端串联查询，筛选汇总 structuredContent.data，只返回必要字段。\
检查 isError 和 structuredContent.partialError，保留可用数据、错误与 meta.resolved_route。\
留意分页、complete 和缺失范围，结果不全时不能据此断言不存在。\
写入前核对目标、参数和影响，有预检先预检。仅在用户明确授权后提交一次，检查业务结果。\
若 outcome_unknown 为真或提交后失联，只查记录核实，勿自动重试。";

struct Server {
    root: Option<PathBuf>,
    context: OnceCell<OperationContext>,
}

fn tools() -> Result<Vec<Tool>, ErrorData> {
    ops::mcp_catalog()
        .iter()
        .map(|spec| {
            let (Value::Object(input), Value::Object(output)) =
                ((spec.input_schema)(), (spec.output_schema)())
            else {
                return Err(ErrorData::internal_error("工具架构必须为对象", None));
            };
            Ok(Tool::new(spec.mcp_name, spec.summary, input)
                .with_raw_output_schema(Arc::new(output))
                .with_annotations(
                    ToolAnnotations::new()
                        .read_only(spec.read_only_hint())
                        .destructive(spec.destructive)
                        .open_world(spec.kind.is_open_world()),
                ))
        })
        .collect()
}

impl Server {
    async fn execute(
        &self,
        request: CallToolRequestParams,
        control: CommandControl,
    ) -> Result<CallToolResult, OpError> {
        let spec =
            ops::find_by_mcp_name(&request.name).ok_or_else(|| OpError::invalid("未知工具"))?;
        let args = Value::Object(request.arguments.unwrap_or_default());
        if spec.id.starts_with("auth.") && args.get("password").is_some() {
            return Err(OpError::invalid(
                "统一认证密码只能在本机输入，请移除 password 参数",
            ));
        }
        let init = self.context.get_or_try_init(|| async {
            Session::desktop(self.root.as_deref(), || true)
                .await
                .map(OperationContext::new)
        });
        let context = control.run(init).await.map_err(OpError::from)??;
        let mut call = context.with_control(control);
        let images = Arc::new(OnceLock::new());
        call.captcha_images = Some(images.clone());
        let result = call.dispatch(spec, args).await?;
        let mut response = tool_result(&result);
        if let Some(pngs) = images.get() {
            response.content.extend(
                pngs.iter()
                    .map(|png| ContentBlock::image(png.clone(), "image/png")),
            );
        }
        Ok(response)
    }
}

fn tool_result<T: serde::Serialize>(result: &ops::OpSuccess<T>) -> CallToolResult {
    let payload = serde_json::json!(result);
    if result.partial_error.is_some() {
        CallToolResult::structured_error(payload)
    } else {
        CallToolResult::structured(payload)
    }
}

impl ServerHandler for Server {
    fn get_info(&self) -> ServerConfig {
        ServerConfig::new(ServerCapabilities::builder().enable_tools().build())
            .with_server_info(Implementation::new("ubaa-cli", env!("CARGO_PKG_VERSION")))
            .with_instructions(INSTRUCTIONS)
    }
    fn list_tools(
        &self,
        _: Option<PaginatedRequestParams>,
        _: RequestContext<RoleServer>,
    ) -> impl Future<Output = Result<ListToolsResult, ErrorData>> {
        std::future::ready(tools().map(ListToolsResult::with_all_items))
    }
    async fn call_tool(
        &self,
        request: CallToolRequestParams,
        ctx: RequestContext<RoleServer>,
    ) -> Result<CallToolResponse, ErrorData> {
        let control = CommandControl::default();
        let mut execute = Box::pin(self.execute(request, control.clone()));
        let result = tokio::select! {
            biased;
            () = ctx.ct.cancelled() => {
                control.cancel();
                execute.await
            }
            result = &mut execute => result,
        };
        Ok(result
            .unwrap_or_else(|error| CallToolResult::structured_error(serde_json::json!(error)))
            .into())
    }
}

pub async fn serve(
    session: Session,
    open: impl Fn(&Path) -> Result<UbaaClient, Error> + Send + Sync + 'static,
) -> i32 {
    run(Server {
        root: None,
        context: OnceCell::new_with(Some(OperationContext::with_factory(session, open))),
    })
    .await
}

pub(crate) async fn desktop(root: Option<PathBuf>) -> i32 {
    run(Server {
        root,
        context: OnceCell::new(),
    })
    .await
}
async fn run(server: Server) -> i32 {
    let Ok(service) = server.serve(rmcp::transport::stdio()).await else {
        return 7;
    };
    match service.waiting().await {
        Ok(QuitReason::Closed | QuitReason::Cancelled) => 0,
        _ => 7,
    }
}

#[cfg(test)]
#[path = "tests.rs"]
mod tests;
