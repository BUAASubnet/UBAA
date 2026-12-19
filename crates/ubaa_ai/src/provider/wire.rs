//! 只选择请求模式与生成参数。请求编码、整包和增量解码以及工具回放均由 Rig 处理。
use super::{ProtocolFamily, ProviderOptions};
use rig_core::{
    DynModel, Model,
    wire::{Body, Secret},
};
use rig_core::{
    completion::CompletionRequest,
    error::EncodeError,
    message::ToolChoice,
    operation::Completion,
    providers::openai::wire as api,
    wire::{Descriptor, Encoded, Mode, Wire, WireFrame},
};

#[derive(Clone)]
struct Guarded<Inner> {
    inner: Inner,
    key: Secret,
    chat: Option<api::BodyRewrite>,
    pub options: ProviderOptions,
    pub streaming: bool,
}

pub(super) fn wrap<Inner: Wire<Op = Completion, Payload = Encoded, Frame = WireFrame>>(
    model: Model<Inner>,
    options: ProviderOptions,
    streaming: bool,
    chat: Option<api::BodyRewrite>,
    key: &Secret,
) -> DynModel<Completion> {
    Model::new(
        Guarded {
            inner: model.wire,
            options,
            streaming,
            chat,
            key: key.clone(),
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
        crate::privacy::outbound(&request, self.key.expose()).map_err(EncodeError::request)?;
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
        request.max_tokens = request
            .max_tokens
            .or(self.options.max_output_tokens)
            .or((self.options.protocol == ProtocolFamily::Anthropic).then_some(4096));
        request.options.reasoning = request.options.reasoning.or(self.options.reasoning);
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
