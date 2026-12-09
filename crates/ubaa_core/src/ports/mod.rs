//! 协议和会话代码使用的可注入宿主端口。

pub(crate) mod diagnostics;
#[cfg(feature = "ux-sim")]
pub(crate) mod loopback_sim;
mod object_transfer;
mod stream_download;
pub(crate) use stream_download::StreamDownload;
pub use stream_download::StreamSink;
mod reqwest_transport;
pub use object_transfer::{HttpFileRange, HttpTransferObserver};

pub use reqwest_transport::ReqwestTransport;
pub(crate) use reqwest_transport::{execute_with_client, record_telemetry_rejection};

use std::collections::BTreeMap;
use std::fmt;

use async_trait::async_trait;
use serde::{Deserialize, Serialize};

use crate::error::Result;

/// 认证协议支持的 HTTP 方法。
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
#[serde(rename_all = "UPPERCASE")]
pub enum HttpMethod {
    /// 读取上游资源。
    Get,
    /// 提交上游表单。
    Post,
    /// 替换已有资源。
    Put,
    /// 删除指定资源。
    Delete,
}

/// 不自动跟随重定向、可审计的传输请求。
#[derive(Clone, Eq, PartialEq)]
pub struct HttpRequest {
    /// 请求方法。
    pub method: HttpMethod,
    /// 完整解析后的请求地址。
    pub url: String,
    /// 请求头。敏感请求头绝不能写入日志。
    pub headers: BTreeMap<String, String>,
    /// 可选请求体。
    pub body: Vec<u8>,
}

impl fmt::Debug for HttpRequest {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("HttpRequest")
            .field("method", &self.method)
            .field("url", &"[REDACTED]")
            .field("headers", &redacted_header_names(&self.headers))
            .field("body_len", &self.body.len())
            .finish()
    }
}

impl HttpRequest {
    /// 构造 GET 请求。
    pub fn get(url: impl Into<String>) -> Self {
        Self {
            method: HttpMethod::Get,
            url: url.into(),
            headers: BTreeMap::new(),
            body: Vec::new(),
        }
    }

    /// 构造 POST 请求。
    pub fn post(url: impl Into<String>, body: Vec<u8>) -> Self {
        Self {
            method: HttpMethod::Post,
            url: url.into(),
            headers: BTreeMap::new(),
            body,
        }
    }

    /// 添加或替换一个请求头。
    #[must_use]
    pub fn with_header(mut self, name: impl Into<String>, value: impl Into<String>) -> Self {
        self.headers.insert(name.into(), value.into());
        self
    }
}

/// 重定向和 Cookie 处理前返回的原始响应。
#[derive(Clone, Eq, PartialEq)]
pub struct HttpResponse {
    /// HTTP 状态码。
    pub status: u16,
    /// 产生该响应的请求地址。
    pub final_url: String,
    /// 响应头，保留 `Set-Cookie` 等多值字段。
    pub headers: BTreeMap<String, Vec<String>>,
    /// 未解释的响应体。
    pub body: Vec<u8>,
}

impl fmt::Debug for HttpResponse {
    fn fmt(&self, formatter: &mut fmt::Formatter<'_>) -> fmt::Result {
        formatter
            .debug_struct("HttpResponse")
            .field("status", &self.status)
            .field("final_url", &"[REDACTED]")
            .field("headers", &redacted_header_names_vec(&self.headers))
            .field("body_len", &self.body.len())
            .finish()
    }
}

impl HttpResponse {
    /// 构造不含响应头的响应。
    #[cfg(any(test, feature = "test-contract"))]
    pub fn new(status: u16, final_url: impl Into<String>, body: Vec<u8>) -> Self {
        Self {
            status,
            final_url: final_url.into(),
            headers: BTreeMap::new(),
            body,
        }
    }

    /// 按 HTTP 头名称不区分大小写读取全部值。
    #[must_use]
    pub fn header_values(&self, name: &str) -> Option<&[String]> {
        self.headers
            .iter()
            .find(|(candidate, _)| candidate.eq_ignore_ascii_case(name))
            .map(|(_, values)| values.as_slice())
    }

    /// 按 HTTP 头名称不区分大小写读取第一个值。
    #[must_use]
    pub fn header_first(&self, name: &str) -> Option<&str> {
        self.header_values(name)
            .and_then(|values| values.first().map(String::as_str))
    }
}

