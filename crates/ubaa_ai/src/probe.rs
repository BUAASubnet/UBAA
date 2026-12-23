//! 主动检测只发送合成问题和无副作用的算术工具，不注册用户的对话或业务工具。
use crate::{
    AiError, Assistant,
    provider::{
        Dialect, ProtocolFamily, ProviderIssue, ProviderOptions, StreamMode, candidate_protocols,
    },
};
use futures_util::StreamExt;
#[cfg(test)]
use rig_core::http_client::HttpClientExt;
use rig_core::message::{AssistantContent, DocumentSourceKind, Image, ImageMediaType, UserContent};
use rig_core::{
    completion::{CompletionRequest, CompletionResponse, ToolDefinition},
    streaming::{Item, StreamEvent},
    tool::{Tool, ToolContext, ToolExecutionError},
};
use schemars::JsonSchema;
use serde::Deserialize;
use ubaa_core::facade::AccountFence;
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

/// 自动协议探测结果，附带最终选定的协议与流式降级标志。
#[derive(Debug)]
pub struct AutoProbeReport<E = AiError> {
    pub protocol: ProtocolFamily,
    pub non_streaming: bool,
    pub capabilities: Capabilities<E>,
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
    /// 自动探测最优协议并完成能力检测：
    /// URL 显式指明协议时直达，其余通用地址一律优先试 `OpenAI Responses`，
    /// 仅当文本与工具调用均可用时锁定 Responses，否则自动回落 `OpenAI Chat` 等后续协议。
    /// # Errors
    /// 账号已失效、参数非法，或所有候选协议均无法正常连接并返回有效响应。
    pub async fn probe_auto(
        base_url: &str,
        model: &str,
        key: String,
        options: ProviderOptions,
        explicit_protocol: bool,
        account: Option<AccountFence>,
    ) -> Result<AutoProbeReport<ProviderIssue>, ProviderIssue> {
        Self::probe_auto_with(
            base_url,
            model,
            key,
            options,
            explicit_protocol,
            account,
            |url, m, k, opts| Self::with_options(url, m, k, opts),
        )
        .await
    }

