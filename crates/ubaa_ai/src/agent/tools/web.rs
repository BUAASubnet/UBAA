use super::{coverage, invalid, invalid_arg, parse, plan};
use crate::agent::{
    protocol::{ErrorCode, ToolError, ToolOutput, ToolProjection, UntrustedContent},
    runtime::{CallPlan, Invocation, ToolFuture, ToolHandler},
};
use dom_smoothie::Readability;
use htmd::HtmlToMarkdown;
use reqwest::header::{ACCEPT, CONTENT_TYPE, LOCATION};
use rig_core::completion::ToolDefinition;
use serde::Deserialize;
use serde_json::{Value, json};
use std::{
    net::{IpAddr, Ipv4Addr, SocketAddr},
    time::Duration,
};
use ubaa_core::facade::{CampusWebpageOutcome, extract_html_redirect_url, is_campus_webpage_url};
use url::Url;

const DEFAULT_LIMIT: usize = 6000;
const MAX_LIMIT: usize = 12_000;
const MAX_REDIRECTS: usize = 8;
const MAX_TEXT_BYTES: usize = 1024 * 1024;
use crate::agent::{
    document::{MAX_FILE, Selection},
    runtime::{AgentBinding, FileSource, read_error, valid_name},
};
const USER_AGENT: &str = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.0.0 Safari/537.36";

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct FetchArgs {
    url: String,
    #[serde(default)]
    offset: usize,
    limit: Option<usize>,
}

pub(super) struct FetchUrl;

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct SearchArgs {
    query: String,
    count: Option<u8>,
}

pub(super) struct WebSearch;

impl ToolHandler for WebSearch {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "web_search".try_into().unwrap(),
            "联网搜索公开网页信息，返回标题、链接和摘要。仅用于查询公开实时信息或校园工具未覆盖的公开资料；不要在查询词中填入个人学号、姓名或成绩。",
            json!({
                "type": "object",
                "additionalProperties": false,
                "required": ["query"],
                "properties": {
                    "query": {
                        "type": "string",
                        "description": "搜索关键词，支持 site: 等操作符。"
                    },
                    "count": {
                        "type": "integer",
                        "minimum": 1,
                        "maximum": 10,
                        "description": "返回条数，默认 5。"
                    }
                }
            }),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: SearchArgs = parse(&args)?;
        let q = query.query.trim();
        if q.is_empty() {
            return Err(invalid_arg("请输入搜索关键词"));
        }
        let mut call = plan(args, vec![], "联网搜索");
        call.summary = Some(q.chars().take(48).collect());
        Ok(call)
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: SearchArgs = parse(&call.arguments)?;
            let q = query.query.trim();
            if q.is_empty() {
                return Err(invalid_arg("请输入搜索关键词"));
            }
            let count = query.count.unwrap_or(5).clamp(1, 10);
            let Some((endpoint, api_key)) = call.context.assistant().deepseek_search_config()
            else {
                return Err(ToolError::new(
                    ErrorCode::Unsupported,
                    "当前模型服务暂不支持内置搜索接口",
                ));
            };

            let client = reqwest::Client::builder()
                .redirect(reqwest::redirect::Policy::none())
                .retry(reqwest::retry::never())
                .connect_timeout(Duration::from_secs(10))
                .read_timeout(Duration::from_secs(20))
                .timeout(Duration::from_secs(25))
                .build()
                .map_err(|_| ToolError::unavailable())?;

            let response = client
                .post(endpoint)
                .bearer_auth(api_key)
                .json(&json!({
                    "query": q,
                    "count": count,
                    "need_content": false,
                }))
                .send()
                .await
                .map_err(|error| {
                    if error.is_timeout() {
                        ToolError::new(ErrorCode::Unavailable, "联网搜索超时")
                    } else {
                        ToolError::new(ErrorCode::Unavailable, "联网搜索失败")
                    }
                })?;

            let status = response.status().as_u16();
            if matches!(status, 400 | 404 | 405 | 422) {
                call.context.assistant().disable_web_search();
                return Err(ToolError::new(
                    ErrorCode::Unsupported,
                    "当前服务未开放独立搜索接口，已自动关闭本次会话的联网搜索",
                ));
            }
            if status == 401 || status == 403 {
                return Err(ToolError::new(
                    ErrorCode::Unavailable,
                    "联网搜索鉴权失败，请检查模型 API 密钥权限",
                ));
            }
            if status == 429 {
                return Err(ToolError::new(
                    ErrorCode::Unavailable,
                    "联网搜索请求受限，请稍后再试",
                ));
            }
            if !response.status().is_success() {
                return Err(ToolError::new(
                    ErrorCode::Unavailable,
                    "联网搜索服务暂时不可用",
                ));
            }

            let payload: Value = response
                .json()
                .await
                .map_err(|_| ToolError::new(ErrorCode::Unavailable, "搜索响应格式无法解析"))?;

            let rows = payload["results"]
                .as_array()
                .or_else(|| payload["data"].as_array())
                .cloned()
                .unwrap_or_default();

            let items: Vec<Value> = rows
                .into_iter()
                .take(usize::from(count))
                .map(|row| {
                    let title = row["title"].as_str().unwrap_or_default();
                    let url = row["url"].as_str().unwrap_or_default();
                    let summary = row["summary"]
                        .as_str()
                        .filter(|s| !s.trim().is_empty())
                        .or_else(|| row["snippet"].as_str())
                        .unwrap_or_default();
                    json!({
                        "title": UntrustedContent::new(title),
                        "url": url,
                        "summary": UntrustedContent::new(summary),
                    })
                })
                .collect();

