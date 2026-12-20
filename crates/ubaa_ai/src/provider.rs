//! 单个模型连接的方言、传输和解码设置。凭据只交给 Rig，不进入可展示的配置。
mod diagnostic;
mod extraction;
mod wire;

pub use diagnostic::ProviderIssue;
pub(crate) use extraction::{extract, extraction_error};
pub use rig_core::completion::{Effort, Reasoning};

use crate::{AiError, Assistant, privacy};
use rig_core::{
    DynModel,
    http_client::HttpClientExt,
    operation::Completion,
    providers::openai::{OpenAI, OpenAIConfig, wire as api},
    providers::{
        anthropic::{Anthropic, AnthropicConfig},
        gemini::{Gemini, GeminiConfig},
    },
};
use std::{
    sync::{
        Arc,
        atomic::{AtomicBool, Ordering},
    },
    time::Duration,
};
use url::Url;

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum ProtocolFamily {
    #[default]
    OpenAiChat,
    OpenAiResponses,
    Anthropic,
    Gemini,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum Dialect {
    #[default]
    Auto,
    OpenAi,
    DeepSeek,
    Moonshot,
    OpenRouter,
    Ollama,
}

impl Dialect {
    fn resolve(self, host: &str) -> api::Dialect {
        let dialect = match self {
            Self::Auto => match host {
                "api.deepseek.com" => Self::DeepSeek,
                "api.moonshot.cn" | "api.moonshot.ai" => Self::Moonshot,
                "openrouter.ai" => Self::OpenRouter,
                _ => Self::OpenAi,
            },
            Self::OpenAi | Self::DeepSeek | Self::Moonshot | Self::OpenRouter | Self::Ollama => {
                self
            }
        };
        match dialect {
            Self::DeepSeek => api::DEEPSEEK,
            Self::Moonshot if host == "api.moonshot.cn" => api::MOONSHOT_CHINA,
            Self::Moonshot => api::MOONSHOT,
            Self::OpenRouter => api::OPENROUTER,
            Self::Ollama => api::OLLAMA,
            Self::OpenAi | Self::Auto => api::OPENAI,
        }
    }
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub enum StreamMode {
    /// 默认流式。只有主动探测确认普通请求可用，才切换同一连接的后续请求。
    #[default]
    Auto,
    Streaming,
    NonStreaming,
}

#[derive(Clone, Copy, Debug)]
pub struct ProviderOptions {
    pub protocol: ProtocolFamily,
    pub dialect: Dialect,
    pub stream: StreamMode,
    /// 把只有一个文本块的系统提示转换为字符串。
    pub system_as_text: bool,
    /// 为 false 时移除流式请求的附加参数。为 true 时遵循方言默认值。
    pub stream_options: bool,
    /// 仅用于有工具的请求和结构化提取。为 None 时沿用提供方默认值。
    pub tool_temperature: Option<f64>,
    pub max_output_tokens: Option<u64>,
    /// 使用 Rig 支持的思考强度或预算。不同方言支持的取值不同。
    pub reasoning: Option<Reasoning>,
}

impl ProviderOptions {
    pub(crate) fn output_limit(self) -> Option<u64> {
        self.max_output_tokens
            .or((self.protocol == ProtocolFamily::Anthropic).then_some(8192))
    }
}

impl Default for ProviderOptions {
    fn default() -> Self {
        Self {
            protocol: ProtocolFamily::OpenAiChat,
            dialect: Dialect::Auto,
            stream: StreamMode::Auto,
            system_as_text: true,
            stream_options: true,
            tool_temperature: Some(0.1),
            max_output_tokens: None,
            reasoning: None,
        }
    }
}

#[derive(Clone)]
pub(crate) struct Client {
    inner: Backend,
    pub(crate) options: ProviderOptions,
    plain: Arc<AtomicBool>,
}

#[derive(Clone)]
enum Backend {
    Chat(OpenAI),
    Responses(OpenAI),
    Anthropic(Anthropic),
    Gemini(Gemini),
}

fn endpoint(address: &str, protocol: ProtocolFamily) -> Result<(Url, bool), AiError> {
    let address = address.trim();
    let authority = address
        .split_once("://")
        .and_then(|(_, tail)| tail.split('/').next())
        .ok_or(AiError::Configuration)?;
    if authority.is_empty()
        || authority.contains(['@', '%'])
        || authority.ends_with(':')
        || address.contains(['\\', ' '])
        || address.chars().any(char::is_control)
    {
        return Err(AiError::Configuration);
    }
    let mut url = Url::parse(address).map_err(|_| AiError::Configuration)?;
    let local = matches!(url.host_str(), Some("localhost" | "127.0.0.1"));
    if url.port() == Some(0)
        || (url.scheme() != "https" && !(local && url.scheme() == "http"))
        || !url.username().is_empty()
        || url.password().is_some()
        || url.query().is_some()
        || url.fragment().is_some()
    {
        return Err(AiError::Configuration);
    }
    let path = url.path().trim_end_matches('/');
    let path = match protocol {
        ProtocolFamily::OpenAiChat => path.strip_suffix("/chat/completions").unwrap_or(path),
        ProtocolFamily::OpenAiResponses => path.strip_suffix("/responses").unwrap_or(path),
        ProtocolFamily::Anthropic => path
            .strip_suffix("/v1/messages")
            .or_else(|| path.strip_suffix("/messages"))
            .or_else(|| path.strip_suffix("/v1"))
            .unwrap_or(path),
        ProtocolFamily::Gemini => path.split_once("/v1beta/").map_or_else(
            || path.strip_suffix("/v1beta").unwrap_or(path),
            |(base, _)| base,
        ),
    }
    .to_owned();
    url.set_path(&path);
    if path.is_empty()
        && matches!(
            protocol,
            ProtocolFamily::OpenAiChat | ProtocolFamily::OpenAiResponses
        )
    {
        url.set_path(
            if protocol == ProtocolFamily::OpenAiChat && url.host_str() == Some("openrouter.ai") {
                "/api/v1"
            } else {
                "/v1"
            },
        );
    }
    Ok((url, local))
}

fn network(address: &str, protocol: ProtocolFamily) -> Result<rig_reqwest::ReqwestClient, AiError> {
    #[cfg(feature = "ux-sim")]
    if !address
        .strip_prefix("http://127.0.0.1:")
        .is_some_and(|port| {
            port.parse::<u16>()
                .is_ok_and(|n| n != 0 && n.to_string() == port)
        })
    {
        return Err(AiError::Configuration);
    }
    let (_, local) = endpoint(address, protocol)?;
    let client = reqwest::Client::builder();
    let client = if local { client.no_proxy() } else { client };
    client
        .redirect(reqwest::redirect::Policy::none())
        .retry(reqwest::retry::never())
        .connect_timeout(Duration::from_secs(10))
        .read_timeout(Duration::from_secs(120))
        .build()
        .map(rig_reqwest::ReqwestClient::from)
        .map_err(|_| AiError::Unavailable)
}

impl Client {
    fn connect(
        address: &str,
        key: String,
        options: ProviderOptions,
        http: impl HttpClientExt + 'static,
    ) -> Result<Self, AiError> {
        let (url, local) = endpoint(address, options.protocol)?;
        if (!local && key.trim().is_empty())
            || options.max_output_tokens == Some(0)
            || options
                .tool_temperature
                .is_some_and(|t| !t.is_finite() || t < 0.0)
        {
            return Err(AiError::Configuration);
        }
        let base = url.as_str().trim_end_matches('/');
        let dialect = options
            .dialect
            .resolve(url.host_str().ok_or(AiError::Configuration)?);
        let key = if key.len() == key.trim().len() {
            key
        } else {
            key.trim().to_owned()
        };
        let http = privacy::guard(http);
        let inner = match options.protocol {
            ProtocolFamily::Anthropic => {
                Backend::Anthropic(AnthropicConfig::new(key).with_base_url(base).connect(http))
            }
            ProtocolFamily::Gemini => {
                Backend::Gemini(GeminiConfig::new(key).with_base_url(base).connect(http))
            }
            ProtocolFamily::OpenAiChat | ProtocolFamily::OpenAiResponses => {
                let chat = options.protocol == ProtocolFamily::OpenAiChat;
                let mut config =
                    OpenAIConfig::with_key(if chat { &dialect } else { &api::OPENAI }, key)
                        .with_base_url(base);
                if local {
                    config = config.with_auth(api::Auth::OptionalBearer);
                }
                if chat {
                    Backend::Chat(config.connect(http))
                } else {
                    Backend::Responses(config.connect(http))
                }
            }
        };
        Ok(Self {
            inner,
            options,
            plain: Arc::new(AtomicBool::new(options.stream == StreamMode::NonStreaming)),
        })
    }

    pub(crate) fn chat(&self, model: &str) -> DynModel<Completion> {
        self.model(model, !self.plain.load(Ordering::Relaxed))
    }

    pub(crate) fn model(&self, model: &str, streaming: bool) -> DynModel<Completion> {
        let options = self.options;
        match &self.inner {
            Backend::Chat(client) => wire::wrap(
                client.chat(model),
                options,
                streaming,
                Some(client.config().dialect.quirks.rewrite),
                &client.config().api_key,
            ),
            Backend::Responses(client) => wire::wrap(
                client.responses(model),
                options,
                streaming,
                None,
                &client.config().api_key,
            ),
            Backend::Anthropic(client) => {
                let mut model = client.completion(model);
                if client.config().base_url == "https://api.anthropic.com" {
                    model.wire = model.wire.with_prompt_caching();
                }
                wire::wrap(model, options, streaming, None, &client.config().api_key)
            }
            Backend::Gemini(client) => wire::wrap(
                client.completion(model),
                options,
                streaming,
                None,
                &client.config().api_key,
            ),
        }
    }

    pub(crate) fn set_probed_streaming(&self, streaming: bool) {
        if self.options.stream == StreamMode::Auto {
            self.plain.store(!streaming, Ordering::Relaxed);
        }
    }

    pub(crate) async fn list_models(&self) -> Result<Vec<String>, ProviderIssue> {
        let (models, key) = match &self.inner {
            Backend::Chat(client) | Backend::Responses(client) => {
                (client.list_models().await, &client.config().api_key)
            }
            Backend::Anthropic(client) => (client.list_models().await, &client.config().api_key),
            Backend::Gemini(client) => (client.list_models().await, &client.config().api_key),
        };
        let models = models.map_err(|error| ProviderIssue::from_provider(&error))?;
        let key = key.expose();
        let mut ids = Vec::new();
        for model in models.data {
            let id = model.id.trim();
            if id.is_empty()
                || privacy::sensitive_input(id)
                || (!key.is_empty() && id.contains(key))
            {
                continue;
            }
            ids.push(id.to_owned());
        }
        Ok(ids)
    }
}

impl Assistant {
    /// 根地址默认使用 `/v1`，自定义前缀原样保留。
    /// # Errors
    /// 地址、模型名或密钥不合法，或系统无法创建网络客户端。
    pub fn new(
        base_url: impl AsRef<str>,
        model: impl AsRef<str>,
        key: String,
    ) -> Result<Self, AiError> {
        Self::with_options(base_url, model, key, ProviderOptions::default())
    }

    /// 使用指定的方言和解码设置。仅本机服务允许明文 HTTP 或空密钥。
    /// # Errors
    /// 连接参数无效、含有凭据或无法创建网络客户端。
    pub fn with_options(
        base_url: impl AsRef<str>,
        model: impl AsRef<str>,
        key: String,
        options: ProviderOptions,
    ) -> Result<Self, AiError> {
        let base = base_url.as_ref();
        Self::configured(
            base,
            model.as_ref(),
            key,
            options,
            network(base, options.protocol)?,
        )
    }

    #[cfg(test)]
    pub(crate) fn with_http(
        base_url: &str,
        model: &str,
        key: String,
        http: impl HttpClientExt + 'static,
    ) -> Result<Self, AiError> {
        Self::configured(base_url, model, key, ProviderOptions::default(), http)
    }

    pub(crate) fn configured(
        base_url: &str,
        model: &str,
        key: String,
        options: ProviderOptions,
        http: impl HttpClientExt + 'static,
    ) -> Result<Self, AiError> {
        let model = model.trim();
        privacy::configuration(base_url, model, key.trim())?;
        if model.is_empty() {
            return Err(AiError::Configuration);
        }
        Ok(Self {
            provider: Client::connect(base_url, key, options, http)?,
            model: model.to_owned(),
            account: None,
        })
    }

    /// 供独立 Rust 任务使用。模型沿用当前连接的方言、出站保护和已确认的传输方式。
    #[must_use]
    pub fn chat_model(&self) -> DynModel<Completion> {
        self.provider.chat(&self.model)
    }

    #[must_use]
    pub fn uses_streaming(&self) -> bool {
        !self.provider.plain.load(Ordering::Relaxed)
    }

    /// 选择模型前按需查询该地址的模型 ID。不会发送聊天、历史或工具。
    /// # Errors
    /// 连接参数无效、请求被拒绝或服务未返回可解析的模型列表。
    pub async fn list_models(
        base_url: &str,
        key: String,
        options: ProviderOptions,
    ) -> Result<Vec<String>, ProviderIssue> {
        privacy::configuration(base_url, "", key.trim())?;

        Client::connect(base_url, key, options, network(base_url, options.protocol)?)?
            .list_models()
            .await
    }
}
