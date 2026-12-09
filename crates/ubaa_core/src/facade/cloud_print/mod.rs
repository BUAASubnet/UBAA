//! 图书馆云打印的原生宿主合同。
#![allow(clippy::missing_errors_doc)]

use std::future::Future;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU16, Ordering};

use futures_util::{StreamExt as _, stream, stream::FuturesUnordered};

use crate::connection::RouteResolution;
use crate::domain::ConnectionMode;
use crate::error::{ErrorCode, Result, UbaaError};
use crate::features::cloud_print::{self, auth, read};
use crate::runtime::ClientRuntime;

use super::command_executor::WriteCommandSpec;
use super::routing::read_with_fallback;
use super::{Routed, RoutedError, RoutedResult, UbaaClient, types::Operation};
use crate::auth::tree::SubsystemKind;
use crate::routing::domains::RouteTarget;

macro_rules! print_read {
    ($client:ident, |$runtime:ident| $read:expr) => {{
        let resolution = $client.print_route().await?;
        let (resolution, result) = read_with_fallback!(
            $client,
            resolution,
            |result: &Result<Result<_>>| matches!(result, Ok(Ok(_))),
            {
                let mut retry = true;
                loop {
                    let mut runtime = $client.print_runtime(resolution.mode).await?;
                    let $runtime = &mut runtime;
                    let result = $read;
                    if let Err(error) = $client.guard_print_ownership($runtime) {
                        break Ok(Err(error));
                    }
                    let result = $client.finish_print_read(resolution.mode, result);
                    if !retry
                        || !result
                            .as_ref()
                            .is_err_and(|error| error.code == ErrorCode::AuthenticationRequired)
                    {
                        break result.map(Ok);
                    }
                    retry = false;
                }
            }
        );
        $client
            .guard_latest_session_ownership()
            .map_err(|error| super::routing::routed_error(error, resolution))?;
        routed(resolution, result.and_then(std::convert::identity))
    }};
}

pub struct PrintDocument {
    pub id: String,
    pub name: String,
    pub date: String,
    pub time: String,
    pub bytes: Option<u64>,
    pub pages: Option<u32>,
    pub copies: Option<u64>,
    pub expired: bool,
}

pub struct PrintStation {
    pub name: String,
    pub group: Option<String>,
    pub state: String,
    pub papers: Vec<String>,
    pub capabilities: Vec<String>,
}

pub struct PrintRecord {
    pub date: String,
    pub time: String,
    pub pages: u64,
    pub paper: Option<String>,
    pub free_cents: i64,
    pub card_cents: i64,
    pub other_cents: i64,
}

pub struct PrintRecords {
    pub items: Vec<PrintRecord>,
    pub total_pages: u32,
}

pub struct PrintFile {
    pub path: PathBuf,
    pub name: String,
}

#[derive(Clone, Copy)]
pub struct PrintOptions {
    pub color: bool,
    pub paper: i32,
    pub duplex: u8,
    pub copies: u32,
    pub pages: Option<(u32, u32)>,
}

impl PrintOptions {
    fn validate(self) -> Result<()> {
        if !matches!(self.paper, -1 | 8 | 9)
            || !matches!(self.duplex, 1..=3)
            || !(1..=999).contains(&self.copies)
            || self.pages.is_some_and(|(from, to)| from == 0 || from > to)
        {
            return Err(UbaaError::invalid_input("打印参数无效"));
        }
        Ok(())
    }
}

impl UbaaClient {
    async fn print_route(&self) -> std::result::Result<RouteResolution, RoutedError> {
        self.resolve_operation(Operation::CloudPrint).await
    }

