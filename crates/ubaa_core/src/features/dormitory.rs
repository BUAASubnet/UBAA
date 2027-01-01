//! 宿舍、房间电表匹配和电量读取。

mod auth;
mod parser;
pub(crate) use parser::meter_kind_label;
#[cfg(test)]
mod tests;

use crate::cache::{CachedDormitoryMeter, CachedDormitoryMeters};
use crate::domain::{DormitoryInfo, DormitorySnapshot, ElectricityMeter, MeterKind};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::internal::route_state::DormitoryCredential;
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use crate::time::RealTimestamp;
use md5::{Digest, Md5};
use parser::{MeterCandidate, MeterSource};
use std::sync::{Arc, Mutex};
use std::time::Duration;

const PERSON_DETAIL: &str =
    "https://gy.buaa.edu.cn/appou/person/search/queryPersonDetailInfoByPersonsn";

/// 宿舍位置、匹配电表读数及电表部分的诊断错误。
#[derive(Debug)]
pub struct DormitorySnapshotRead {
    pub snapshot: DormitorySnapshot,
    pub meter_error: Option<UbaaError>,
}

/// 本次读取对电表绑定缓存（L1 内存 + L2 本地 SQLite）的更新指令。
#[derive(Clone, Debug, Eq, PartialEq)]
pub(crate) enum MeterCacheUpdate {
    Keep,
    Store(CachedDormitoryMeters),
    Invalidate,
    None,
}

/// 带缓存更新指令的内部读取结果。
#[derive(Debug)]
pub(crate) struct DormitoryReadOutcome {
    pub(crate) read: DormitorySnapshotRead,
    pub(crate) cache: MeterCacheUpdate,
}

pub(crate) async fn info(runtime: &mut ClientRuntime) -> Result<DormitoryInfo> {
    for attempt in 0..2 {
        let result = read_info(runtime).await;
        if let Err(error) = &result
            && error.is_business_authentication()
            && attempt == 0
        {
            runtime.feature_state().dormitory.clear();
            continue;
        }
        return result;
    }
    Err(parser::failure("dormitory_auth", "recovery_exhausted"))
}

#[cfg(test)]
pub(crate) async fn meters(
    runtime: &mut ClientRuntime,
) -> Result<crate::domain::ElectricityMeters> {
    let snapshot = snapshot(runtime).await?;
    Ok(crate::domain::ElectricityMeters {
        meters: snapshot.meters,
        meter_notice: snapshot.meter_notice,
    })
}

#[cfg(test)]
pub(crate) async fn snapshot(runtime: &mut ClientRuntime) -> Result<DormitorySnapshot> {
    snapshot_read(runtime).await.map(|read| read.snapshot)
}

#[cfg(test)]
pub(crate) async fn snapshot_read(runtime: &mut ClientRuntime) -> Result<DormitorySnapshotRead> {
    snapshot_read_with_cache(runtime, None)
        .await
        .map(|outcome| outcome.read)
}

pub(crate) async fn snapshot_read_with_cache(
    runtime: &mut ClientRuntime,
    cached_binding: Option<&CachedDormitoryMeters>,
) -> Result<DormitoryReadOutcome> {
    for attempt in 0..2 {
        let result = read(runtime, cached_binding).await;
        if let Err(error) = &result
            && error.is_business_authentication()
            && attempt == 0
        {
            runtime.feature_state().dormitory.clear();
            continue;
        }
        return result;
    }
    Err(parser::failure("dormitory_auth", "recovery_exhausted"))
}

async fn read_info(runtime: &mut ClientRuntime) -> Result<DormitoryInfo> {
    let had_cached = runtime.feature_state().dormitory.credential().is_some();
    let credential = auth::ensure_credential(runtime).await?;
    let generation = runtime.feature_state().dormitory.generation();
    fetch_dormitory(runtime, &credential, generation, had_cached).await
}