    #[cfg(test)]
    pub(crate) async fn probe_auto_with_http<H: HttpClientExt + Clone + 'static>(
        base_url: &str,
        model: &str,
        key: String,
        options: ProviderOptions,
        explicit_protocol: bool,
        http: H,
    ) -> Result<AutoProbeReport<ProviderIssue>, ProviderIssue> {
        Self::probe_auto_with(
            base_url,
            model,
            key,
            options,
            explicit_protocol,
            None,
            move |url, m, k, opts| Self::configured(url, m, k, opts, http.clone()),
        )
        .await
    }

    async fn probe_auto_with<F>(
        base_url: &str,
        model: &str,
        key: String,
        options: ProviderOptions,
        explicit_protocol: bool,
        account: Option<AccountFence>,
        mut build: F,
    ) -> Result<AutoProbeReport<ProviderIssue>, ProviderIssue>
    where
        F: FnMut(&str, &str, String, ProviderOptions) -> Result<Self, AiError>,
    {
        let candidates = if explicit_protocol {
            vec![options.protocol]
        } else {
            candidate_protocols(base_url)
        };
        if candidates.len() == 1 {
            let protocol = candidates[0];
            let mut opts = options;
            opts.protocol = protocol;
            if protocol != ProtocolFamily::OpenAiChat {
                opts.dialect = Dialect::Auto;
            }
            let mut assistant = build(base_url, model, key, opts)?;
            if let Some(fence) = account {
                assistant.bind_account(fence);
            }
            let capabilities = assistant.probe_fast().await?;
            return Ok(AutoProbeReport {
                protocol,
                non_streaming: !assistant.uses_streaming(),
                capabilities,
            });
        }

        let mut fallback: Option<AutoProbeReport<ProviderIssue>> = None;
        let mut last_err = ProviderIssue::Endpoint;
        for protocol in candidates {
            let mut opts = options;
            opts.protocol = protocol;
            if protocol != ProtocolFamily::OpenAiChat {
                opts.dialect = Dialect::Auto;
            }
            let mut assistant = match build(base_url, model, key.clone(), opts) {
                Ok(ai) => ai,
                Err(error) => return Err(ProviderIssue::from(error)),
            };
            if let Some(fence) = account.clone() {
                assistant.bind_account(fence);
            }
            match assistant.probe_fast().await {
                Ok(capabilities) => {
                    let report = AutoProbeReport {
                        protocol,
                        non_streaming: !assistant.uses_streaming(),
                        capabilities,
                    };
                    if report.capabilities.tools == Support::Supported {
                        return Ok(report);
                    }
                    if fallback.is_none() {
                        fallback = Some(report);
                    }
                }
                Err(error) => {
                    if matches!(
                        error,
                        ProviderIssue::Configuration
                            | ProviderIssue::SensitiveInput
                            | ProviderIssue::Cancelled
                            | ProviderIssue::RateLimited
                    ) {
                        return Err(error);
                    }
                    last_err = error;
                }
            }
        }
        fallback.ok_or(last_err)
    }

    /// 极速能力探测：先用单次带工具的流式请求验证连通与工具调用，再并发验证流式增量与视觉。
    async fn probe_fast(&self) -> Result<Capabilities<ProviderIssue>, ProviderIssue> {
        self.check_account()?;
        let mode = self.provider.options.stream;
        let mut plain = mode == StreamMode::NonStreaming;
        let mut stream_failure = None;
        let mut reasoning = Support::Unknown;

        // 第一步：优先尝试单次 tool 探测；若流式报参数/响应错且处于 Auto 模式，降级普通模式。
        let (tool_result, tool_deltas) =
            match self.probe_tool_with_deltas(!plain, &mut reasoning).await {
                Ok((called, deltas)) => (Ok(called), deltas),
                Err(error @ (ProviderIssue::Parameters | ProviderIssue::InvalidResponse))
                    if mode == StreamMode::Auto && !plain =>
                {
                    self.check_account()?;
                    match self.probe_tool_with_deltas(false, &mut reasoning).await {
                        Ok((called, deltas)) => {
                            stream_failure = Some(error);
                            plain = true;
                            (Ok(called), deltas)
                        }
                        Err(plain_err) => {
                            // 工具本身不被支持时，退回纯文本验证连通性。
                            return self
                                .probe_text_and_vision_after_tool_error(plain_err, &mut reasoning)
                                .await;
                        }
                    }
                }
                Err(error @ ProviderIssue::Parameters) => {
                    // 可能是端点不支持 tools 参数（例如仅聊天模型），退回纯文本验证连通性。
                    return self
                        .probe_text_and_vision_after_tool_error(error, &mut reasoning)
                        .await;
                }
                Err(error) => return Err(error),
            };

        self.check_account()?;
        // 第二步：并发检测视觉；若刚才单次工具调用未观测到多段文本增量且仍在流式模式，并发补测流式增量。
        let (text_res, vision_res) = if !plain && tool_deltas <= 1 {
            let mut r_text = Support::Unknown;
            let mut r_vis = Support::Unknown;
            let (t, v) = tokio::join!(
                self.probe_text(true, &mut r_text),
                self.probe_vision(true, &mut r_vis)
            );
            if r_text == Support::Supported || r_vis == Support::Supported {
                reasoning = Support::Supported;
            }
            (Some(t), v)
        } else {
            let v = self.probe_vision(!plain, &mut reasoning).await;
            (None, v)
        };
        self.check_account()?;
        self.provider.set_probed_streaming(!plain);

        let streaming = if plain {
            observed(Err(stream_failure.unwrap_or(ProviderIssue::Parameters)))
        } else if tool_deltas > 1 {
            Support::Supported
        } else {
            match text_res {
                Some(Ok(true)) => Support::Supported,
                Some(Err(error @ (ProviderIssue::Parameters | ProviderIssue::InvalidResponse)))
                    if mode == StreamMode::Auto =>
                {
                    stream_failure = Some(error);
                    self.provider.set_probed_streaming(false);
                    observed(Err(error))
                }
                _ => Support::Unknown,
            }
        };

        Ok(Capabilities {
            streaming,
            stream_failure,
            tools: observed(tool_result),
            vision: observed(vision_res),
            reasoning,
            tool_failure: tool_result.err(),
        })
    }

    async fn probe_text_and_vision_after_tool_error(
        &self,
        tool_error: ProviderIssue,
        reasoning: &mut Support,
    ) -> Result<Capabilities<ProviderIssue>, ProviderIssue> {
        let mode = self.provider.options.stream;
        let mut plain = mode == StreamMode::NonStreaming;
        let mut stream_failure = None;
        let streaming = match self.probe_text(!plain, reasoning).await {
            Ok(true) => Support::Supported,
            Ok(false) => Support::Unknown,
            Err(error @ (ProviderIssue::Parameters | ProviderIssue::InvalidResponse))
                if mode == StreamMode::Auto =>
            {
                self.check_account()?;
                self.probe_text(false, reasoning).await?;
                stream_failure = Some(error);
                plain = true;
                observed(Err(error))
            }
            Err(error) => return Err(error),
        };
        self.check_account()?;
        let vision = self.probe_vision(!plain, reasoning).await;
        self.check_account()?;
        self.provider.set_probed_streaming(!plain);
        Ok(Capabilities {
            streaming,
            stream_failure,
            tools: observed(Err(tool_error)),
            vision: observed(vision),
            reasoning: *reasoning,
            tool_failure: Some(tool_error),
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
        self.probe_tool_with_deltas(streaming, reasoning)
            .await
            .map(|(called, _)| called)
    }

    async fn probe_tool_with_deltas(
        &self,
        streaming: bool,
        reasoning: &mut Support,
    ) -> Result<(bool, usize), ProviderIssue> {
        let tool = Sum;
        let name = Sum::NAME
            .try_into()
            .map_err(|_| ProviderIssue::Configuration)?;
        let definition = ToolDefinition::new(name, tool.description(), tool.parameters());
        let (response, deltas) = self
            .probe_call(
                CompletionRequest::new(TASK).tool(definition),
                streaming,
                reasoning,
            )
            .await?;
        let mut calls = response.tool_calls();
        let Some(call) = calls.next() else {
            return Ok((false, deltas));
        };
        if calls.next().is_some() || call.function.name.as_str() != Sum::NAME {
            return Ok((false, deltas));
        }
        let args =
            serde_json::from_value(serde_json::Value::Object(call.function.arguments.clone()))
                .map_err(|_| ProviderIssue::InvalidResponse)?;
        Ok((
            tool.call(&mut ToolContext::new(), args).await.is_ok(),
            deltas,
        ))
    }
}