    async fn print_runtime(&self, mode: ConnectionMode) -> Result<ClientRuntime> {
        let _login = self.cloud_print_login.lock().await;
        Box::pin(self.ensure_route_owner(mode)).await?;
        let parent = self.runtime_for(mode);
        parent.ensure_primary_client()?;
        crate::features::require_session(&parent)?;
        let generation = parent.authentication_generation();
        {
            let mut slot = self
                .cloud_print
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if let Some(runtime) = slot.as_ref().filter(|runtime| {
                runtime.mode() == mode
                    && !runtime.authentication_revoked()
                    && runtime.authentication_generation() == generation
                    && runtime.ensure_session_revision().is_ok()
            }) {
                return Ok(runtime.fork_with_cookie_filter(|_| true));
            }
            *slot = None;
        }
        let mut runtime = parent.fork_with_cookie_filter(|c| {
            mode == ConnectionMode::WebVpn
                && matches!(
                    c.domain.trim_start_matches('.'),
                    "d.buaa.edu.cn" | "buaa.edu.cn"
                )
        });
        let mut sso = (mode == ConnectionMode::Direct).then(|| {
            parent.fork_with_cookie_filter(|c| {
                matches!(
                    c.domain.trim_start_matches('.'),
                    "sso.buaa.edu.cn" | "buaa.edu.cn"
                )
            })
        });
        auth::login(&mut runtime, sso.as_mut()).await?;
        let mut slot = self
            .cloud_print
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        self.guard_print_ownership(&runtime)?;
        let result = runtime.fork_with_cookie_filter(|_| true);
        *slot = Some(Box::new(runtime));
        Ok(result)
    }

    fn guard_print_ownership(&self, runtime: &ClientRuntime) -> Result<()> {
        self.guard_latest_session_ownership()?;
        if runtime.authentication_revoked()
            || self.state_for(runtime.mode()).authentication_generation()
                != runtime.authentication_generation()
        {
            return Err(super::routing::authentication_required());
        }
        Ok(())
    }