            let total = items.len();
            let mut output = ToolOutput::ok(json!({
                "items": items,
                "total_count": total,
            }));
            output.coverage = Some(coverage(total == 0, vec![], false, false));
            ToolProjection::new(output)
        })
    }
}

impl ToolHandler for FetchUrl {
    fn definition(&self) -> ToolDefinition {
        ToolDefinition::new(
            "web_fetch".try_into().unwrap(),
            "只访问用户、工具、搜索结果或页面中实际出现的 URL。*.buaa.edu.cn 和已知校内业务主机自动复用校园登录态与校内外路线。网页长文按 next_offset 续读，PDF、Office 等文件用返回的 file_ref 调用 files_read。",
            json!({
                "type": "object",
                "additionalProperties": false,
                "required": ["url"],
                "properties": {
                    "url": {
                        "type": "string",
                        "description": "要读取的完整 http:// 或 https:// 链接。"
                    },
                    "offset": {
                        "type": "integer",
                        "minimum": 0,
                        "description": "续读的字符偏移量，默认 0。"
                    },
                    "limit": {
                        "type": "integer",
                        "minimum": 200,
                        "maximum": 12000,
                        "description": "单次返回的最大字符数，默认 6000。"
                    }
                }
            }),
        )
    }

    fn plan(&self, args: Value) -> Result<CallPlan, ToolError> {
        let query: FetchArgs = parse(&args)?;
        let parsed = validate_http_url(&query.url)?;
        let campus = is_campus_webpage_url(parsed.as_str());
        let host = parsed.host_str().map(str::to_owned);
        let mut call = plan(
            args,
            vec![],
            if campus {
                "通过校园身份读取网页"
            } else {
                "读取网页"
            },
        );
        call.summary = host;
        Ok(call)
    }

    fn read<'call>(&'call self, call: &'call Invocation<'_>) -> ToolFuture<'call, ToolProjection> {
        Box::pin(async move {
            let query: FetchArgs = parse(&call.arguments)?;
            let parsed = validate_http_url(&query.url)?;
            let limit = query.limit.unwrap_or(DEFAULT_LIMIT).clamp(200, MAX_LIMIT);
            let offset = query.offset;

            let binding = call.context.binding()?;
            let (page, via) = fetch(&binding, parsed).await?;
            if call.context.binding()?.auth_generation != binding.auth_generation {
                return Err(ToolError::stale());
            }
            if (200..300).contains(&page.status)
                && page.status != 204
                && let Some(format) = page.binary_format()
            {
                let mut name = url_name(&validate_http_url(&page.final_url)?);
                if format != "binary" && !name.to_ascii_lowercase().ends_with(&format!(".{format}"))
                {
                    name.push('.');
                    name.push_str(format);
                }
                let final_url = page.final_url.clone();
                let source = FileSource::RemoteUrl {
                    url: query.url,
                    name: name.clone(),
                    via_campus: via == "campus",
                    size: None,
                };
                let (record, file) = call.context.register_url(source, page).await?;
                let size = file.source.size();
                let mut data = json!({"url":final_url,"via":via,"file_ref":record.ref_id,"name":name,"size_bytes":size,"format":format});
                let preview = call.context.document(&file).await.and_then(|doc| {
                    doc.select(
                        &name,
                        &Selection {
                            offset: Some(offset),
                            limit: Some(limit),
                            ..Default::default()
                        },
                    )
                });
                match preview {
                    Ok(preview) => {
                        for key in [
                            "format",
                            "body",
                            "total_pages",
                            "total_chars",
                            "next_page",
                            "next_offset",
                            "notices",
                        ] {
                            if let Some(value) = preview.get(key) {
                                data[key] = value.clone();
                            }
                        }
                    }
                    Err(e) => data["notice"] = json!(e.message),
                }
                let mut projection = ToolProjection::new(ToolOutput::ok(data))?;
                projection.local_refs.push(record);
                return Ok(projection);
            }
            extract_response(
                &page.final_url,
                page.status,
                page.content_type.as_deref(),
                &page.body[..page.body.len().min(MAX_TEXT_BYTES)],
                via,
                offset,
                limit,
            )
        })
    }
}

async fn fetch(binding: &AgentBinding, parsed: Url) -> Result<(RawPage, &'static str), ToolError> {
    let target = if is_campus_webpage_url(parsed.as_str()) {
        use ubaa_tools::backend::{CampusFacts, ReadQuery};
        let facts = binding
            .backend
            .as_ref()
            .ok_or_else(ToolError::unavailable)?
            .read(
                &binding.account_id,
                binding.auth_generation,
                ReadQuery::CampusWebpage(parsed.into()),
            )
            .await
            .map_err(read_error)?;
        let CampusFacts::CampusWebpage(outcome) = facts else {
            return Err(ToolError::unavailable());
        };
        match outcome {
            CampusWebpageOutcome::Page {
                final_url,
                status,
                content_type,
                body,
            } => {
                return Ok((
                    RawPage {
                        remaining: None,
                        final_url,
                        status,
                        content_type,
                        body,
                    },
                    "campus",
                ));
            }
            CampusWebpageOutcome::ExternalRedirect { url } => validate_http_url(&url)?,
        }
    } else {
        parsed
    };
    Ok((fetch_public_url(target).await?, "public"))
}

