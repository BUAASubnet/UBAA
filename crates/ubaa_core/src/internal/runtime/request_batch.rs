//! 同一运行时的只读小批次，所有请求完成后统一处理响应 Cookie。
use futures_util::stream::{self, StreamExt as _};

use super::{ClientRuntime, ErrorCode, HttpRequest, HttpResponse, Result, SystemTime};
use crate::domain::ConnectionMode;
use crate::error::UbaaError;
use crate::routing::is_campus_network_page;

impl ClientRuntime {
    pub(crate) async fn download_stream(
        &mut self,
        mut request: HttpRequest,
        destination: &std::path::Path,
        limit: u64,
        session_cookies: bool,
    ) -> Result<crate::ports::StreamDownload> {
        let mut sink = crate::ports::StreamSink::new(destination, limit)?;
        let now = self.now();
        if session_cookies {
            self.prepare_request_cookie(&mut request, now)?;
        }
        self.check_authentication_scope()?;
        let permit = self.ensure_session_revision_with_permit()?;
        let url = request.url.clone();
        self.check_school_requests_async().await?;
        let transport = self.transport();
        let pending = transport.download_stream(request, &mut sink);
        drop(permit);
        let result = self.capture_transport(pending).await;
        let head = self.finish_request_response(result, &url, session_cookies.then_some(now))?;
        if self.readonly_generation.is_none() {
            self.ensure_session_revision_skipping_shared_account()?;
        }
        let deliver = || {
            self.ensure_readonly_generation()?;
            self.check_operation_controls()?;
            sink.deliver(head)
        };
        let shared_account = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if let Some(guard) = &shared_account {
            guard.with_current(deliver)?
        } else {
            deliver()
        }
    }

    pub(super) fn prepare_request_cookie(
        &mut self,
        request: &mut HttpRequest,
        now: SystemTime,
    ) -> Result<()> {
        let cookie = self.with_jar_write(|jar| jar.cookie_header(&request.url, now))?;
        if !cookie.is_empty() {
            request.headers.insert("Cookie".into(), cookie);
        }
        Ok(())
    }

    pub(super) async fn send_prepared_request_async(
        &self,
        request: HttpRequest,
    ) -> Result<futures_util::future::BoxFuture<'_, Result<HttpResponse>>> {
        self.check_authentication_scope()?;
        let shared_account = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        let permit = if self.readonly_generation.is_some() {
            self.ensure_session_revision_with_permit()?
        } else {
            shared_account
                .as_ref()
                .map(crate::facade::SharedAccountGuard::acquire)
                .transpose()?
        };
        self.check_school_requests_async().await?;
        let use_fast =
            self.ctx.use_fast_connect || crate::facade::operation_control::fast_connect();
        let transport = self.transport();
        let pending = async move {
            if use_fast {
                transport.execute_with_fast_connect(request).await
            } else {
                transport.execute(request).await
            }
        };
        drop(permit);
        Ok(self.capture_transport(Box::pin(pending)))
    }

    pub(super) fn finish_request_response(
        &mut self,
        result: Result<HttpResponse>,
        request_url: &str,
        cookie_time: Option<SystemTime>,
    ) -> Result<HttpResponse> {
        let result = match result {
            Ok(response) => Ok(response),
            Err(error) => {
                if matches!(error.code, ErrorCode::NetworkError | ErrorCode::Timeout)
                    && let Some(domain) = request_domain(request_url)
                {
                    crate::transport::context::record_task_failure_domain(&domain);
                    self.ctx.network_failure_domain = Some(domain);
                }
                Err(error)
            }
        };
        let response = result?;
        if self.authentication_revoked() {
            return Err(if self.has_local_session() {
                UbaaError::replaced_session()
            } else {
                UbaaError::authentication_required("主会话已失效")
            });
        }
        let shared_account = self
            .shared
            .shared_account
            .read()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .clone();
        if self.readonly_generation.is_some() {
            self.ensure_session_revision()?;
        } else if let Some(scope) = &shared_account {
            scope.check()?;
        }
        self.check_authentication_scope()?;
        let response = self.check_campus_network_page(response, request_url)?;
        if let Some(domain) = request_domain(request_url) {
            crate::transport::context::record_task_reached_domain(&domain);
            self.ctx.reached_domains.insert(domain);
        }
        if let Some(now) = cookie_time {
            self.with_jar_write(|jar| jar.store_response(&response, request_url, now))?;
        }
        Ok(response)
    }

    pub(super) fn check_campus_network_page(
        &mut self,
        response: HttpResponse,
        request_url: &str,
    ) -> Result<HttpResponse> {
        if self.is_campus_network_page(&response) {
            if let Some(domain) = request_domain(request_url) {
                crate::transport::context::record_task_failure_domain(&domain);
                self.ctx.network_failure_domain = Some(domain);
            } else {
                self.ctx.network_failure_domain = None;
            }
            return Err(UbaaError::campus_network_required(response.status));
        }
        Ok(response)
    }

    pub(super) fn observe_campus_network_page(
        &mut self,
        response: &HttpResponse,
        request_url: &str,
    ) {
        if self.is_campus_network_page(response) {
            let domain = request_domain(request_url);
            if let Some(domain) = &domain {
                crate::transport::context::record_task_failure_domain(domain);
            }
            self.ctx.network_failure_domain = domain;
            self.ctx.campus_network_write_status = Some(response.status);
            if let Some(observer) = self
                .shared
                .campus_network_write_observer
                .read()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .as_ref()
            {
                observer.store(response.status, std::sync::atomic::Ordering::Release);
            }
        }
    }

    fn is_campus_network_page(&self, response: &HttpResponse) -> bool {
        self.mode() == ConnectionMode::Direct
            && is_campus_network_page(response.status, &response.body)
    }

    /// 仅供已选定课程的详情 GET 使用（`buffer_unordered(4)`）；所有并发项收尾后才交还响应。
    pub(crate) async fn request_judge_details(
        &mut self,
        mut requests: Vec<HttpRequest>,
    ) -> Result<Vec<Result<HttpResponse>>> {
        let now = self.now();
        for request in &mut requests {
            self.prepare_request_cookie(request, now)?;
        }
        let urls: Vec<_> = requests.iter().map(|r| r.url.clone()).collect();
        let this: &Self = self;
        let mut indexed: Vec<(usize, Result<HttpResponse>)> =
            stream::iter(requests.into_iter().enumerate())
                .map(|(index, request)| async move {
                    let outcome = match this.send_prepared_request_async(request).await {
                        Ok(pending) => pending.await,
                        Err(error) => Err(error),
                    };
                    (index, outcome)
                })
                .buffer_unordered(4)
                .collect()
                .await;
        indexed.sort_by_key(|(index, _)| *index);
        Ok(indexed
            .into_iter()
            .zip(urls)
            .map(|((_, response), url)| self.finish_request_response(response, &url, Some(now)))
            .collect())
    }
}

pub(super) fn request_domain(request_url: &str) -> Option<String> {
    crate::connection::from_webvpn_url(request_url)
        .ok()
        .and_then(|url| url::Url::parse(&url).ok())
        .and_then(|url| url.host_str().map(str::to_owned))
}