    fn finish_print_read<T>(&self, mode: ConnectionMode, result: Result<T>) -> Result<T> {
        if result
            .as_ref()
            .is_err_and(|error| error.code == ErrorCode::AuthenticationRequired)
        {
            let mut guard = self
                .cloud_print
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner);
            if guard.as_ref().is_some_and(|runtime| runtime.mode() == mode) {
                *guard = None;
            }
        }
        result
    }

    fn clear_print_on_auth_error<T>(&self, result: Result<T>) -> Result<T> {
        if result
            .as_ref()
            .is_err_and(|error| error.code == ErrorCode::AuthenticationRequired)
        {
            *self
                .cloud_print
                .lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
        }
        result
    }

    pub async fn cloud_print_documents(&self, scans: bool) -> RoutedResult<Vec<PrintDocument>> {
        print_read!(self, |runtime| read::documents(runtime, scans).await)
    }

    pub async fn cloud_print_preview(&self, id: &str, page: u32) -> RoutedResult<Vec<u8>> {
        print_read!(self, |runtime| async {
            let jobs = read::documents(runtime, false).await?;
            read::preview(runtime, find(&jobs, id)?, page).await
        }
        .await)
    }

    pub async fn cloud_print_scan(&self, id: &str) -> RoutedResult<Vec<u8>> {
        print_read!(self, |runtime| async {
            let jobs = read::documents(runtime, true).await?;
            read::scan_download(runtime, find(&jobs, id)?).await
        }
        .await)
    }

    pub async fn cloud_print_scan_to_file(
        &self,
        id: &str,
        output_path: &std::path::Path,
    ) -> RoutedResult<()> {
        validate_scan_output_path(output_path).map_err(unrouted)?;
        let routed = self.cloud_print_scan(id).await?;
        let resolution = routed.resolution;
        write_scan_file(output_path, routed.data)
            .await
            .map_err(|error| super::routing::routed_error(error, resolution))?;
        Ok(Routed {
            data: (),
            resolution,
        })
    }

    /// 并发下载同账号的扫描原件，按传入顺序合并成一个 PDF。
    pub async fn cloud_print_scan_pdf(&self, ids: Vec<String>) -> RoutedResult<Vec<u8>> {
        if ids.len() < 2 {
            return Err(unrouted(UbaaError::invalid_input("请至少选择两份扫描 PDF")));
        }
        print_read!(self, |runtime| merge_scan_batch(runtime, &ids).await)
    }

    /// 并发下载并合并扫描 PDF 后直接落盘到调用方提供的路径，避免大数组跨 FFI 复制。
    pub async fn cloud_print_scan_pdf_to_file(
        &self,
        ids: Vec<String>,
        output_path: &std::path::Path,
    ) -> RoutedResult<()> {
        validate_scan_output_path(output_path).map_err(unrouted)?;
        let routed = self.cloud_print_scan_pdf(ids).await?;
        let resolution = routed.resolution;
        write_scan_file(output_path, routed.data)
            .await
            .map_err(|error| super::routing::routed_error(error, resolution))?;
        Ok(Routed {
            data: (),
            resolution,
        })
    }

    /// 每个目标都从当前账号的最新列表解析；结果按请求顺序返回（经由 `CommandExecutor` 串行执行）。
    pub async fn cloud_print_delete(
        &self,
        scans: bool,
        ids: Vec<String>,
    ) -> RoutedResult<Vec<Result<()>>> {
        if let Err(err) = valid_count(ids.len()) {
            return Err(unrouted(err));
        }
        self.execute_command_write_with_client(
            WriteCommandSpec {
                target: RouteTarget::CloudPrint,
                subsystem: Some(SubsystemKind::CloudPrint),
                impacts: Vec::new(),
                extra_queries: Vec::new(),
                singleflight_domains: &["cloud_print"],
                resource_name: "cloud_print",
            },
            move |client, rt| {
                let ids = ids.clone();
                Box::pin(async move {
                    let mode = rt.mode();
                    let mut runtime = client.print_runtime(mode).await?;
                    match read::documents(&mut runtime, scans).await {
                        Ok(jobs) => {
                            rt.begin_non_idempotent_operation();
                            let (out, any_crossed) =
                                delete_batch(&mut runtime, &jobs, scans, &ids).await;
                            if any_crossed {
                                rt.ctx.non_idempotent_boundary_crossed = true;
                            }
                            if !any_crossed
                                && let Some(retryable) = first_batch_recoverable_error(&out)
                            {
                                return client.clear_print_on_auth_error(Err(retryable));
                            }
                            Ok(out)
                        }
                        Err(error) => client.clear_print_on_auth_error(Err(error)),
                    }
                })
            },
        )
        .await
    }

    /// 单批最多四个文档同时上传；各请求单次发送且不复用响应 Cookie（经由 `CommandExecutor`）。
    pub async fn cloud_print_upload(
        &self,
        files: Vec<PrintFile>,
        options: PrintOptions,
    ) -> RoutedResult<Vec<Result<()>>> {
        if let Err(err) = valid_count(files.len()).and_then(|()| options.validate()) {
            return Err(unrouted(err));
        }
        self.execute_command_write_with_client(
            WriteCommandSpec {
                target: RouteTarget::CloudPrint,
                subsystem: Some(SubsystemKind::CloudPrint),
                impacts: Vec::new(),
                extra_queries: Vec::new(),
                singleflight_domains: &["cloud_print"],
                resource_name: "cloud_print",
            },
            move |client, rt| {
                let files: Vec<PrintFile> = files
                    .iter()
                    .map(|f| PrintFile {
                        path: f.path.clone(),
                        name: f.name.clone(),
                    })
                    .collect();
                Box::pin(async move {
                    let mode = rt.mode();
                    let runtime = client.print_runtime(mode).await?;
                    rt.begin_non_idempotent_operation();
                    let (out, any_crossed) = upload_batch(&runtime, files, options).await;
                    if any_crossed {
                        rt.ctx.non_idempotent_boundary_crossed = true;
                    }
                    if !any_crossed && let Some(retryable) = first_batch_recoverable_error(&out) {
                        return client.clear_print_on_auth_error(Err(retryable));
                    }
                    Ok(out)
                })
            },
        )
        .await
    }

    pub async fn cloud_print_stations(&self) -> RoutedResult<Vec<PrintStation>> {
        print_read!(self, |runtime| read::stations(runtime).await)
    }

    pub async fn cloud_print_records(
        &self,
        begin: &str,
        end: &str,
        kind: u8,
        page: u32,
    ) -> RoutedResult<PrintRecords> {
        print_read!(self, |runtime| read::records(
            runtime, begin, end, kind, page
        )
        .await)
    }
}

// 只补充本次路由元数据，打印站认证失败仍由原有独立会话收尾处理。
fn routed<T>(resolution: RouteResolution, result: Result<T>) -> RoutedResult<T> {
    result
        .map(|data| Routed { data, resolution })
        .map_err(|error| super::routing::routed_error(error, resolution))
}

fn unrouted(error: UbaaError) -> RoutedError {
    RoutedError {
        error,
        resolution: None,
    }
}

fn validate_scan_output_path(output_path: &std::path::Path) -> Result<()> {
    if output_path.as_os_str().is_empty() || !output_path.is_absolute() {
        return Err(UbaaError::invalid_input("扫描输出路径无效"));
    }
    Ok(())
}