fn url_name(url: &Url) -> String {
    let raw = url
        .path_segments()
        .and_then(Iterator::last)
        .unwrap_or_default();
    let name = percent_encoding::percent_decode_str(raw)
        .decode_utf8()
        .unwrap_or_else(|_| raw.into());
    if valid_name(&name) {
        name.into_owned()
    } else {
        "下载文件".into()
    }
}

pub(crate) async fn delivery_source(url: &str) -> Result<FileSource, ToolError> {
    let parsed = validate_http_url(url)?;
    let via_campus = is_campus_webpage_url(parsed.as_str());
    if !via_campus {
        resolve_public_addrs(&parsed).await?;
    }
    Ok(FileSource::RemoteUrl {
        url: url.into(),
        name: url_name(&parsed),
        via_campus,
        size: None,
    })
}
pub(crate) async fn download(
    binding: &AgentBinding,
    url: &str,
    path: &std::path::Path,
) -> Result<u64, ToolError> {
    let (page, _) = fetch(binding, validate_http_url(url)?).await?;
    if !(200..300).contains(&page.status) || page.body.is_empty() {
        return Err(ToolError::unavailable());
    }
    page.save(path).await
}

impl RawPage {
    pub(crate) async fn save(self, path: &std::path::Path) -> Result<u64, ToolError> {
        use tokio::io::AsyncWriteExt;
        let mut output = tokio::fs::File::create_new(path)
            .await
            .map_err(|_| ToolError::unavailable())?;
        let mut size = self.body.len();
        output
            .write_all(&self.body)
            .await
            .map_err(|_| ToolError::unavailable())?;
        if let Some(mut response) = self.remaining {
            while let Some(chunk) = response
                .chunk()
                .await
                .map_err(|_| ToolError::unavailable())?
            {
                size += chunk.len();
                if size > MAX_FILE {
                    return Err(ToolError::new(ErrorCode::Unsupported, "文件超过 50 MiB"));
                }
                output
                    .write_all(&chunk)
                    .await
                    .map_err(|_| ToolError::unavailable())?;
            }
        }
        output.flush().await.map_err(|_| ToolError::unavailable())?;
        Ok(size as u64)
    }

    fn binary_format(&self) -> Option<&'static str> {
        let mime = self
            .content_type
            .as_deref()
            .unwrap_or_default()
            .split(';')
            .next()?
            .trim()
            .to_ascii_lowercase();
        let body = &self.body;
        if mime == "application/pdf" || body.starts_with(b"%PDF-") {
            return Some("pdf");
        }
        if body.starts_with(b"PK\x03\x04") || body.starts_with(&[0xd0, 0xcf, 0x11, 0xe0]) {
            let path = self
                .final_url
                .split(['?', '#'])
                .next()?
                .to_ascii_lowercase();
            if let Some(ext) = ["docx", "xlsx", "pptx", "doc", "xls", "ppt"]
                .into_iter()
                .find(|ext| path.ends_with(&format!(".{ext}")))
            {
                return Some(ext);
            }
        }
        match mime.as_str() {
            "application/msword" => Some("doc"),
            "application/vnd.ms-excel" => Some("xls"),
            "application/vnd.ms-powerpoint" => Some("ppt"),
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document" => {
                Some("docx")
            }
            "application/vnd.openxmlformats-officedocument.presentationml.presentation" => {
                Some("pptx")
            }
            "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet" => Some("xlsx"),
            _ if body.contains(&0) => Some("binary"),
            _ if mime.is_empty()
                || mime.starts_with("text/")
                || mime == "application/json"
                || mime == "application/xml"
                || mime.ends_with("+json")
                || mime.ends_with("+xml")
                || looks_like_html(body) =>
            {
                None
            }
            _ => Some("binary"),
        }
    }
}

pub(crate) struct RawPage {
    remaining: Option<reqwest::Response>,
    final_url: String,
    status: u16,
    content_type: Option<String>,
    body: Vec<u8>,
}

fn validate_http_url(raw: &str) -> Result<Url, ToolError> {
    let parsed =
        Url::parse(raw.trim()).map_err(|_| invalid_arg("请提供有效的 http:// 或 https:// 链接"))?;
    if !matches!(parsed.scheme(), "http" | "https")
        || parsed.host_str().is_none()
        || !parsed.username().is_empty()
        || parsed.password().is_some()
        || parsed.port() == Some(0)
    {
        return Err(invalid_arg("仅支持标准 http:// 或 https:// 链接"));
    }
    Ok(parsed)
}

#[must_use]
pub(crate) fn is_blocked_ip(ip: IpAddr) -> bool {
    match ip {
        IpAddr::V4(v4) => is_blocked_ipv4(v4),
        IpAddr::V6(v6) => {
            if let Some(mapped) = v6.to_ipv4_mapped() {
                return is_blocked_ipv4(mapped);
            }
            let segments = v6.segments();
            v6.is_loopback()
                || v6.is_unspecified()
                || v6.is_multicast()
                || (segments[0] & 0xfe00) == 0xfc00 // Unique local (fc00::/7)
                || (segments[0] & 0xffc0) == 0xfe80 // Link-local (fe80::/10)
                || (segments[0] == 0x2001 && segments[1] == 0x0db8) // Documentation
        }
    }
}

