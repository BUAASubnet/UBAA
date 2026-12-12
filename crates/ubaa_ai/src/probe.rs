//! 主动检测只发送合成问题和无副作用的算术工具，不注册用户的对话或业务工具。
use crate::{AiError, Assistant};
use futures_util::StreamExt;
use rig_agent::{
    AgentBuilder,
    agent::MultiTurnStreamItem,
    streaming::{Item, StreamEvent},
};
use rig_core::{
    completion::{CompletionRequest, ToolDefinition},
    tool::{Tool, ToolContext, ToolExecutionError},
};
use schemars::JsonSchema;
use serde::Deserialize;
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

#[cfg(test)]
mod tests;

const TEXT: &str = "请用两三句话解释地球为什么有四季。";
const TASK: &str = "请调用一次 sample_sum 工具计算 17 和 26 的和。";

/// 只有实际得到可见文本才返回。单段回答不能证明模型能增量输出。
#[derive(Debug)]
pub struct Capabilities {
    pub streaming: bool,
    pub tools: bool,
    pub stream_failure: Option<AiError>,
    pub tool_failure: Option<AiError>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Operands {
    left: u8,
    right: u8,
}

#[derive(Clone, Default)]
struct Sum(Arc<AtomicBool>);

impl Tool for Sum {
    const NAME: &'static str = "sample_sum";
    type Args = Operands;
    type Output = u16;
    type Error = ToolExecutionError;
    fn description(&self) -> String {
        "在本机计算两个非负整数之和。".into()
    }
    fn parameters(&self) -> serde_json::Value {
        schemars::schema_for!(Operands).to_value()
    }
    fn call(
        &self,
        _: &mut ToolContext,
        args: Operands,
    ) -> impl Future<Output = Result<u16, ToolExecutionError>> + Send {
        if !matches!((args.left, args.right), (17, 26) | (26, 17)) {
            return std::future::ready(Err(ToolExecutionError::invalid_args("参数与本次检测不符")));
        }
        self.0.store(true, Ordering::Relaxed);
        std::future::ready(Ok(u16::from(args.left) + u16::from(args.right)))
    }
}

impl Assistant {
    /// 用户主动发起的连接测试。流式协议不兼容时单独验证普通文本，工具失败不会抹掉文本结果。
    /// # Errors
    /// 账号已失效，服务拒绝请求，或没有收到任何可见回答。
    pub async fn probe(&self) -> Result<Capabilities, AiError> {
        self.check_account()?;
        let streamed = self.probe_stream(None).await;
        self.check_account()?;
        let (streaming, stream_failure) = match streamed {
            Ok(incremental) => (incremental, None),
            Err(e @ (AiError::Authentication | AiError::RateLimited | AiError::Cancelled)) => {
                return Err(e);
            }
            Err(error) => {
                let answer = self
                    .provider
                    .chat(&self.model)
                    .call(CompletionRequest::new(TEXT))
                    .await
                    .map_err(|e| {
                        AiError::response(e.provider_response_status().map(|s| s.as_u16()))
                    })?;
                self.check_account()?;
                if answer.text().trim().is_empty() {
                    return Err(AiError::InvalidResponse);
                }
                (false, Some(error))
            }
        };
        let result = if stream_failure.is_some() {
            self.probe_plain_tool().await
        } else {
            self.probe_stream(Some(Sum::default())).await
        };
        self.check_account()?;
        Ok(Capabilities {
            streaming,
            stream_failure,
            tools: matches!(result, Ok(true)),
            tool_failure: result.err(),
        })
    }

    async fn probe_stream(&self, tool: Option<Sum>) -> Result<bool, AiError> {
        let mut builder = AgentBuilder::new(self.provider.chat(&self.model));
        if let Some(add) = &tool {
            builder = builder.tool(add.clone());
        }
        let agent = builder.default_max_turns(1).build();
        let mut stream = agent
            .prompt(if tool.is_some() { TASK } else { TEXT })
            .stream();
        let mut deltas = 0;
        while let Some(item) = stream.next().await {
            self.check_account()?;
            let item = item.map_err(|e| {
                e.provider_response_status()
                    .map_or(AiError::InvalidResponse, |s| {
                        AiError::response(Some(s.as_u16()))
                    })
            })?;
            match item {
                MultiTurnStreamItem::StreamAssistantItem(Item::Event(StreamEvent::Text {
                    text,
                    ..
                })) if !text.trim().is_empty() => deltas += 1,
                MultiTurnStreamItem::ToolResult { .. } => {
                    return Ok(tool.is_some_and(|add| add.0.load(Ordering::Relaxed)));
                }
                MultiTurnStreamItem::FinalResponse(answer) => {
                    if tool.is_some() {
                        return Ok(false);
                    }
                    if answer.output().trim().is_empty() {
                        return Err(AiError::InvalidResponse);
                    }
                    return Ok(deltas > 1);
                }
                _ => {}
            }
        }
        Err(AiError::InvalidResponse)
    }

    async fn probe_plain_tool(&self) -> Result<bool, AiError> {
        let tool = Sum::default();
        let name = Sum::NAME.try_into().map_err(|_| AiError::Configuration)?;
        let definition = ToolDefinition::new(name, tool.description(), tool.parameters());
        let response = self
            .provider
            .chat(&self.model)
            .call(CompletionRequest::new(TASK).tool(definition))
            .await
            .map_err(|e| AiError::response(e.provider_response_status().map(|s| s.as_u16())))?;
        self.check_account()?;
        let mut calls = response.tool_calls();
        let Some(call) = calls.next() else {
            return Ok(false);
        };
        if calls.next().is_some() || call.function.name.as_str() != Sum::NAME {
            return Ok(false);
        }
        let args =
            serde_json::from_value(serde_json::Value::Object(call.function.arguments.clone()))
                .map_err(|_| AiError::InvalidResponse)?;
        Ok(tool.call(&mut ToolContext::new(), args).await.is_ok())
    }
}