async fn read(
    runtime: &mut ClientRuntime,
    cached_binding: Option<&CachedDormitoryMeters>,
) -> Result<DormitoryReadOutcome> {
    let had_cached = runtime.feature_state().dormitory.credential().is_some();
    let credential = auth::ensure_credential(runtime).await?;
    let generation = runtime.feature_state().dormitory.generation();
    let dormitory = fetch_dormitory(runtime, &credential, generation, had_cached).await?;
    let had_previous_cache = cached_binding.is_some();
    if let Some(binding) = cached_binding.filter(|b| b.valid() && b.matches_dormitory(&dormitory)) {
        match try_cached_meters(runtime, binding, generation).await? {
            CachedReadResult::Used {
                meters,
                meter_notice,
                meter_error,
            } => {
                return Ok(DormitoryReadOutcome {
                    read: DormitorySnapshotRead {
                        snapshot: DormitorySnapshot {
                            dormitory,
                            meters,
                            meter_notice,
                        },
                        meter_error,
                    },
                    cache: MeterCacheUpdate::Keep,
                });
            }
            CachedReadResult::Stale => runtime.feature_state().meter_catalogs.clear(),
        }
    }
    let (meters, meter_notice, meter_error, cache) =
        fetch_meters(runtime, &dormitory, generation, had_previous_cache).await?;
    Ok(DormitoryReadOutcome {
        read: DormitorySnapshotRead {
            snapshot: DormitorySnapshot {
                dormitory,
                meters,
                meter_notice,
            },
            meter_error,
        },
        cache,
    })
}

async fn fetch_dormitory(
    runtime: &mut ClientRuntime,
    credential: &DormitoryCredential,
    generation: u64,
    had_cached: bool,
) -> Result<DormitoryInfo> {
    let timestamp = auth::timestamp_millis(runtime)?;
    let sign_time = chrono::DateTime::<chrono::Utc>::from(runtime.now())
        .with_timezone(&chrono_tz::Asia::Shanghai)
        .format("%Y%m%d%H%M%S")
        .to_string();
    let access_key = access_key(&credential.username, &sign_time);
    let mut detail = url::Url::parse(PERSON_DETAIL)
        .map_err(|_| parser::failure("dormitory_detail", "url_invalid"))?;
    detail
        .query_pairs_mut()
        .append_pair("t", &timestamp.to_string())
        .append_pair("personsn", &credential.username)
        .append_pair("accessKey", &access_key)
        .append_pair("timestamp", &timestamp.to_string());
    let expected = runtime.url(detail.as_str())?;
    let response = runtime
        .request_with_pre_send_check(
            HttpRequest::post(expected.clone(), Vec::new())
                .with_header("token", credential.token.expose_secret())
                .with_header("Origin", "https://gy.buaa.edu.cn")
                .with_header("Referer", "https://gy.buaa.edu.cn/wxweb/"),
            |runtime| auth::check(runtime, generation),
        )
        .await?;
    auth::check_response(runtime, &response, &expected, generation)?;
    if response.status == 401 {
        runtime
            .feature_state()
            .dormitory
            .clear_credential_if_matches(credential);
        return Err(
            auth::business_expired("dormitory_detail", "http_unauthorized")
                .with_response(&response.body, Some(response.status)),
        );
    }
    if response.status != 200 {
        return Err(crate::features::http::http_status_error(
            &response,
            "宿舍查询",
        ));
    }
    match parser::dormitory_response(&response.body) {
        Ok(parser::DormitoryResponse::Ok(info)) => Ok(info),
        Ok(parser::DormitoryResponse::BusinessRejected(code)) => {
            if code == 401 || had_cached {
                runtime
                    .feature_state()
                    .dormitory
                    .clear_credential_if_matches(credential);
                return Err(
                    auth::business_expired("dormitory_detail", "business_rejected")
                        .with_business_response(&response.body, Some(response.status), "code"),
                );
            }
            Err(
                parser::failure("dormitory", "business_rejected").with_business_response(
                    &response.body,
                    Some(response.status),
                    "code",
                ),
            )
        }
        Err(error) => {
            Err(error.with_business_response(&response.body, Some(response.status), "code"))
        }
    }
}

#[derive(Default)]
pub(crate) struct MeterCatalogs(Mutex<std::collections::BTreeMap<MeterSource, Arc<MeterCatalog>>>);

impl std::fmt::Debug for MeterCatalogs {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.debug_struct("MeterCatalogs").finish_non_exhaustive()
    }
}