fn is_blocked_ipv4(v4: Ipv4Addr) -> bool {
    let [a, b, ..] = v4.octets();
    v4.is_loopback()
        || v4.is_private()
        || v4.is_link_local()
        || v4.is_broadcast()
        || v4.is_documentation()
        || v4.is_unspecified()
        || v4.is_multicast()
        || a == 0
        || (a == 100 && (64..=127).contains(&b)) // CGNAT 100.64.0.0/10
        || (a == 192 && b == 0) // 192.0.0.0/24 & 192.0.2.0/24
        || (a == 198 && (b == 18 || b == 19)) // Benchmark 198.18.0.0/15
        || a >= 240
}

async fn resolve_public_addrs(url: &Url) -> Result<(String, Vec<SocketAddr>), ToolError> {
    let host = url
        .host_str()
        .ok_or_else(|| invalid_arg("链接缺少主机名"))?
        .trim_matches(['[', ']'])
        .to_owned();
    if host.eq_ignore_ascii_case("localhost") || host.to_ascii_lowercase().ends_with(".localhost") {
        return Err(ToolError::new(
            ErrorCode::Ineligible,
            "不允许访问本机或内网地址",
        ));
    }
    let port = url
        .port_or_known_default()
        .ok_or_else(|| invalid_arg("链接端口无效"))?;
    if let Ok(ip) = host.parse::<IpAddr>() {
        if is_blocked_ip(ip) {
            return Err(ToolError::new(
                ErrorCode::Ineligible,
                "不允许访问本机或内网地址",
            ));
        }
        return Ok((host, vec![SocketAddr::new(ip, port)]));
    }
    let addrs: Vec<SocketAddr> = tokio::net::lookup_host((host.as_str(), port))
        .await
        .map_err(|_| ToolError::new(ErrorCode::Unavailable, "无法解析目标域名"))?
        .collect();
    if addrs.is_empty() {
        return Err(ToolError::new(ErrorCode::Unavailable, "无法解析目标域名"));
    }
    if addrs.iter().any(|addr| is_blocked_ip(addr.ip())) {
        return Err(ToolError::new(
            ErrorCode::Ineligible,
            "不允许访问本机或内网地址",
        ));
    }
    Ok((host, addrs))
}

async fn fetch_public_url(initial: Url) -> Result<RawPage, ToolError> {
    let mut current = initial;
    for _ in 0..=MAX_REDIRECTS {
        let (host, addrs) = resolve_public_addrs(&current).await?;
        let client = reqwest::Client::builder()
            .redirect(reqwest::redirect::Policy::none())
            .retry(reqwest::retry::never())
            .connect_timeout(Duration::from_secs(10))
            .read_timeout(Duration::from_secs(15))
            .timeout(Duration::from_secs(25))
            .no_proxy()
            .user_agent(USER_AGENT)
            .resolve_to_addrs(&host, &addrs)
            .build()
            .map_err(|_| ToolError::unavailable())?;

        let response = client
            .get(current.as_str())
            .header(
                ACCEPT,
                "text/html,application/xhtml+xml,application/pdf,text/plain,text/markdown,application/json;q=0.9,*/*;q=0.5",
            )
            .send()
            .await
            .map_err(|error| {
                if error.is_timeout() {
                    ToolError::new(ErrorCode::Unavailable, "读取网页超时")
                } else if error.is_connect() {
                    ToolError::new(
                        ErrorCode::Unavailable,
                        "无法连接目标网站或证书校验未通过",
                    )
                } else {
                    ToolError::new(ErrorCode::Unavailable, "读取网页失败")
                }
            })?;

        let status = response.status().as_u16();
        if matches!(status, 301 | 302 | 303 | 307 | 308)
            && let Some(location) = response
                .headers()
                .get(LOCATION)
                .and_then(|value| value.to_str().ok())
        {
            let next = current
                .join(location.trim())
                .map_err(|_| ToolError::new(ErrorCode::Unavailable, "重定向目标无效"))?;
            current = validate_http_url(next.as_str())?;
            continue;
        }

        let content_type = response
            .headers()
            .get(CONTENT_TYPE)
            .and_then(|value| value.to_str().ok())
            .map(str::to_owned);
        let mut page = RawPage {
            final_url: current.to_string(),
            status,
            content_type,
            body: vec![],
            remaining: None,
        };
        let mut response = response;
        while let Some(chunk) = response
            .chunk()
            .await
            .map_err(|_| ToolError::new(ErrorCode::Unavailable, "读取网页正文中断"))?
        {
            page.body.extend_from_slice(&chunk);
            if page.body.len() > MAX_FILE {
                return Err(ToolError::new(ErrorCode::Unsupported, "文件超过 50 MiB"));
            }
            if page.body.len() >= MAX_TEXT_BYTES
                || page.body.len() >= 5 && page.binary_format().is_some()
            {
                page.remaining = Some(response);
                break;
            }
        }

        if (200..300).contains(&status)
            && status != 204
            && let Some(target) =
                extract_html_redirect_url(&page.body, page.content_type.as_deref())
            && let Ok(joined) = current.join(&target)
            && let Ok(next) = validate_http_url(joined.as_str())
            && next != current
        {
            current = next;
            continue;
        }

        return Ok(page);
    }
    Err(ToolError::new(ErrorCode::Unavailable, "网页重定向次数过多"))
}

