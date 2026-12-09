//! 仅供全栈体验测试（`ux-sim` feature）使用的本地回环 HTTP 仿真传输。
//!
//! 该模块不会随默认或发布构建编译；仅当配置目录下存在 `.ubaa_ux_sim_url` 且内容为
//! `http://127.0.0.1:<port>` 或 `http://[::1]:<port>` 时生效，绝不访问外部主机。

use std::collections::BTreeMap;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom, Write};
use std::path::{Path, PathBuf};
use std::sync::Arc;
use std::time::Duration;

use async_trait::async_trait;
use base64::Engine;
use base64::engine::general_purpose::STANDARD as BASE64;
use futures_util::stream;
use serde::{Deserialize, Serialize};
use url::{Host, Url};

use crate::connection::{GatewayProbe, NetworkState};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{
    HttpFileRange, HttpMethod, HttpRequest, HttpResponse, HttpTransferObserver, HttpTransport,
    StreamSink,
};

const SIM_URL_FILE: &str = ".ubaa_ux_sim_url";
const SIM_GATEWAY_FILE: &str = ".ubaa_ux_sim_gateway";

#[derive(Clone, Debug)]
pub(crate) struct LoopbackSimConfig {
    pub(crate) base_url: String,
    pub(crate) config_dir: PathBuf,
}

pub(crate) fn config_for(config_dir: &Path) -> Option<LoopbackSimConfig> {
    let raw = std::fs::read_to_string(config_dir.join(SIM_URL_FILE)).ok()?;
    let trimmed = raw.trim();
    let parsed = Url::parse(trimmed).ok()?;
    if parsed.scheme() != "http" || parsed.port().is_none() {
        return None;
    }
    let is_loopback = matches!(
        parsed.host(),
        Some(Host::Ipv4(ip)) if ip.is_loopback()
    ) || matches!(
        parsed.host(),
        Some(Host::Ipv6(ip)) if ip.is_loopback()
    );
    if !is_loopback {
        return None;
    }
    Some(LoopbackSimConfig {
        base_url: trimmed.trim_end_matches('/').to_string(),
        config_dir: config_dir.to_path_buf(),
    })
}

pub(crate) struct SimGatewayProbe {
    config_dir: PathBuf,
}

impl SimGatewayProbe {
    pub(crate) const fn new(config_dir: PathBuf) -> Self {
        Self { config_dir }
    }
}

impl GatewayProbe for SimGatewayProbe {
    fn probe(&self, _budget: Duration) -> NetworkState {
        let raw =
            std::fs::read_to_string(self.config_dir.join(SIM_GATEWAY_FILE)).unwrap_or_default();
        match raw.trim() {
            "off_campus" => NetworkState::OffCampus,
            "unknown" => NetworkState::Unknown,
            _ => NetworkState::Campus,
        }
    }
}

pub(crate) struct LoopbackSimTransport {
    endpoint: String,
    route: &'static str,
    client: reqwest::Client,
}

impl LoopbackSimTransport {
    pub(crate) fn new(base_url: &str, route: &'static str) -> Result<Self> {
        let client = reqwest::Client::builder()
            .no_proxy()
            .redirect(reqwest::redirect::Policy::none())
            .connect_timeout(Duration::from_secs(5))
            .timeout(Duration::from_secs(30))
            .build()
            .map_err(|_| {
                UbaaError::new(
                    ErrorCode::InternalError,
                    ErrorKind::Internal,
                    false,
                    "无法构造回环仿真 HTTP 客户端",
                )
            })?;
        Ok(Self {
            endpoint: format!("{base_url}/__ubaa_sim/http"),
            route,
            client,
        })
    }