struct MeterCatalog {
    candidates: Vec<MeterCandidate>,
    fetched_at: RealTimestamp,
    generation: u64,
}

impl MeterCatalogs {
    pub(crate) fn clear(&self) {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clear();
    }

    fn get(&self, source: MeterSource, generation: u64) -> Option<Arc<MeterCatalog>> {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .get(&source)
            .filter(|catalog| {
                catalog.generation == generation
                    && !catalog
                        .fetched_at
                        .is_expired_at(RealTimestamp::now(), Duration::from_mins(30))
            })
            .cloned()
    }
}

async fn fetch_catalog(
    runtime: &mut ClientRuntime,
    source: MeterSource,
    generation: u64,
) -> Result<(Arc<MeterCatalog>, bool)> {
    let state = runtime.feature_state();
    if let Some(catalog) = state.meter_catalogs.get(source, generation) {
        // 不跨次复用 HTTPS 升级状态，避免校外切回校内后直接请求校内不通的 HTTPS 端口。
        return Ok((catalog, false));
    }
    let catalog_url = url::Url::parse(parser::source_catalog_url(source))
        .map_err(|_| parser::failure("meter_catalog", "url_invalid"))?;
    let (response, upgraded_https) = get_meter_resource(
        &mut MeterReader::Session(runtime, generation),
        &catalog_url,
        parser::source_host(source),
        "宿舍电表目录",
    )
    .await?;
    let candidates = parser::candidates(&response.body, source)
        .map_err(|error| error.with_response(&response.body, Some(response.status)))?;
    let catalog = Arc::new(MeterCatalog {
        candidates,
        fetched_at: RealTimestamp::now(),
        generation,
    });
    let mut catalogs = state
        .meter_catalogs
        .0
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner);
    if state.dormitory.generation() == generation {
        catalogs.insert(source, Arc::clone(&catalog));
    }
    Ok((catalog, upgraded_https))
}

#[derive(Default)]
struct HostHttps {
    shsd: bool,
    xylktsd: bool,
}

impl HostHttps {
    const fn get(&self, source: MeterSource) -> bool {
        match source {
            MeterSource::Shsd => self.shsd,
            MeterSource::Xylktsd => self.xylktsd,
        }
    }

    fn set(&mut self, source: MeterSource, upgraded: bool) {
        if upgraded {
            match source {
                MeterSource::Shsd => self.shsd = true,
                MeterSource::Xylktsd => self.xylktsd = true,
            }
        }
    }
}

struct CatalogBatch {
    catalogs: Vec<Arc<MeterCatalog>>,
    https: HostHttps,
    expected_kinds: &'static [MeterKind],
    ac_error: Option<UbaaError>,
    lighting_error: Option<UbaaError>,
}

async fn load_catalogs(
    runtime: &mut ClientRuntime,
    dormitory: &DormitoryInfo,
    generation: u64,
) -> Result<CatalogBatch> {
    let mut batch = CatalogBatch {
        catalogs: Vec::new(),
        https: HostHttps::default(),
        expected_kinds: &[MeterKind::AirConditioning, MeterKind::Lighting],
        ac_error: None,
        lighting_error: None,
    };
    if dormitory.campus != parser::XUEYUANLU_CAMPUS {
        let (catalog, upgraded) = fetch_catalog(runtime, MeterSource::Shsd, generation).await?;
        batch.catalogs.push(catalog);
        batch.https.set(MeterSource::Shsd, upgraded);
        return Ok(batch);
    }
    // 学院路照明表在 shsd.buaa.edu.cn，空调表在 xylktsd.buaa.edu.cn。
    let mut lane = runtime.parallel_read();
    let (shsd, xyl) = tokio::join!(biased;
        fetch_catalog(runtime, MeterSource::Shsd, generation),
        fetch_catalog(&mut lane, MeterSource::Xylktsd, generation),
    );
    runtime.merge_read_context(lane);
    match shsd {
        Ok((catalog, upgraded)) => {
            batch.catalogs.push(catalog);
            batch.https.set(MeterSource::Shsd, upgraded);
        }
        Err(error) if is_catalog_side_failure(&error) => {
            batch.expected_kinds = &[MeterKind::AirConditioning];
            batch.lighting_error = Some(error);
        }
        Err(error) => return Err(error),
    }
    match xyl {
        Ok((catalog, upgraded)) => {
            batch.catalogs.push(catalog);
            batch.https.set(MeterSource::Xylktsd, upgraded);
        }
        Err(error) if is_catalog_side_failure(&error) => {
            if let Some(first) = batch.lighting_error {
                return Err(first);
            }
            batch.expected_kinds = &[MeterKind::Lighting];
            batch.ac_error = Some(error);
        }
        Err(error) => return Err(error),
    }
    Ok(batch)
}