fn extract_response(
    final_url: &str,
    status: u16,
    content_type: Option<&str>,
    body: &[u8],
    via: &'static str,
    offset: usize,
    limit: usize,
) -> Result<ToolProjection, ToolError> {
    if status == 401 || status == 403 {
        return Err(ToolError::new(
            ErrorCode::Unavailable,
            "目标页面拒绝访问或需要登录验证（HTTP 401/403）",
        ));
    }
    if status == 404 {
        return Err(ToolError::new(
            ErrorCode::Unavailable,
            "目标页面不存在（HTTP 404）",
        ));
    }
    if status >= 400 {
        return Err(ToolError::new(
            ErrorCode::Unavailable,
            &format!("目标网站返回错误状态（HTTP {status}）"),
        ));
    }

    let mime = content_type
        .unwrap_or_default()
        .split(';')
        .next()
        .unwrap_or_default()
        .trim()
        .to_ascii_lowercase();

    let (title, description, full_text, notice) = if mime.is_empty()
        || mime == "text/html"
        || mime == "application/xhtml+xml"
        || looks_like_html(body)
    {
        let html = decode_text(body, content_type);
        extract_html(&html, final_url)
    } else if mime.starts_with("text/")
        || mime == "application/json"
        || mime == "application/xml"
        || mime.ends_with("+json")
        || mime.ends_with("+xml")
    {
        (None, None, decode_text(body, content_type), None)
    } else {
        return Err(ToolError::new(
            ErrorCode::Unsupported,
            "暂不支持读取该类型的二进制文件（支持网页、纯文本与文本 PDF）",
        ));
    };

    let total_chars = full_text.chars().count();
    let mut chars = full_text.chars().skip(offset);
    let slice: String = chars.by_ref().take(limit).collect();
    if offset > 0 && slice.is_empty() {
        return Err(invalid());
    }
    let has_more = chars.next().is_some();

    let mut data = json!({
        "url": final_url,
        "via": via,
        "body": UntrustedContent::new(&slice),
        "offset": offset,
        "total_chars": total_chars,
    });
    if let Some(title) = title.filter(|t| !t.trim().is_empty()) {
        data["title"] = json!(UntrustedContent::new(title));
    }
    if (slice.trim().is_empty() || notice.is_some())
        && let Some(desc) = description.filter(|d| !d.trim().is_empty())
    {
        data["description"] = json!(UntrustedContent::new(desc));
    }
    if let Some(note) = notice {
        data["notice"] = json!(note);
    }
    if has_more {
        data["next_offset"] = json!(offset + limit);
    }

    let mut output = ToolOutput::ok(data);
    output.coverage = Some(coverage(slice.trim().is_empty(), vec![], false, has_more));
    ToolProjection::new(output)
}

fn looks_like_html(body: &[u8]) -> bool {
    let prefix = &body[..body.len().min(512)];
    let lower = String::from_utf8_lossy(prefix).to_ascii_lowercase();
    lower.contains("<!doctype html") || lower.contains("<html") || lower.contains("<body")
}

fn decode_text(body: &[u8], content_type: Option<&str>) -> String {
    if let Some((encoding, bom_len)) = encoding_rs::Encoding::for_bom(body) {
        let (text, _, _) = encoding.decode(&body[bom_len..]);
        return text.into_owned();
    }
    if let Some(charset) = content_type.and_then(extract_charset_param)
        && let Some(encoding) = encoding_rs::Encoding::for_label(charset.as_bytes())
    {
        let (text, _, _) = encoding.decode(body);
        return text.into_owned();
    }
    if let Some(charset) = sniff_html_meta_charset(&body[..body.len().min(4096)])
        && let Some(encoding) = encoding_rs::Encoding::for_label(charset.as_bytes())
    {
        let (text, _, _) = encoding.decode(body);
        return text.into_owned();
    }
    String::from_utf8_lossy(body).into_owned()
}

fn extract_charset_param(header: &str) -> Option<&str> {
    header.split(';').skip(1).find_map(|part| {
        let (key, value) = part.split_once('=')?;
        key.trim()
            .eq_ignore_ascii_case("charset")
            .then(|| value.trim().trim_matches(['"', '\'']))
            .filter(|v| !v.is_empty())
    })
}

fn sniff_html_meta_charset(head: &[u8]) -> Option<String> {
    let text = String::from_utf8_lossy(head);
    let lower = text.to_ascii_lowercase();
    let idx = lower.find("charset=")?;
    let rest = &text[idx + "charset=".len()..];
    let rest = rest.trim_start().trim_start_matches(['"', '\'']);
    let end = rest
        .find(|ch: char| ch.is_whitespace() || matches!(ch, '"' | '\'' | ';' | '>' | '/'))
        .unwrap_or(rest.len());
    let label = rest[..end].trim();
    (!label.is_empty()).then(|| label.to_owned())
}

fn html_to_markdown(html: &str) -> String {
    let converter = HtmlToMarkdown::builder()
        .skip_tags(vec![
            "script", "style", "noscript", "svg", "iframe", "form", "input", "button",
        ])
        .build();
    let raw = converter.convert(html).unwrap_or_default();
    normalize_whitespace(&raw)
}

