//! 只选择请求模式与生成参数。请求编码、整包和增量解码以及工具回放均由 Rig 处理。
use super::{ProviderOptions, WebSearchMode};
use rig_core::{DynModel, Model, wire::Body};
use rig_core::{
    completion::{CompletionRequest, OnUnsupported, ProviderToolDefinition},
    error::EncodeError,
    message::ToolChoice,
    operation::Completion,
    providers::openai::wire as api,
    wire::{Descriptor, Encoded, Mode, Wire, WireFrame},
};

#[derive(Clone)]
struct Guarded<Inner> {
    inner: Inner,
    chat: Option<api::BodyRewrite>,
    pub options: ProviderOptions,
    pub streaming: bool,
    pub native_search: Option<WebSearchMode>,
}

pub(super) fn wrap<Inner: Wire<Op = Completion, Payload = Encoded, Frame = WireFrame>>(
    model: Model<Inner>,
    options: ProviderOptions,
    streaming: bool,
    chat: Option<api::BodyRewrite>,
    native_search: Option<WebSearchMode>,
) -> DynModel<Completion> {
    Model::new(
        Guarded {
            inner: model.wire,
            options,
            streaming,
            chat,
            native_search,
        },
        model.transport,
    )
    .erase()
}

impl<Inner: Wire<Op = Completion, Payload = Encoded, Frame = WireFrame>> Wire for Guarded<Inner> {
    type Op = Completion;
    type Payload = Encoded;
    type Frame = WireFrame;
    type Event = Inner::Event;
    type Decoder<'id> = Inner::Decoder<'id>;
    type Reassembler = Inner::Reassembler;

    fn describe(&self) -> Descriptor<'_> {
        self.inner.describe()
    }

    fn decoder<'id>(&self) -> Self::Decoder<'id> {
        self.inner.decoder()
    }

    fn encode(&self, mut request: CompletionRequest, mode: Mode) -> Result<Encoded, EncodeError> {
        if !request.tools.is_empty() {
            request.temperature = request.temperature.or(self.options.tool_temperature);
            if matches!(
                self.chat,
                Some(api::BodyRewrite::DeepSeek | api::BodyRewrite::Moonshot)
            ) && matches!(request.tool_choice, Some(ToolChoice::Required))
            {
                request.tool_choice = Some(ToolChoice::Auto);
            }
        }
        if !matches!(request.tool_choice, Some(ToolChoice::None))
            && let Some(search) = self.native_search
        {
            request = attach_native_web_search(request, search);
        }
        request.max_tokens = request.max_tokens.or(self.options.output_limit());
        if request.options.reasoning.is_none()
            && let Some(reasoning) = self.options.reasoning
        {
            request.options.reasoning = Some(reasoning);
            request.options.on_unsupported = request
                .options
                .on_unsupported
                .or(Some(OnUnsupported::Ignore));
        }
        // 即使宿主订阅事件，整包模式也发普通 HTTP 请求。Rig 从整包生成同一套工具、文本和结束事件。
        let mut encoded = self
            .inner
            .encode(request, if self.streaming { mode } else { Mode::Unary })?;
        if self.chat.is_some()
            && let Body::Bytes(bytes) = encoded.request.body_mut()
        {
            rewrite_chat(bytes, self.options).map_err(EncodeError::request)?;
        }
        Ok(encoded)
    }
    fn reassembler(&self) -> Self::Reassembler {
        self.inner.reassembler()
    }
}

fn attach_native_web_search(
    mut request: CompletionRequest,
    mode: WebSearchMode,
) -> CompletionRequest {
    match mode {
        WebSearchMode::ResponsesWebSearch => {
            request.provider_tool(ProviderToolDefinition::new("web_search"))
        }
        WebSearchMode::AnthropicWebSearch => request.provider_tool(
            ProviderToolDefinition::new("web_search_20250305")
                .with_config("name", serde_json::json!("web_search")),
        ),
        WebSearchMode::GeminiGoogleSearch => {
            let mut params = match request.additional_params.take() {
                Some(serde_json::Value::Object(map)) => map,
                _ => serde_json::Map::new(),
            };
            let entry = serde_json::json!({"googleSearch": {}});
            match params.get_mut("tools") {
                Some(serde_json::Value::Array(arr)) => arr.push(entry),
                _ => {
                    params.insert("tools".to_owned(), serde_json::Value::Array(vec![entry]));
                }
            }
            request.additional_params = Some(serde_json::Value::Object(params));
            request
        }
        WebSearchMode::Off | WebSearchMode::DeepSeekToolsApi => request,
    }
}

fn rewrite_chat(bytes: &mut Vec<u8>, options: ProviderOptions) -> serde_json::Result<()> {
    let mut body: serde_json::Value = serde_json::from_slice(bytes)?;
    if !options.stream_options
        && let Some(fields) = body.as_object_mut()
    {
        fields.remove("stream_options");
    }
    if options.system_as_text
        && let Some(messages) = body["messages"].as_array_mut()
    {
        for message in messages {
            if message["role"] == "system"
                && let Some([part]) = message["content"].as_array_mut().map(Vec::as_mut_slice)
                && part["type"] == "text"
                && part["text"].is_string()
            {
                message["content"] = part["text"].take();
            }
        }
    }
    *bytes = serde_json::to_vec(&body)?;
    Ok(())
}