async fn read_meters(
    runtime: &mut ClientRuntime,
    targets: &[CachedDormitoryMeter],
    https: &HostHttps,
    generation: u64,
) -> Vec<Result<ElectricityMeter>> {
    match targets {
        [first, second] => {
            let mut lane = runtime.parallel_read();
            let (a, b) = tokio::join!(biased;
                read_single_meter(runtime, first, https, generation),
                read_single_meter(&mut lane, second, https, generation),
            );
            runtime.merge_read_context(lane);
            vec![a, b]
        }
        [only] => vec![read_single_meter(runtime, only, https, generation).await],
        _ => Vec::new(),
    }
}

async fn read_single_meter(
    runtime: &mut ClientRuntime,
    target: &CachedDormitoryMeter,
    https: &HostHttps,
    generation: u64,
) -> Result<ElectricityMeter> {
    read_binding(
        &mut MeterReader::Session(runtime, generation),
        target,
        https.get(target.source),
    )
    .await
}

/// 只使用公开电表绑定，直接访问绑定所属的公开水电主机。
/// # Errors
/// 绑定无效、重定向不在允许范围、传输或解析失败。
pub async fn fetch_public_meter_reading(
    transport: &dyn crate::ports::HttpTransport,
    binding: &CachedDormitoryMeter,
) -> Result<ElectricityMeter> {
    if binding.id <= 0 {
        return Err(UbaaError::invalid_input("电表编号无效"));
    }
    read_binding(&mut MeterReader::Public(transport), binding, false).await
}
enum MeterReader<'a> {
    Session(&'a mut ClientRuntime, u64),
    Public(&'a dyn crate::ports::HttpTransport),
}
impl MeterReader<'_> {
    fn mode(&self) -> crate::domain::ConnectionMode {
        match self {
            Self::Session(runtime, _) => runtime.mode(),
            Self::Public(_) => crate::domain::ConnectionMode::Direct,
        }
    }
    async fn get(&mut self, url: &url::Url) -> Result<HttpResponse> {
        match self {
            Self::Public(transport) => {
                let response = transport.execute(HttpRequest::get(url.to_string())).await?;
                if response.final_url != url.as_str() {
                    return Err(parser::failure("meter_redirect", "final_url_unexpected")
                        .with_http_status(response.status));
                }
                Ok(response)
            }
            Self::Session(runtime, generation) => {
                let expected = runtime.url(url.as_str())?;
                let response = runtime
                    .request_with_pre_send_check(HttpRequest::get(expected.clone()), |rt| {
                        auth::check(rt, *generation)
                    })
                    .await?;
                auth::check_response(runtime, &response, &expected, *generation)?;
                Ok(response)
            }
        }
    }
}
async fn read_binding(
    reader: &mut MeterReader<'_>,
    target: &CachedDormitoryMeter,
    https: bool,
) -> Result<ElectricityMeter> {
    let mut url = url::Url::parse(parser::source_detail_url(target.source))
        .map_err(|_| parser::failure("meter_detail", "url_invalid"))?;
    if https {
        url.set_scheme("https")
            .map_err(|()| parser::failure("meter_detail", "url_invalid"))?;
    }
    url.query_pairs_mut()
        .append_pair("id", &target.id.to_string());
    let (response, _) = get_meter_resource(
        reader,
        &url,
        parser::source_host(target.source),
        "宿舍电表读数",
    )
    .await?;
    parser::meter(&response.body, target)
        .map_err(|error| error.with_response(&response.body, Some(response.status)))
}

enum CachedReadResult {
    Used {
        meters: Vec<ElectricityMeter>,
        meter_notice: Option<String>,
        meter_error: Option<UbaaError>,
    },
    Stale,
}