async fn write_scan_file(output_path: &std::path::Path, bytes: Vec<u8>) -> Result<()> {
    let path = output_path.to_path_buf();
    tokio::task::spawn_blocking(move || {
        std::fs::write(&path, &bytes).map_err(|_| UbaaError::invalid_input("无法保存扫描文件"))
    })
    .await
    .map_err(|_| UbaaError::invalid_input("无法保存扫描文件"))?
}

async fn merge_scan_batch(runtime: &mut ClientRuntime, ids: &[String]) -> Result<Vec<u8>> {
    let jobs = read::documents(runtime, true).await?;
    let mut seen = std::collections::HashSet::new();
    let mut targets = Vec::with_capacity(ids.len());
    let mut size = 0_u64;
    for id in ids {
        let job = find(&jobs, id)?;
        if !seen.insert(id) || job.expired {
            return Err(UbaaError::invalid_input("扫描件已过期或重复，本组未保存"));
        }
        size = size.saturating_add(job.bytes.unwrap_or_default());
        targets.push(job);
    }
    if size > 128 * 1024 * 1024 {
        return Err(UbaaError::invalid_input(
            "扫描原件合计超过 128 MiB，本组未保存",
        ));
    }
    let parts = run_four_ordered(targets, |job| {
        let mut lane = runtime.fork_with_cookie_filter(|_| true);
        async move { read::scan_download(&mut lane, job).await }
    })
    .await;
    let parts = parts.into_iter().collect::<Result<Vec<_>>>()?;
    runtime.ensure_session_revision()?;
    let pdf = tokio::task::spawn_blocking(move || cloud_print::pdf::merge_scan_pdfs(parts))
        .await
        .map_err(|_| UbaaError::invalid_input("无法合并扫描 PDF，本组未保存"))??;
    runtime.ensure_session_revision()?;
    Ok(pdf)
}

async fn delete_batch(
    runtime: &mut ClientRuntime,
    jobs: &[PrintDocument],
    scans: bool,
    ids: &[String],
) -> (Vec<Result<()>>, bool) {
    let mut seen = std::collections::HashSet::new();
    let targets: Vec<_> = ids
        .iter()
        .map(|id| {
            if seen.insert(id.as_str()) {
                find(jobs, id)
            } else {
                Err(UbaaError::invalid_input("重复的文档"))
            }
        })
        .collect();
    let mut results = Vec::with_capacity(ids.len());
    let mut any_crossed = false;
    for target in targets {
        runtime.begin_non_idempotent_operation();
        let result = match target {
            Ok(job) => read::delete(runtime, job, scans).await,
            Err(error) => Err(error),
        };
        if runtime.take_non_idempotent_boundary_crossed() {
            any_crossed = true;
        }
        let skipped = result.as_ref().err().and_then(|error| {
            if error.is_campus_network_required() {
                error
                    .diagnostic()
                    .status
                    .map(UbaaError::campus_network_unattempted)
            } else {
                None
            }
        });
        results.push(result);
        if let Some(error) = skipped {
            results.resize_with(ids.len(), || Err(error.clone()));
            break;
        }
    }
    (results, any_crossed)
}

async fn upload_batch(
    runtime: &ClientRuntime,
    files: Vec<PrintFile>,
    options: PrintOptions,
) -> (Vec<Result<()>>, bool) {
    let stop_status = std::sync::Arc::new(AtomicU16::new(0));
    let send = |(index, file): (usize, PrintFile)| {
        let mut lane = runtime.fork_with_cookie_filter(|_| true);
        lane.observe_campus_network_writes_with(stop_status.clone());
        let stop_status = stop_status.clone();
        async move {
            lane.begin_non_idempotent_operation();
            let result =
                cloud_print::send_upload(&mut lane, &file.path, &file.name, options, || {
                    match stop_status.load(Ordering::Acquire) {
                        0 => Ok(()),
                        status => Err(UbaaError::campus_network_unattempted(status)),
                    }
                })
                .await;
            let crossed = lane.take_non_idempotent_boundary_crossed();
            (index, result, crossed)
        }
    };
    let mut pending = files.into_iter().enumerate();
    let mut results = Vec::with_capacity(pending.len());
    let mut any_crossed = false;
    let mut active: FuturesUnordered<_> = pending.by_ref().take(4).map(send).collect();
    while let Some((index, result, crossed)) = active.next().await {
        if crossed {
            any_crossed = true;
        }
        results.push((index, result));
        if stop_status.load(Ordering::Acquire) == 0
            && let Some(file) = pending.next()
        {
            active.push(send(file));
        }
    }
    let status = stop_status.load(Ordering::Acquire);
    results.extend(
        pending.map(|(index, _)| (index, Err(UbaaError::campus_network_unattempted(status)))),
    );
    results.sort_unstable_by_key(|(index, _)| *index);
    (
        results.into_iter().map(|(_, result)| result).collect(),
        any_crossed,
    )
}

