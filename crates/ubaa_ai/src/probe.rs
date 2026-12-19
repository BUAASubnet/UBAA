//! 主动检测只发送合成问题和无副作用的算术工具，不注册用户的对话或业务工具。
use crate::{
    AiError, Assistant,
    provider::{ProviderIssue, StreamMode},
};
use futures_util::StreamExt;
use rig_core::message::{AssistantContent, DocumentSourceKind, Image, ImageMediaType, UserContent};
use rig_core::{
    completion::{CompletionRequest, CompletionResponse, ToolDefinition},
    streaming::{Item, StreamEvent},
    tool::{Tool, ToolContext, ToolExecutionError},
};
use schemars::JsonSchema;
use serde::Deserialize;
#[cfg(test)]
mod tests;

const PIXEL: &str =
    "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII=";
const TEXT: &str = "请用两三句话解释地球为什么有四季。";
const TASK: &str = "请调用一次 sample_sum 工具计算 17 和 26 的和。";

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum Support {
    Supported,
    Unsupported,
    Unknown,
}

fn observed(result: Result<bool, ProviderIssue>) -> Support {
    match result {
        Ok(true) => Support::Supported,
        Err(ProviderIssue::Parameters) => Support::Unsupported,
        Ok(false) | Err(_) => Support::Unknown,
    }
}

/// 只有实际得到可见文本才返回。单段回答不能证明模型能增量输出。
#[derive(Debug)]
pub struct Capabilities<E = AiError> {
    pub streaming: Support,
    pub tools: Support,
    pub vision: Support,
    pub reasoning: Support,
    pub stream_failure: Option<E>,
    pub tool_failure: Option<E>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Operands {
    left: u8,
    right: u8,
}

struct Sum;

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
        std::future::ready(Ok(u16::from(args.left) + u16::from(args.right)))
    }
}

impl Assistant {
    /// 用户主动发起的连接测试。流式协议不兼容时单独验证普通文本，工具失败不会抹掉文本结果。
    /// # Errors
    /// 账号已失效，服务拒绝请求，或没有收到任何可见回答。
    pub async fn probe(&self) -> Result<Capabilities, AiError> {
        let report = self.probe_detailed().await?;
        Ok(Capabilities {
            streaming: report.streaming,
            tools: report.tools,
            vision: report.vision,
            reasoning: report.reasoning,
            stream_failure: report.stream_failure.map(Into::into),
            tool_failure: report.tool_failure.map(Into::into),
        })
    }

    /// 主动验证连接，返回不含服务端原文的分项诊断。只对合成问题尝试协议降级。
    /// # Errors
    /// 账号已失效、连接失败或未收到可见文字。
    pub async fn probe_detailed(&self) -> Result<Capabilities<ProviderIssue>, ProviderIssue> {
        self.check_account()?;
        let mode = self.provider.options.stream;
        let mut plain = mode == StreamMode::NonStreaming;
        let mut stream_failure = None;
        let mut reasoning = Support::Unknown;
        let streaming = match self.probe_text(!plain, &mut reasoning).await {
            Ok(true) => Support::Supported,
            Ok(false) => Support::Unknown,
            Err(error @ (ProviderIssue::Parameters | ProviderIssue::InvalidResponse))
                if mode == StreamMode::Auto =>
            {
                self.check_account()?;
                self.probe_text(false, &mut reasoning).await?;
                stream_failure = Some(error);
                plain = true;
                observed(Err(error))
            }
            Err(error) => return Err(error),
        };
        self.check_account()?;
        let result = self.probe_tool(!plain, &mut reasoning).await;
        self.check_account()?;
        let vision = self.probe_vision(!plain, &mut reasoning).await;
        self.check_account()?;
        self.provider.set_probed_streaming(!plain);
        Ok(Capabilities {
            streaming,
            stream_failure,
            tools: observed(result),
            vision: observed(vision),
            reasoning,
            tool_failure: result.err(),
        })
    }

    async fn probe_call(
        &self,
        request: CompletionRequest,
        streaming: bool,
        reasoning: &mut Support,
    ) -> Result<(CompletionResponse, usize), ProviderIssue> {
        let model = self.provider.model(&self.model, streaming);
        let classify = |e| ProviderIssue::from_provider(&e);
        let mut deltas = 0;
        let response = if streaming {
            let mut stream = model.stream(request).map_err(classify)?;
            while let Some(item) = stream.next().await {
                self.check_account()?;
                if let Item::Event(StreamEvent::Text { text, .. }) = item.map_err(classify)?
                    && !text.trim().is_empty()
                {
                    deltas += 1;
                }
            }
            stream.finish().await
        } else {
            model.call(request).await
        };
        self.check_account()?;
        let response = response.map_err(classify)?;
        if response
            .choice
            .iter()
            .any(|part| matches!(part, AssistantContent::Reasoning(_)))
        {
            *reasoning = Support::Supported;
        }
        Ok((response, deltas))
    }

    async fn probe_text(
        &self,
        streaming: bool,
        reasoning: &mut Support,
    ) -> Result<bool, ProviderIssue> {
        let (answer, deltas) = self
            .probe_call(CompletionRequest::new(TEXT), streaming, reasoning)
            .await?;
        if answer.text().trim().is_empty() {
            return Err(ProviderIssue::InvalidResponse);
        }
        Ok(deltas > 1)
    }

    async fn probe_vision(
        &self,
        streaming: bool,
        reasoning: &mut Support,
    ) -> Result<bool, ProviderIssue> {
        let image = Image {
            data: DocumentSourceKind::base64(PIXEL.to_owned()),
            media_type: Some(ImageMediaType::PNG),
            ..Image::default()
        };
        let request = CompletionRequest::new(vec![
            UserContent::text("图片中的像素是什么颜色？只回答颜色。"),
            UserContent::Image(image),
        ]);
        let (response, _) = self.probe_call(request, streaming, reasoning).await?;
        Ok(matches!(
            response.text().trim().trim_end_matches('。'),
            "黑" | "黑色" | "black" | "Black"
        ))
    }

    async fn probe_tool(
        &self,
        streaming: bool,
        reasoning: &mut Support,
    ) -> Result<bool, ProviderIssue> {
        let tool = Sum;
        let name = Sum::NAME
            .try_into()
            .map_err(|_| ProviderIssue::Configuration)?;
        let definition = ToolDefinition::new(name, tool.description(), tool.parameters());
        let (response, _) = self
            .probe_call(
                CompletionRequest::new(TASK).tool(definition),
                streaming,
                reasoning,
            )
            .await?;
        let mut calls = response.tool_calls();
        let Some(call) = calls.next() else {
            return Ok(false);
        };
        if calls.next().is_some() || call.function.name.as_str() != Sum::NAME {
            return Ok(false);
        }
        let args =
            serde_json::from_value(serde_json::Value::Object(call.function.arguments.clone()))
                .map_err(|_| ProviderIssue::InvalidResponse)?;
        Ok(tool.call(&mut ToolContext::new(), args).await.is_ok())
    }
}
