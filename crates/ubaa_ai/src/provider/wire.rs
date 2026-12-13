//! 只选择请求模式与生成参数。请求编码、整包和增量解码以及工具回放均由 Rig 处理。
use super::ProviderOptions;
use rig_core::{
    completion::CompletionRequest,
    error::EncodeError,
    message::ToolChoice,
    operation::Completion,
    providers::openai::wire as api,
    wire::{Descriptor, Encoded, Mode, Wire, WireFrame},
};

#[derive(Clone)]
pub(super) struct Chat {
    pub inner: api::Chat,
    pub options: ProviderOptions,
    pub streaming: bool,
}

impl Wire for Chat {
    type Op = Completion;
    type Payload = Encoded;
    type Frame = WireFrame;
    type Event = <api::Chat as Wire>::Event;
    type Decoder<'id> = <api::Chat as Wire>::Decoder<'id>;
    type Reassembler = <api::Chat as Wire>::Reassembler;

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
                self.inner.provider.dialect.quirks.rewrite,
                api::BodyRewrite::DeepSeek | api::BodyRewrite::Moonshot
            ) && matches!(request.tool_choice, Some(ToolChoice::Required))
            {
                request.tool_choice = Some(ToolChoice::Auto);
            }
        }
        request.max_tokens = request.max_tokens.or(self.options.max_output_tokens);
        request.options.reasoning = request.options.reasoning.or(self.options.reasoning);
        // 即使宿主订阅事件，整包模式也发普通 HTTP 请求。Rig 从整包生成同一套工具、文本和结束事件。
        self.inner
            .encode(request, if self.streaming { mode } else { Mode::Unary })
    }
}