async fn try_cached_meters(
    runtime: &mut ClientRuntime,
    cached: &CachedDormitoryMeters,
    generation: u64,
) -> Result<CachedReadResult> {
    let mut meters = Vec::with_capacity(cached.meters.len());
    let mut problems = Vec::new();
    let mut meter_error = None;
    let readings = read_meters(runtime, &cached.meters, &HostHttps::default(), generation).await;
    for (target, reading) in cached.meters.iter().zip(readings) {
        match reading {
            Ok(meter) => meters.push(meter),
            Err(error) if is_stale_cached_meter_error(&error) => {
                tracing::info!(
                    meter = parser::meter_kind_label(target.kind),
                    code = ?error.code,
                    status = error.diagnostic().status,
                    reason = error.diagnostic().reason.as_deref(),
                    "缓存的宿舍电表绑定已失效，回源重拉目录"
                );
                return Ok(CachedReadResult::Stale);
            }
            Err(error) if is_meter_read_failure(&error) => {
                record_meter_error(
                    parser::meter_kind_label(target.kind),
                    error,
                    &mut problems,
                    &mut meter_error,
                );
            }
            Err(error) => return Err(error),
        }
    }
    let meter_notice = (!problems.is_empty()).then(|| problems.join("；"));
    Ok(CachedReadResult::Used {
        meters,
        meter_notice,
        meter_error,
    })
}

fn record_meter_error(
    label: &'static str,
    error: UbaaError,
    problems: &mut Vec<String>,
    meter_error: &mut Option<UbaaError>,
) {
    tracing::warn!(
        meter = label,
        code = ?error.code,
        status = error.diagnostic().status,
        reason = error.diagnostic().reason.as_deref(),
        "宿舍电表读取失败"
    );
    if meter_error.is_none() {
        *meter_error = Some(error.for_facade());
    }
    problems.push(format!("{label}电表读取失败，请稍后刷新"));
}

async fn fetch_meters(
    runtime: &mut ClientRuntime,
    dormitory: &DormitoryInfo,
    generation: u64,
    had_previous_cache: bool,
) -> Result<(
    Vec<ElectricityMeter>,
    Option<String>,
    Option<UbaaError>,
    MeterCacheUpdate,
)> {
    // 电表目录与读数接口为公开只读请求，绝不附带公寓 token 或 SSO 凭据。
    let batch = load_catalogs(runtime, dormitory, generation).await?;
    let (selected, match_problems, match_error) = parser::select_meters_for_kinds(
        dormitory,
        batch.catalogs.iter().flat_map(|c| &c.candidates),
        batch.expected_kinds,
    );
    let mut problems = Vec::new();
    let mut meter_error = None;
    if let Some(error) = batch.ac_error {
        record_meter_error("空调", error, &mut problems, &mut meter_error);
    }
    problems.extend(match_problems);
    if let Some(error) = batch.lighting_error {
        record_meter_error("照明", error, &mut problems, &mut meter_error);
    }
    if meter_error.is_none() {
        meter_error = match_error;
    }

    let mut meters = Vec::with_capacity(selected.len());
    let readings = read_meters(runtime, &selected, &batch.https, generation).await;
    for (target, reading) in selected.iter().zip(readings) {
        // 单表故障不影响另一块表。会话、路线恢复和跳转校验错误仍交给调用方。
        let reading = match reading {
            Ok(meter) => Ok(meter),
            Err(error)
                if is_meter_read_failure(&error)
                    || (error.code == ErrorCode::UpstreamChanged
                        && error.diagnostic().stage.as_deref() == Some("meter_detail")) =>
            {
                if is_stale_cached_meter_error(&error) {
                    runtime.feature_state().meter_catalogs.clear();
                }
                Err(error)
            }
            Err(error) => return Err(error),
        };
        match reading {
            Ok(meter) => meters.push(meter),
            Err(error) => record_meter_error(
                parser::meter_kind_label(target.kind),
                error,
                &mut problems,
                &mut meter_error,
            ),
        }
    }
    let meter_notice = (!problems.is_empty()).then(|| problems.join("；"));
    let cache = next_cache_update(
        dormitory,
        selected,
        meters.len(),
        meter_error.is_none(),
        had_previous_cache,
    );
    Ok((meters, meter_notice, meter_error, cache))
}

