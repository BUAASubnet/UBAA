use crate::{
    command::CommandControl,
    ops::{self, OpError, OperationContext},
    session::{Error, Session},
};
use rmcp::{
    ErrorData, RoleServer, ServerHandler, ServiceExt,
    model::{
        CallToolRequestParams, CallToolResponse, CallToolResult, Implementation, ListToolsResult,
        PaginatedRequestParams, ServerCapabilities, ServerConfig, Tool, ToolAnnotations,
    },
    service::{QuitReason, RequestContext},
};
use serde_json::Value;
use std::{
    path::{Path, PathBuf},
    sync::{Arc, OnceLock},
};
use tokio::sync::OnceCell;
use ubaa_core::facade::UbaaClient;

struct Server {
    root: Option<PathBuf>,
    context: OnceCell<OperationContext>,
}

fn tools() -> Result<Vec<Tool>, ErrorData> {
    ops::catalog()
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
        let init = self.context.get_or_try_init(|| async {
            Session::desktop(self.root.as_deref(), || true)
                .await
                .map(OperationContext::new)
        });
        let context = control.run(init).await.map_err(OpError::from)??;
        let args = Value::Object(request.arguments.unwrap_or_default());
        let delivery = Arc::new(OnceLock::new());
        let bound = context
            .with_control(control)
            .with_delivery(delivery.clone());
        let result = ops::dispatch_json(Arc::new(bound), spec.id, args).await?;
        let response = tool_result(&result);
        // 序列化大型结果时另一宿主可能已切号。交付前仍以本次实际绑定的账号为准。
        if let Some(guard) = delivery.get().and_then(Session::guard)
            && guard.check().is_err()
        {
            if matches!(spec.kind, ops::OpKind::SchoolWrite | ops::OpKind::MailWrite) {
                return Err(ubaa_core::facade::UbaaError::outcome_unknown(
                    "账号已变化，写入结果未知，请先只读核对",
                )
                .into());
            }
            return Err(Error::Conflict.into());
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