/// 写入端口只在同步交付请求时持有本地许可。
#[doc(hidden)]
pub type WritePermit<'a> = dyn Fn() -> Result<Option<Box<dyn Send>>> + Sync + 'a;

async fn start_checked_write<F: std::future::Future>(
    future: F,
    permit: &WritePermit<'_>,
) -> Result<F::Output> {
    let mut future = std::pin::pin!(future);
    let mut first_poll = true;
    std::future::poll_fn(|cx| {
        let _permit = if std::mem::take(&mut first_poll) {
            permit()?
        } else {
            None
        };
        future.as_mut().poll(cx).map(Ok)
    })
    .await
}

/// 可替换的 HTTP 传输。重定向和 Cookie 仍由 Core 负责。
#[async_trait]
pub trait HttpTransport: Send + Sync {
    /// 恰好执行一次请求并返回原始响应。
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse>;
    /// 换网时失效旧连接池，避免后续请求复用已断开网卡的保活连接；不中断已发送的在途请求。
    fn reset_connections(&self) {}
    /// 只读下载；传输层仅写临时文件，运行时核对响应和会话后交付。
    async fn download_stream(
        &self,
        _request: HttpRequest,
        _sink: &mut StreamSink,
    ) -> Result<HttpResponse> {
        Err(object_transfer::unavailable())
    }
    /// 校外首次直连读取使用较短连接预算，响应正文仍保留普通请求预算。
    async fn execute_with_fast_connect(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.execute(request).await
    }
    /// 写入专用单发通道（`reqwest::retry::never()`），禁止自动重发。
    async fn execute_write(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.execute(request).await
    }
    /// 在连接池初始化后取得许可，并持有至请求首次交给传输层。
    #[doc(hidden)]
    async fn execute_write_checked(
        &self,
        request: HttpRequest,
        permit: &WritePermit<'_>,
    ) -> Result<HttpResponse> {
        start_checked_write(self.execute_write(request), permit).await?
    }
    /// 上传只发送一次，并以有界缓冲读取文件区间。
    async fn upload(
        &self,
        _request: HttpRequest,
        _body: Option<HttpFileRange>,
        _observer: std::sync::Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        Err(object_transfer::unavailable())
    }
    /// 上传到签名对象地址，录制时只保留地址的主机。
    async fn upload_signed_object(
        &self,
        request: HttpRequest,
        body: Option<HttpFileRange>,
        observer: std::sync::Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        self.upload(request, body, observer).await
    }
    /// 下载成功正文直接写入调用者持有的临时文件，不跨出 Core。
    async fn download(
        &self,
        _request: HttpRequest,
        _destination: std::fs::File,
        _observer: std::sync::Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        Err(object_transfer::unavailable())
    }
}

fn redacted_header_names(headers: &BTreeMap<String, String>) -> Vec<&str> {
    headers.keys().map(String::as_str).collect()
}

fn redacted_header_names_vec(headers: &BTreeMap<String, Vec<String>>) -> Vec<&str> {
    headers.keys().map(String::as_str).collect()
}

/// URL 解析会移除默认端口；只比较地址，不改写签名请求。
pub(crate) fn same_url(left: &str, right: &str) -> bool {
    match (url::Url::parse(left), url::Url::parse(right)) {
        (Ok(left), Ok(right)) => left == right,
        _ => false,
    }
}

/// 签名扫码的两个端点使用一次性材料，传输不得重发或录制。
fn is_single_use_signin_request(raw: &str) -> bool {
    let target = raw.split(['?', '#']).next().unwrap_or_default();
    if !target.ends_with("/get_sign_secret.action") && !target.ends_with("/stu_scan_sign.action") {
        return false;
    }
    crate::connection::from_webvpn_url(target).is_ok_and(|direct| {
        matches!(
            direct.as_str(),
            crate::upstream::SIGNIN_SECRET_URL | crate::upstream::SIGNIN_SCAN_URL
        )
    })
}

#[cfg(test)]
mod tests {
    use super::HttpResponse;

    #[test]
    fn 响应头读取保持大小写不敏感和首值语义() {
        let mut response = HttpResponse::new(302, "https://example.test", Vec::new());
        response
            .headers
            .insert("Location".into(), vec!["/first".into(), "/second".into()]);
        assert_eq!(response.header_first("location"), Some("/first"));
        assert_eq!(response.header_values("LOCATION").unwrap().len(), 2);
        assert_eq!(response.header_first("missing"), None);
    }
}