fn normalize_whitespace(text: &str) -> String {
    let mut out = String::with_capacity(text.len());
    let mut blank_run = 0usize;
    for line in text.lines() {
        let trimmed = line.trim_end();
        if trimmed.trim().is_empty() {
            blank_run += 1;
            if blank_run <= 1 && !out.is_empty() {
                out.push('\n');
            }
        } else {
            blank_run = 0;
            if !out.is_empty() {
                out.push('\n');
            }
            out.push_str(trimmed);
        }
    }
    out.trim().to_owned()
}

fn decode_html_entities(text: &str) -> String {
    text.replace("&amp;", "&")
        .replace("&lt;", "<")
        .replace("&gt;", ">")
        .replace("&quot;", "\"")
        .replace("&#39;", "'")
        .replace("&apos;", "'")
        .replace("&nbsp;", " ")
}

fn extract_html_title(html: &str) -> Option<String> {
    let lower = html.to_ascii_lowercase();
    let start = lower.find("<title")?;
    let open_end = lower[start..].find('>')? + start + 1;
    let close = lower[open_end..].find("</title>")? + open_end;
    let title = decode_html_entities(html[open_end..close].trim());
    let title = title.trim();
    (!title.is_empty()).then(|| title.to_owned())
}

fn extract_head_meta(html: &str) -> (Option<String>, Option<String>) {
    let limit = html.floor_char_boundary(html.len().min(16_384));
    let head = &html[..limit];
    let lower = head.to_ascii_lowercase();
    let scope = lower.find("</head>").map_or(head, |end| &head[..end]);

    let mut og_title: Option<String> = None;
    let mut primary_desc: Option<String> = None;
    let mut fallback_desc: Option<String> = None;

    let bytes = scope.as_bytes();
    let mut i = 0;
    while i < bytes.len() {
        let Some(rel) = scope[i..].find('<') else {
            break;
        };
        let tag_start = i + rel;
        let after_lt = &scope[tag_start + 1..];
        if after_lt.starts_with("!--") {
            if let Some(end) = after_lt.find("-->") {
                i = tag_start + 1 + end + 3;
                continue;
            }
            break;
        }
        if after_lt.len() < 5
            || !after_lt.as_bytes()[..4].eq_ignore_ascii_case(b"meta")
            || !after_lt.as_bytes()[4].is_ascii_whitespace()
        {
            i = tag_start + 1;
            continue;
        }
        let (attrs, next_idx) = parse_meta_attrs(scope, tag_start + 5);
        i = next_idx;
        let content = attrs
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case("content"))
            .map(|(_, v)| decode_html_entities(v.trim()))
            .map(|v| v.trim().to_owned())
            .filter(|v| !v.is_empty());
        let Some(content) = content else {
            continue;
        };
        let key = attrs
            .iter()
            .find(|(k, _)| k.eq_ignore_ascii_case("name") || k.eq_ignore_ascii_case("property"))
            .map(|(_, v)| v.trim().to_ascii_lowercase());
        match key.as_deref() {
            Some("og:title" | "twitter:title") if og_title.is_none() => {
                og_title = Some(content);
            }
            Some("description") if primary_desc.is_none() => {
                primary_desc = Some(content);
            }
            Some("og:description" | "twitter:description") if fallback_desc.is_none() => {
                fallback_desc = Some(content);
            }
            _ => {}
        }
    }
    (og_title, primary_desc.or(fallback_desc))
}

fn parse_meta_attrs(html: &str, start: usize) -> (Vec<(String, String)>, usize) {
    let bytes = html.as_bytes();
    let mut i = start;
    let mut attrs = Vec::new();
    while i < bytes.len() {
        while i < bytes.len() && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        if i >= bytes.len() {
            break;
        }
        if bytes[i] == b'>' {
            return (attrs, i + 1);
        }
        if bytes[i] == b'/' {
            i += 1;
            continue;
        }
        let name_start = i;
        while i < bytes.len()
            && !bytes[i].is_ascii_whitespace()
            && !matches!(bytes[i], b'=' | b'>' | b'/')
        {
            i += 1;
        }
        let name = html[name_start..i].to_owned();
        while i < bytes.len() && bytes[i].is_ascii_whitespace() {
            i += 1;
        }
        let value = if i < bytes.len() && bytes[i] == b'=' {
            i += 1;
            while i < bytes.len() && bytes[i].is_ascii_whitespace() {
                i += 1;
            }
            if i < bytes.len() && matches!(bytes[i], b'"' | b'\'') {
                let quote = bytes[i];
                i += 1;
                let val_start = i;
                while i < bytes.len() && bytes[i] != quote {
                    i += 1;
                }
                let val = html[val_start..i].to_owned();
                if i < bytes.len() {
                    i += 1;
                }
                val
            } else {
                let val_start = i;
                while i < bytes.len() && !bytes[i].is_ascii_whitespace() && bytes[i] != b'>' {
                    i += 1;
                }
                html[val_start..i].to_owned()
            }
        } else {
            String::new()
        };
        if !name.is_empty() {
            attrs.push((name, value));
        }
    }
    (attrs, bytes.len())
}

fn has_spa_mount_id(lower: &str) -> bool {
    for id in ["app", "root", "__next", "__nuxt"] {
        if lower.contains(&format!("id=\"{id}\"")) || lower.contains(&format!("id='{id}'")) {
            return true;
        }
        let bare = format!("id={id}");
        for (idx, _) in lower.match_indices(&bare) {
            let next = lower.as_bytes().get(idx + bare.len()).copied();
            if next.is_none_or(|b| b.is_ascii_whitespace() || matches!(b, b'>' | b'/')) {
                return true;
            }
        }
    }
    false
}