fn first_batch_recoverable_error(results: &[Result<()>]) -> Option<UbaaError> {
    if results.is_empty() || results.iter().any(Result::is_ok) {
        return None;
    }
    results.iter().find_map(|item| {
        item.as_ref().err().and_then(|err| {
            if err.code == ErrorCode::AuthenticationRequired
                || err.is_campus_network_required()
                || err.is_zero_byte_connect_failure()
            {
                Some(err.clone())
            } else {
                None
            }
        })
    })
}

fn valid_count(count: usize) -> Result<()> {
    if (1..=20).contains(&count) {
        Ok(())
    } else {
        Err(UbaaError::invalid_input("每次请选择 1 至 20 个文档"))
    }
}

fn find<'a>(jobs: &'a [PrintDocument], id: &str) -> Result<&'a PrintDocument> {
    let mut matches = jobs.iter().filter(|job| job.id == id);
    let job = matches
        .next()
        .ok_or_else(|| UbaaError::invalid_input("该文档已不在列表中，请刷新"))?;
    if matches.next().is_some() {
        return Err(cloud_print::invalid());
    }
    Ok(job)
}

/// Free a lane as soon as any transfer completes and restore input order for the caller.
pub(crate) async fn run_four_ordered<T, R, F>(files: Vec<T>, send: impl FnMut(T) -> F) -> Vec<R>
where
    F: Future<Output = R>,
{
    let mut send = send;
    let mut results = stream::iter(files.into_iter().enumerate())
        .map(|(index, file)| {
            let send = send(file);
            async move { (index, send.await) }
        })
        .buffer_unordered(4)
        .collect::<Vec<_>>()
        .await;
    results.sort_unstable_by_key(|(index, _)| *index);
    results.into_iter().map(|(_, result)| result).collect()
}

#[cfg(all(test, feature = "test-contract"))]
mod tests {
    use super::*;
    use crate::connection::{GatewayProbe, NetworkState};
    use crate::facade::testing::{
        FileSessionStore, HttpRequest, HttpResponse, HttpTransport, RouteConfig,
    };
    use std::sync::Arc;
    use tokio::sync::Notify;

    struct Campus;
    impl GatewayProbe for Campus {
        fn probe(&self, _: std::time::Duration) -> NetworkState {
            NetworkState::Campus
        }
    }

    #[derive(Clone)]
    struct PrintTransport {
        entered: Arc<Notify>,
        release: Arc<Notify>,
    }

    #[async_trait::async_trait]
    impl HttpTransport for PrintTransport {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            if request.url.contains("/PrintJob/Get") {
                self.entered.notify_one();
                self.release.notified().await;
            }
            Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"code":0,"result":[]}"#.to_vec(),
            ))
        }
    }

    #[tokio::test]
    async fn print_read_rejects_a_response_after_logout() {
        let root = crate::test_tmp::test_temp_dir("ubaa_print_logout_ownership").unwrap();
        let entered = Arc::new(Notify::new());
        let release = Arc::new(Notify::new());
        let transport = PrintTransport {
            entered: Arc::clone(&entered),
            release: Arc::clone(&release),
        };
        let client = UbaaClient::with_routing(
            transport.clone(),
            transport,
            FileSessionStore::new(&root).unwrap(),
            RouteConfig::default(),
            Campus,
        )
        .unwrap();
        let mut parent = client.runtime_for(ConnectionMode::Direct);
        parent.refresh_authentication(&mut || {}).unwrap();
        *client.cloud_print.lock().unwrap() =
            Some(Box::new(parent.fork_with_cookie_filter(|_| false)));
        let mut reading = std::pin::pin!(client.cloud_print_documents(false));
        let error = tokio::time::timeout(std::time::Duration::from_secs(2), async {
            tokio::select! {
                _ = &mut reading => panic!("云打印请求未进入网络阶段"),
                () = entered.notified() => {}
            }
            client.logout().await.unwrap();
            release.notify_one();
            match reading.await {
                Err(error) => error,
                Ok(_) => panic!("注销后不得返回旧会话的打印任务"),
            }
        })
        .await
        .unwrap();
        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
    }
}
