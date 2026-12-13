use super::queries::{self, Open};
use rmcp::{
    ErrorData, RoleServer, ServerHandler, ServiceExt,
    model::{
        CallToolRequestParams, CallToolResponse, CallToolResult, Implementation, ListToolsResult,
        PaginatedRequestParams, ServerCapabilities, ServerConfig,
    },
    service::{QuitReason, RequestContext},
};
use std::{io::Write, path::Path, time::Duration};
use ubaa_core::facade::UbaaClient;
use ubaa_runtime::{Error, McpGrant, Session};

struct Server {
    session: Session,
    grant: McpGrant,
    open: Box<Open>,
    // 单进程只执行一个账号读取，避免并行打开多个会话客户端。
    reading: tokio::sync::Mutex<()>,
}
fn denied() -> ErrorData {
    ErrorData::internal_error("授权已失效或账号不可用", None)
}
impl Server {
    async fn check(&self) -> Result<(), ErrorData> {
        let current = self.session.mcp_grant().await.map_err(|_| denied())?;
        if current.as_ref() == Some(&self.grant) {
            Ok(())
        } else {
            Err(denied())
        }
    }
    async fn read(&self, request: CallToolRequestParams) -> Result<CallToolResponse, ErrorData> {
        let _serial = self.reading.lock().await;
        self.check().await?;
        let query = queries::query(&self.session, &self.grant.scope, &*self.open, request);
        tokio::pin!(query);
        // 只在读取期间核对撤销。等待网络时不持材料锁；丢弃查询会关闭客户端。
        let value = loop {
            tokio::select! {
                result = &mut query => break result?,
                () = tokio::time::sleep(Duration::from_secs(1)) => self.check().await?,
            }
        };
        let reply = CallToolResult::structured(value);
        self.check().await?;
        Ok(reply.into())
    }
}
impl ServerHandler for Server {
    fn get_info(&self) -> ServerConfig {
        ServerConfig::new(ServerCapabilities::builder().enable_tools().build())
            .with_server_info(Implementation::new("ubaa-cli", env!("CARGO_PKG_VERSION")))
    }
    async fn list_tools(
        &self,
        _: Option<PaginatedRequestParams>,
        _: RequestContext<RoleServer>,
    ) -> Result<ListToolsResult, ErrorData> {
        self.check().await?;
        Ok(ListToolsResult::with_all_items(queries::tools(
            &self.grant.scope,
        )))
    }
    async fn call_tool(
        &self,
        request: CallToolRequestParams,
        ctx: RequestContext<RoleServer>,
    ) -> Result<CallToolResponse, ErrorData> {
        let control = ubaa_command::CommandControl::default();
        tokio::select! {
            biased;
            () = ctx.ct.cancelled() => Err(denied()),
            result = control.run(Box::pin(self.read(request))) => {
                result.map_err(|_| ErrorData::internal_error("查询超时", None))?
            }
        }
    }
}

/// 只为启动时已授权的账号服务，不能用后续请求切换账号或取得更多权限。
pub async fn serve(
    session: Session,
    open: impl Fn(&Path) -> Result<UbaaClient, Error> + Send + Sync + 'static,
) -> i32 {
    let Ok(grant) = session.mcp_grant().await else {
        let _ = writeln!(std::io::stderr(), "无法核对当前账号的 MCP 授权。");
        return 7;
    };
    let Some(grant) = grant else {
        let _ = writeln!(
            std::io::stderr(),
            "未取得当前账号的 MCP 授权，请在本机终端核对 mcp status。"
        );
        return 3;
    };
    let server = Server {
        session,
        grant,
        open: Box::new(open),
        reading: tokio::sync::Mutex::new(()),
    };
    let Ok(service) = server.serve(rmcp::transport::stdio()).await else {
        return 7;
    };
    match service.waiting().await {
        Ok(QuitReason::Closed | QuitReason::Cancelled) => 0,
        _ => 7,
    }
}