fn looks_like_spa_shell(html: &str, extracted_len: usize) -> bool {
    if extracted_len >= 80 {
        return false;
    }
    let lower = html.to_ascii_lowercase();
    if !lower.contains("<script") {
        return false;
    }
    if has_spa_mount_id(&lower)
        || lower.contains("enable javascript")
        || lower.contains("without javascript")
        || lower.contains("javascript is disabled")
        || lower.contains("need javascript")
        || lower.contains("开启javascript")
        || lower.contains("启用javascript")
        || lower.contains("开启 javascript")
        || lower.contains("启用 javascript")
    {
        return true;
    }
    extracted_len < 20
        && (lower.contains("<noscript")
            || lower.match_indices("<script").count() >= 2
            || lower.contains("location.href")
            || lower.contains("location.replace")
            || lower.contains("window.location"))
}

fn looks_like_anti_bot_wall(text: &str) -> bool {
    let chars = text.chars().count();
    if chars > 600 {
        return false;
    }
    let lower = text.to_ascii_lowercase();
    lower.contains("just a moment")
        || lower.contains("verify you are human")
        || text.contains("环境异常")
        || text.contains("完成安全验证")
        || text.contains("请完成验证")
}

fn extract_html(
    html: &str,
    url: &str,
) -> (Option<String>, Option<String>, String, Option<&'static str>) {
    let (og_title, meta_description) = extract_head_meta(html);
    let fallback_title = extract_html_title(html).or(og_title);
    let readable = Readability::new(html, Some(url), None)
        .ok()
        .and_then(|mut reader| reader.parse().ok());

    let (title, mut markdown) = match readable {
        Some(article) => {
            let md = html_to_markdown(article.content.as_ref());
            let title = (!article.title.trim().is_empty())
                .then_some(article.title)
                .or(fallback_title);
            (title, md)
        }
        None => (fallback_title, String::new()),
    };

    // 目录页/列表页可能被 Readability 过滤掉，回退到直接清洗转换完整 HTML。
    if markdown.chars().count() < 120 {
        let direct = html_to_markdown(html);
        if direct.chars().count() > markdown.chars().count() {
            markdown = direct;
        }
    }

    let notice = if looks_like_anti_bot_wall(&markdown) {
        Some("该页面触发了人机验证或登录限制，无法直接读取，建议在浏览器查看或复制正文发给我。")
    } else if looks_like_spa_shell(html, markdown.chars().count()) {
        Some("该页面依赖浏览器脚本动态渲染，静态抓取未获取到正文。")
    } else {
        None
    };

    (title, meta_description, markdown, notice)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::agent::{
        runtime::{AgentBinding, AgentSession, ToolRegistry},
        tools::{Academic, AppCapabilities, Campus, register_scoped},
    };
    use futures_util::FutureExt;
    use std::sync::Arc;
    use ubaa_tools::backend::{CampusBackend, CampusFacts, CampusStub, ReadQuery};

    #[test]
    fn blocks_private_loopback_and_cgnat_ips_but_allows_public_ips() {
        for raw in [
            "127.0.0.1",
            "10.0.0.1",
            "172.16.0.1",
            "192.168.1.1",
            "169.254.169.254",
            "100.64.0.1",
            "0.0.0.0",
            "::1",
            "fc00::1",
            "fe80::1",
            "::ffff:127.0.0.1",
            "::ffff:10.1.2.3",
        ] {
            let ip: IpAddr = raw.parse().unwrap();
            assert!(is_blocked_ip(ip), "{raw} should be blocked");
        }
        for raw in ["93.184.216.34", "1.1.1.1", "2606:4700:4700::1111"] {
            let ip: IpAddr = raw.parse().unwrap();
            assert!(!is_blocked_ip(ip), "{raw} should be allowed");
        }
    }

    #[test]
    fn decodes_gbk_html_and_extracts_clean_markdown() {
        let html = "<!doctype html><html><head><meta charset=\"gbk\"><title>选课通知</title></head>\
            <body><nav>首页 | 登录</nav><article><h1>2026年秋季选课安排</h1>\
            <p>请各位同学于本周五前登录教务系统完成选课确认，逾期将不再受理补选申请。</p>\
            <p>详细时间安排如下表所示，请务必仔细核对各阶段起止时间。</p></article>\
            <script>var secret='hidden';</script></body></html>";
        let (gbk_bytes, _, _) = encoding_rs::GBK.encode(html);
        let projection = extract_response(
            "https://jiaowu.buaa.edu.cn/info/1001.htm",
            200,
            Some("text/html; charset=gbk"),
            &gbk_bytes,
            "campus",
            0,
            6000,
        )
        .unwrap();
        let data = projection.model_view().data.as_ref().unwrap();
        assert_eq!(data["via"], "campus");
        assert_eq!(data["title"]["text"], "选课通知");
        let body = data["body"]["text"].as_str().unwrap();
        assert!(body.contains("2026年秋季选课安排"), "{body}");
        assert!(body.contains("教务系统"), "{body}");
        assert!(
            !body.contains("hidden"),
            "script should be stripped: {body}"
        );
    }

    #[test]
    fn detects_spa_shell_and_paginates_long_text() {
        let spa = "<!doctype html><html><head><title>App</title></head><body><div id=\"app\"></div><script src=\"/bundle.js\"></script></body></html>";
        let spa_out = extract_response(
            "https://i.buaa.edu.cn/",
            200,
            Some("text/html"),
            spa.as_bytes(),
            "campus",
            0,
            6000,
        )
        .unwrap();
        assert!(
            spa_out.model_view().data.as_ref().unwrap()["notice"]
                .as_str()
                .unwrap()
                .contains("动态渲染")
        );

        let minified_vue = "<!DOCTYPE html><html lang=en><head><meta charset=utf-8><title></title></head><body><noscript><strong>We're sorry but doesn't work properly without JavaScript enabled. Please enable it to continue.</strong></noscript><div id=app></div><script src=/static/js/app.js></script></body></html>";
        let vue_out = extract_response(
            "https://uc.buaa.edu.cn/",
            200,
            Some("text/html;charset=UTF-8"),
            minified_vue.as_bytes(),
            "campus",
            0,
            6000,
        )
        .unwrap();
        assert!(
            vue_out.model_view().data.as_ref().unwrap()["notice"]
                .as_str()
                .unwrap()
                .contains("动态渲染")
        );

        let meta_spa = "<!doctype html><html><head><title></title><meta property=\"og:title\" content=\"校园门户 &amp; 服务\"><meta name=\"description\" content=\"统一入口与课程服务平台\"></head><body><div id=app></div><script src=/app.js></script></body></html>";
        let meta_out = extract_response(
            "https://example.edu.cn/",
            200,
            Some("text/html"),
            meta_spa.as_bytes(),
            "public",
            0,
            6000,
        )
        .unwrap();
        let meta_data = meta_out.model_view().data.as_ref().unwrap();
        assert_eq!(meta_data["title"]["text"], "校园门户 & 服务");
        assert_eq!(meta_data["description"]["text"], "统一入口与课程服务平台");
        assert!(meta_data["notice"].as_str().unwrap().contains("动态渲染"));

        let long_text = "甲".repeat(500);
        let first = extract_response(
            "https://example.com/a.txt",
            200,
            Some("text/plain"),
            long_text.as_bytes(),
            "public",
            0,
            200,
        )
        .unwrap();
        let first_data = first.model_view().data.as_ref().unwrap();
        assert_eq!(first_data["next_offset"], 200);
        assert_eq!(
            first_data["body"]["text"].as_str().unwrap().chars().count(),
            200
        );

        let second = extract_response(
            "https://example.com/a.txt",
            200,
            Some("text/plain"),
            long_text.as_bytes(),
            "public",
            400,
            200,
        )
        .unwrap();
        let second_data = second.model_view().data.as_ref().unwrap();
        assert!(second_data.get("next_offset").is_none());
        assert_eq!(
            second_data["body"]["text"]
                .as_str()
                .unwrap()
                .chars()
                .count(),
            100
        );
    }

    #[tokio::test]
    async fn campus_urls_route_through_campus_backend() {
        let backend = CampusBackend::stub(CampusStub {
            read: Box::new(|_, _, query| {
                async move {
                    match query {
                        ReadQuery::CampusWebpage(url) => Ok(CampusFacts::CampusWebpage(
                            CampusWebpageOutcome::Page {
                                final_url: url,
                                status: 200,
                                content_type: Some("text/html".into()),
                                body: b"<html><head><title>Notice</title></head><body><main><p>Campus notice body content for testing readability extraction.</p></main></body></html>".to_vec(),
                            },
                        )),
                        _ => Err(ubaa_tools::backend::ReadError::Unavailable),
                    }
                }
                .boxed()
            }),
            prepare: Box::new(|_, _, _| Err(ubaa_tools::backend::ReadError::Unavailable)),
            submit: Box::new(|_, _, _| {
                async { ubaa_tools::backend::CampusOutcome::Rejected(None) }.boxed()
            }),
        });

        let assistant =
            crate::Assistant::new("http://127.0.0.1:9999/v1", "m", String::new()).unwrap();
        let session = AgentSession::new(
            assistant,
            AgentBinding {
                campus: Campus::Beijing,
                academic: Academic::Undergraduate,
                account_id: "u1".into(),
                auth_generation: 1,
                recipient_id: "r1".into(),
                session_id: "s1".into(),
                backend: Some(Arc::new(backend)),
                memories: None,
                guard: None,
            },
        );
        let turn = session
            .start_turn(
                crate::agent::runtime::AgentTurnInput::UserMessage {
                    files: vec![],
                    text: "read".into(),
                    images: vec![],
                },
                |_| {},
            )
            .unwrap();
        let mut registry = ToolRegistry::default();
        register_scoped(
            &mut registry,
            Campus::Beijing,
            Academic::Undergraduate,
            AppCapabilities::default(),
        );
        let results = registry
            .batch(
                &turn.ctx,
                vec![crate::agent::runtime::ToolCall {
                    name: "web_fetch".into(),
                    arguments: json!({"url": "https://jiaowu.buaa.edu.cn/info/1.htm"}),
                }],
            )
            .await;
        let out = &results[0];
        let data = out.data.as_ref().unwrap();
        assert_eq!(data["via"], "campus");
        assert!(
            data["body"]["text"]
                .as_str()
                .unwrap()
                .contains("Campus notice body")
        );
    }
}