    async fn send_envelope(&self, kind: &str, request: HttpRequest) -> Result<HttpResponse> {
        let unwrapped_url = crate::connection::from_webvpn_url(&request.url)
            .ok()
            .filter(|unwrapped| unwrapped != &request.url);
        let envelope = SimRequestEnvelope {
            route: self.route,
            kind,
            method: method_name(request.method),
            url: request.url,
            unwrapped_url,
            headers: request.headers,
            body_base64: BASE64.encode(request.body),
        };
        let encoded_req = serde_json::to_vec(&envelope).map_err(|_| {
            UbaaError::new(
                ErrorCode::InternalError,
                ErrorKind::Internal,
                false,
                "无法编码回环仿真请求",
            )
        })?;
        let http_res = self
            .client
            .post(&self.endpoint)
            .header("Content-Type", "application/json")
            .body(encoded_req)
            .send()
            .await
            .map_err(|_| UbaaError::network_error("回环仿真服务不可达"))?;
        if !http_res.status().is_success() {
            return Err(UbaaError::network_error(format!(
                "回环仿真服务返回异常状态 {}",
                http_res.status().as_u16()
            )));
        }
        let raw_bytes = http_res
            .bytes()
            .await
            .map_err(|_| UbaaError::network_error("回环仿真响应读取失败"))?;
        let payload: SimResponseEnvelope = serde_json::from_slice(&raw_bytes)
            .map_err(|_| UbaaError::upstream_changed("回环仿真响应格式无效"))?;
        if let Some(err_kind) = payload.error_kind {
            let message = payload
                .error_message
                .unwrap_or_else(|| "仿真网络错误".to_string());
            return match err_kind.as_str() {
                "timeout" => Err(UbaaError::new(
                    ErrorCode::NetworkError,
                    ErrorKind::Network,
                    true,
                    message,
                )),
                "connect" | "network" => {
                    Err(UbaaError::network_error(message).with_zero_byte_connect_failure())
                }
                _ => Err(UbaaError::network_error(message)),
            };
        }
        let body = match payload.body_base64 {
            Some(encoded) => BASE64
                .decode(encoded)
                .map_err(|_| UbaaError::upstream_changed("回环仿真正文 base64 无效"))?,
            None => Vec::new(),
        };
        Ok(HttpResponse {
            status: payload.status.unwrap_or(200),
            final_url: payload.final_url.unwrap_or_default(),
            headers: payload.headers.unwrap_or_default(),
            body,
        })
    }
}

const fn method_name(method: HttpMethod) -> &'static str {
    match method {
        HttpMethod::Get => "GET",
        HttpMethod::Post => "POST",
        HttpMethod::Put => "PUT",
        HttpMethod::Delete => "DELETE",
    }
}

#[derive(Serialize)]
struct SimRequestEnvelope<'a> {
    route: &'a str,
    kind: &'a str,
    method: &'static str,
    url: String,
    unwrapped_url: Option<String>,
    headers: BTreeMap<String, String>,
    body_base64: String,
}

#[derive(Deserialize)]
struct SimResponseEnvelope {
    status: Option<u16>,
    final_url: Option<String>,
    headers: Option<BTreeMap<String, Vec<String>>>,
    body_base64: Option<String>,
    error_kind: Option<String>,
    error_message: Option<String>,
}

fn read_file_range(range: &mut HttpFileRange) -> Result<Vec<u8>> {
    range
        .file
        .seek(SeekFrom::Start(range.offset))
        .map_err(|_| UbaaError::invalid_input("无法定位仿真上传文件"))?;
    let mut slice = Vec::new();
    let mut limited = (&mut range.file).take(range.length);
    limited
        .read_to_end(&mut slice)
        .map_err(|_| UbaaError::invalid_input("无法读取仿真上传文件"))?;
    if let Some((prefix, suffix)) = &range.framing {
        let mut combined = Vec::with_capacity(prefix.len() + slice.len() + suffix.len());
        combined.extend_from_slice(prefix);
        combined.extend_from_slice(&slice);
        combined.extend_from_slice(suffix);
        return Ok(combined);
    }
    Ok(slice)
}

#[async_trait]
impl HttpTransport for LoopbackSimTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.send_envelope("execute", request).await
    }

    async fn execute_with_fast_connect(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.send_envelope("fast_connect", request).await
    }

    async fn execute_write(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.send_envelope("write", request).await
    }

    async fn download_stream(
        &self,
        request: HttpRequest,
        sink: &mut StreamSink,
    ) -> Result<HttpResponse> {
        let mut response = self.send_envelope("download_stream", request).await?;
        let body = std::mem::take(&mut response.body);
        let chunks = stream::once(async move { Ok(body) });
        sink.receive(response, chunks).await
    }

    async fn upload(
        &self,
        mut request: HttpRequest,
        body: Option<HttpFileRange>,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        observer.check()?;
        if let Some(mut range) = body {
            let bytes = read_file_range(&mut range)?;
            observer.set_total(bytes.len() as u64);
            observer.advance(bytes.len() as u64);
            request.body = bytes;
        }
        self.send_envelope("upload", request).await
    }

    async fn download(
        &self,
        request: HttpRequest,
        mut destination: File,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        observer.check()?;
        let mut response = self.send_envelope("download", request).await?;
        let bytes = std::mem::take(&mut response.body);
        observer.set_total(bytes.len() as u64);
        destination
            .write_all(&bytes)
            .map_err(|_| UbaaError::invalid_input("无法写入仿真下载文件"))?;
        destination
            .flush()
            .map_err(|_| UbaaError::invalid_input("无法刷盘仿真下载文件"))?;
        observer.advance(bytes.len() as u64);
        Ok(response)
    }
}