fn next_cache_update(
    dormitory: &DormitoryInfo,
    selected: Vec<CachedDormitoryMeter>,
    read_count: usize,
    no_error: bool,
    had_previous_cache: bool,
) -> MeterCacheUpdate {
    if no_error && selected.len() == 2 && read_count == 2 {
        let binding = CachedDormitoryMeters::from_dormitory(dormitory, selected);
        if binding.valid() {
            return MeterCacheUpdate::Store(binding);
        }
    }
    if had_previous_cache {
        MeterCacheUpdate::Invalidate
    } else {
        MeterCacheUpdate::None
    }
}

fn is_catalog_side_failure(error: &UbaaError) -> bool {
    is_meter_read_failure(error)
        || (error.code == ErrorCode::UpstreamChanged
            && error.diagnostic().stage.as_deref() == Some("meter_catalog"))
}

fn is_stale_cached_meter_error(error: &UbaaError) -> bool {
    error.code == ErrorCode::BusinessRejected
        || error.diagnostic().status == Some(500)
        || (error.code == ErrorCode::UpstreamChanged
            && error.diagnostic().stage.as_deref() == Some("meter_detail"))
}

fn is_meter_read_failure(error: &UbaaError) -> bool {
    matches!(
        error.code,
        ErrorCode::Timeout
            | ErrorCode::NetworkError
            | ErrorCode::UpstreamUnavailable
            | ErrorCode::PermissionDenied
            | ErrorCode::BusinessRejected
    ) && !error.is_zero_byte_connect_failure()
        && !error.is_campus_network_required()
}

fn meter_status_error(response: &HttpResponse, feature: &str) -> UbaaError {
    // 公开电表不使用学校登录凭据。WebVPN 登录拦截已由 check_response 识别。
    if response.status == 401 {
        return UbaaError::new(
            ErrorCode::PermissionDenied,
            ErrorKind::Upstream,
            false,
            format!("{feature}访问被拒绝"),
        )
        .with_diagnostic("meter", "http_unauthorized")
        .with_response(&response.body, Some(response.status));
    }
    crate::features::http::http_status_error(response, feature)
}

async fn get_meter_resource(
    reader: &mut MeterReader<'_>,
    direct_url: &url::Url,
    allowed_host: &str,
    feature: &'static str,
) -> Result<(HttpResponse, bool)> {
    let response = reader.get(direct_url).await?;
    if response.status == 200 {
        return Ok((response, direct_url.scheme() == "https"));
    }
    // 校外公网出口访问 shsd/xylktsd.buaa.edu.cn 时，HTTP 会 302 升级至同路径 HTTPS；
    // 校内路径可能直接返回 HTTP 200（HTTPS 端可能 TLS EOF），因此仅在收到 3xx 时按同主机白名单升级一次。
    if direct_url.scheme() == "http" && matches!(response.status, 301 | 302 | 303 | 307 | 308) {
        let location = response.header_first("location").ok_or_else(|| {
            parser::failure("meter_redirect", "location_missing").with_http_status(response.status)
        })?;
        let upgraded = auth::next_target(&response.final_url, location, reader.mode())?;
        if !is_valid_meter_https_upgrade(direct_url, &upgraded, allowed_host) {
            return Err(parser::failure("meter_redirect", "target_not_allowed")
                .with_http_status(response.status));
        }
        let upgraded_response = reader.get(&upgraded).await?;
        if upgraded_response.status == 200 {
            return Ok((upgraded_response, true));
        }
        return Err(meter_status_error(&upgraded_response, feature));
    }
    Err(meter_status_error(&response, feature))
}

fn is_valid_meter_https_upgrade(origin: &url::Url, target: &url::Url, allowed_host: &str) -> bool {
    origin.scheme() == "http"
        && crate::connection::is_valid_auth_target(target, &[allowed_host], true, &[])
        && target.fragment().is_none()
        && target.path() == origin.path()
        && target.query() == origin.query()
}

fn access_key(personsn: &str, sign_time: &str) -> String {
    hex::encode(Md5::digest(format!("{personsn}SQ{sign_time}").as_bytes()))
}
