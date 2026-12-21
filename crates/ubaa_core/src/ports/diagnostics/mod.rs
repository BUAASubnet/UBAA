//! 用户主动导出的学校请求诊断，仅保存在当前客户端的内存中。
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};
use std::time::{Instant, SystemTime, UNIX_EPOCH};

use async_trait::async_trait;
use serde_json::{Value, json};

use super::{HttpFileRange, HttpRequest, HttpResponse, HttpTransferObserver, HttpTransport};
use crate::{
    domain::{ConnectionMode, UserProfile},
    error::Result,
    facade::SharedAccountGuard,
};
use projection::AddressProjection;
#[cfg(feature = "local-maintainer-diagnostics")]
mod local;
mod projection;

#[derive(Clone, Copy, Default)]
enum CaptureMode {
    #[default]
    Sanitized,
    #[cfg(feature = "local-maintainer-diagnostics")]
    LocalMaintainer,
}

impl CaptureMode {
    fn url(self, raw: &str, address: AddressProjection, pii: &[String]) -> String {
        match self {
            Self::Sanitized => projection::url(raw, address, pii),
            #[cfg(feature = "local-maintainer-diagnostics")]
            Self::LocalMaintainer => raw.to_owned(),
        }
    }

    fn response(
        self,
        raw: &HttpResponse,
        capture: &str,
        address: AddressProjection,
        pii: &[String],
    ) -> Value {
        match self {
            Self::Sanitized => projection::response(raw, capture, address, pii),
            #[cfg(feature = "local-maintainer-diagnostics")]
            Self::LocalMaintainer => local::response(raw, capture),
        }
    }

    const fn redaction(self) -> (bool, &'static str) {
        match self {
            Self::Sanitized => (true, "pii_and_credentials"),
            #[cfg(feature = "local-maintainer-diagnostics")]
            Self::LocalMaintainer => (false, "none_local_maintainer"),
        }
    }
}

const MAX_BYTES: usize = 4 * 1024 * 1024;
const MAX_RECORDS: usize = 256;

/// 请求诊断的本机内存缓冲。
#[derive(Clone, Default)]
pub struct RawDiagnostics(Arc<Mutex<Journal>>);

#[derive(Default)]
struct Journal {
    mode: Option<CaptureMode>,
    state: SessionState,
    awaiting_account_acceptance: bool,
    started_ms: u64,
    generation: u64,
    capture_epoch: u64,
    binding: Option<Arc<SharedBinding>>,
    account: Option<VerifiedAccount>,
    attempt: u64,
    sequence: u64,
    dropped: u64,
    completed: u64,
    bytes: usize,
    records: VecDeque<Record>,
}

#[derive(Default, PartialEq, Eq)]
enum SessionState {
    #[default]
    Open,
    SignedOut,
    Closed,
}

struct VerifiedAccount {
    school_id: String,
    username: Option<String>,
    pii_values: Vec<String>,
}

struct SharedBinding {
    guard: SharedAccountGuard,
    username: Option<String>,
}

impl VerifiedAccount {
    fn remember(&mut self, profile: &UserProfile) {
        for value in [
            &profile.school_id,
            &profile.username,
            &profile.name,
            &profile.phone,
            &profile.email,
            &profile.id_card_number,
        ]
        .into_iter()
        .flatten()
        .map(|value| value.trim())
        .filter(|value| !value.is_empty())
        {
            self.pii_values.push(value.to_owned());
            if !value.is_ascii() {
                self.pii_values
                    .push(url::form_urlencoded::byte_serialize(value.as_bytes()).collect());
            }
        }
        self.pii_values
            .sort_unstable_by(|left, right| right.len().cmp(&left.len()).then(left.cmp(right)));
        self.pii_values.dedup();
    }

    fn matches(&self, expected: &str) -> bool {
        self.school_id == expected || self.username.as_deref() == Some(expected)
    }
}

struct Record {
    id: CaptureId,
    text: String,
    deferred: Option<Arc<DeferredRecord>>,
    bytes: usize,
}

struct DeferredRequestMeta {
    route: ConnectionMode,
    method: super::HttpMethod,
    url: String,
    address: AddressProjection,
    started_at_unix_ms: u64,
    elapsed_ms: u128,
}

struct DeferredRecord {
    meta: DeferredRequestMeta,
    outcome: DeferredOutcome,
}

enum DeferredOutcome {
    Response {
        response: HttpResponse,
        capture: &'static str,
    },
    TransportError {
        code: crate::error::ErrorCode,
        diagnostic: crate::error::ErrorDiagnostic,
    },
}

impl DeferredRecord {
    fn from_response(
        meta: DeferredRequestMeta,
        mode: CaptureMode,
        raw: &HttpResponse,
        capture: &'static str,
    ) -> Self {
        let mut headers = std::collections::BTreeMap::new();
        for (name, values) in &raw.headers {
            let strip =
                matches!(mode, CaptureMode::Sanitized) && projection::credential_header(name);
            if !strip {
                headers.insert(name.clone(), values.clone());
            }
        }
        Self {
            meta,
            outcome: DeferredOutcome::Response {
                response: HttpResponse {
                    status: raw.status,
                    final_url: raw.final_url.clone(),
                    headers,
                    body: raw.body.clone(),
                },
                capture,
            },
        }
    }

    fn approx_bytes(&self) -> usize {
        let outcome_bytes = match &self.outcome {
            DeferredOutcome::Response { response, .. } => {
                let header_bytes: usize = response
                    .headers
                    .iter()
                    .map(|(k, v)| k.len() + v.iter().map(String::len).sum::<usize>())
                    .sum();
                response.final_url.len() + header_bytes + response.body.len()
            }
            DeferredOutcome::TransportError { diagnostic, .. } => {
                diagnostic.reason.as_ref().map_or(0, String::len)
            }
        };
        self.meta.url.len() + outcome_bytes + 128
    }

    fn to_value(&self, mode: CaptureMode, request_id: u64, pii: &[String]) -> Value {
        let mut out = json!({
            "request_id": request_id,
            "route": self.meta.route,
            "method": self.meta.method,
            "url": mode.url(&self.meta.url, self.meta.address, pii),
            "started_at_unix_ms": self.meta.started_at_unix_ms,
            "elapsed_ms": self.meta.elapsed_ms,
        });
        match &self.outcome {
            DeferredOutcome::Response { response, capture } => {
                out["response"] = mode.response(response, capture, self.meta.address, pii);
            }
            DeferredOutcome::TransportError { code, diagnostic } => {
                out["transport_error"] = json!({"code": code, "diagnostic": diagnostic});
                if matches!(mode, CaptureMode::Sanitized) {
                    projection::sanitize_json(&mut out["transport_error"], "", pii);
                }
            }
        }
        out
    }
}

#[derive(Clone, Copy)]
struct CaptureId {
    generation: u64,
    capture_epoch: u64,
    attempt: Option<u64>,
    sequence: u64,
    mode: CaptureMode,
}

#[derive(Clone, Copy)]
pub(crate) struct ConfirmedOwner(u64);

#[derive(Clone)]
struct CaptureScope {
    diagnostics: RawDiagnostics,
    generation: u64,
    attempt: Option<u64>,
}

tokio::task_local! {
    static CAPTURE_SCOPE: CaptureScope;
}

/// 归属未核验的认证过程。Future 被取消或认证失败时随作用域丢弃。
#[derive(Clone)]
pub(crate) struct DiagnosticAttempt(CaptureScope);

impl DiagnosticAttempt {
    pub(crate) async fn scope<T>(&self, future: impl Future<Output = T>) -> T {
        CAPTURE_SCOPE.scope(self.0.clone(), future).await
    }

    pub(crate) fn confirm(
        self,
        profile: &UserProfile,
        current: impl FnOnce() -> bool,
    ) -> Option<ConfirmedOwner> {
        let school_id = profile
            .school_id
            .as_deref()
            .or(profile.username.as_deref())?;
        let mut journal = self.0.diagnostics.lock();
        if !journal.accepts(self.0.generation)
            || journal.awaiting_account_acceptance
            || journal
                .account
                .as_ref()
                .is_some_and(|bound| bound.school_id != school_id)
            || journal.expected_account().is_some_and(|expected| {
                school_id != expected && profile.username.as_deref() != Some(expected)
            })
            || !current()
        {
            return None;
        }
        journal
            .account
            .get_or_insert_with(|| VerifiedAccount {
                school_id: school_id.to_owned(),
                username: profile.username.clone(),
                pii_values: Vec::new(),
            })
            .remember(profile);
        self.0.publish(&mut journal);
        Some(ConfirmedOwner(self.0.generation))
    }

    pub(crate) fn confirm_profile(self, profile: &UserProfile) {
        let mut journal = self.0.diagnostics.lock();
        if journal.accepts(self.0.generation)
            && let Some(account) = journal.account.as_mut().filter(|account| {
                if let Some(id) = profile.school_id.as_deref() {
                    account.school_id == id.trim()
                } else {
                    profile
                        .username
                        .as_deref()
                        .is_some_and(|name| account.matches(name.trim()))
                }
            })
        {
            account.remember(profile);
            self.0.publish(&mut journal);
        }
    }
}

impl Drop for DiagnosticAttempt {
    fn drop(&mut self) {
        let mut journal = self.0.diagnostics.lock();
        if journal.generation != self.0.generation {
            return;
        }
        let mut bytes = 0;
        journal.records.retain(|record| {
            let discard = self.0.owns(&record.id);
            if discard {
                bytes += record.bytes;
            }
            !discard
        });
        journal.bytes -= bytes;
    }
}

impl CaptureScope {
    fn publish(&self, journal: &mut Journal) {
        for record in &mut journal.records {
            if self.owns(&record.id) {
                record.id.attempt = None;
            }
        }
    }

    fn owns(&self, id: &CaptureId) -> bool {
        id.generation == self.generation && id.attempt == self.attempt
    }
}

impl Journal {
    fn expected_account(&self) -> Option<&str> {
        self.binding.as_ref()?.username.as_deref()
    }

    fn accepts(&self, generation: u64) -> bool {
        generation == self.generation && self.state == SessionState::Open
    }

    fn next(&self, state: SessionState) -> Self {
        Self {
            mode: self.mode,
            started_ms: if self.mode.is_some() && state == SessionState::Open {
                now_ms()
            } else {
                0
            },
            state,
            generation: self.generation + 1,
            binding: self.binding.clone(),
            awaiting_account_acceptance: self.awaiting_account_acceptance,
            ..Self::default()
        }
    }
}

impl RawDiagnostics {
    fn lock(&self) -> std::sync::MutexGuard<'_, Journal> {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    /// 宿主装配或用户开关启用采集。不会发送请求或读取已有会话文件。
    pub fn enable(&self) {
        self.enable_mode(CaptureMode::Sanitized);
    }

    /// 停用采集并立即释放已缓冲记录，隔离停用前的在途请求并重置采集计数，保留账号归属代次。
    pub fn disable(&self) {
        let cleared = {
            let mut journal = self.lock();
            journal.mode = None;
            journal.started_ms = 0;
            journal.capture_epoch += 1;
            journal.sequence = 0;
            journal.completed = 0;
            journal.bytes = 0;
            journal.dropped = 0;
            std::mem::take(&mut journal.records)
        };
        drop(cleared);
    }

    /// 当前客户端是否处于开启采集状态。
    #[must_use]
    pub fn is_enabled(&self) -> bool {
        let journal = self.lock();
        journal.mode.is_some() && journal.state == SessionState::Open
    }

    /// 首次启用时选用维护者本机的原文模式。导出仅用于本机排查。
    #[cfg(feature = "local-maintainer-diagnostics")]
    pub fn enable_local_maintainer_capture(&self) {
        self.enable_mode(CaptureMode::LocalMaintainer);
    }

    fn enable_mode(&self, mode: CaptureMode) {
        let mut journal = self.lock();
        if journal.mode.is_none() && journal.state != SessionState::Closed {
            journal.started_ms = now_ms();
            journal.mode = Some(mode);
        }
    }

    /// 只在用户主动导出时调用。
    #[must_use]
    pub fn export_json(&self) -> String {
        let binding = self.lock().binding.clone();
        // 锁内只核对绑定快照。材料事务繁忙时这次导出直接返回空记录。
        let permit = binding
            .as_ref()
            .and_then(|binding| binding.guard.try_acquire_current().ok());
        let (snapshot_items, enabled, started_ms, dropped, sequence, completed, mode, pii) = {
            let journal = self.lock();
            let binding_confirmed = match (&binding, &journal.binding) {
                (None, None) => true,
                (Some(captured), Some(current)) => {
                    permit.is_some()
                        && Arc::ptr_eq(captured, current)
                        && journal.expected_account().is_some_and(|expected| {
                            journal
                                .account
                                .as_ref()
                                .is_some_and(|account| account.matches(expected))
                        })
                }
                _ => false,
            };
            let items: Vec<(u64, std::result::Result<String, Arc<DeferredRecord>>)> = journal
                .records
                .iter()
                .filter(|record| {
                    binding_confirmed
                        && record.id.attempt.is_none()
                        && journal.accepts(record.id.generation)
                })
                .map(|record| {
                    (
                        record.id.sequence,
                        match &record.deferred {
                            Some(deferred) => Err(Arc::clone(deferred)),
                            None => Ok(record.text.clone()),
                        },
                    )
                })
                .collect();
            (
                items,
                journal.mode.is_some() && journal.state == SessionState::Open,
                journal.started_ms,
                journal.dropped,
                journal.sequence,
                journal.completed,
                journal.mode.unwrap_or_default(),
                journal
                    .account
                    .as_ref()
                    .map_or_else(Vec::new, |account| account.pii_values.clone()),
            )
        };
        drop(permit);
        let records: Vec<Value> = snapshot_items
            .into_iter()
            .filter_map(|(sequence, item)| match item {
                Ok(text) => serde_json::from_str(&text).ok(),
                Err(deferred) => Some(deferred.to_value(mode, sequence, &pii)),
            })
            .collect();
        let (redacted, scope) = mode.redaction();
        json!({
            "capture_scope": "client_lifetime",
            "enabled": enabled,
            "started_at_unix_ms": started_ms,
            "exported_at_unix_ms": now_ms(),
            "max_records": MAX_RECORDS,
            "max_bytes": MAX_BYTES,
            "dropped_records": dropped,
            "started_requests": sequence,
            "completed_requests": completed,
            "unfinished_requests": sequence.saturating_sub(completed),
            "redacted": redacted,
            "redaction_scope": scope,
            "records": records,
        })
        .to_string()
    }

    /// 本机退出立即清空、停采，并废弃此前已开始的请求。
    pub fn end_local_session(&self) {
        self.advance(SessionState::SignedOut, false, |_| true);
    }

    /// 后端开始关闭时永久废弃此缓冲，无需等待业务锁。
    pub fn close(&self) {
        self.advance(SessionState::Closed, false, |_| true);
    }

    /// 显式登录在等待会话文件锁之前更换归属代次。
    pub(crate) fn begin_explicit(&self, generation: u64, current: impl FnOnce() -> bool) -> u64 {
        self.begin_login(generation, false, current)
    }

    pub(crate) fn begin_interactive(&self, generation: u64, current: impl FnOnce() -> bool) -> u64 {
        self.begin_login(generation, true, current)
    }

    fn begin_login(&self, generation: u64, defer: bool, current: impl FnOnce() -> bool) -> u64 {
        self.advance(SessionState::Open, defer, |observed| {
            observed == generation && current()
        })
        .unwrap_or(generation)
    }

    pub(crate) fn accept_interactive(
        &self,
        generation: u64,
        current: impl FnOnce() -> bool,
    ) -> bool {
        let mut journal = self.lock();
        if !journal.accepts(generation) || !journal.awaiting_account_acceptance || !current() {
            return false;
        }
        journal.awaiting_account_acceptance = false;
        true
    }

    /// 交互被撤销后恢复正常采集，暂存记录仍由调用方丢弃。
    pub(crate) fn discard_interactive(&self) {
        self.lock().awaiting_account_acceptance = false;
    }

    fn advance(
        &self,
        state: SessionState,
        defer: bool,
        current: impl FnOnce(u64) -> bool,
    ) -> Option<u64> {
        let mut journal = self.lock();
        if journal.state == SessionState::Closed || !current(journal.generation) {
            return None;
        }
        let mut next = journal.next(state);
        next.awaiting_account_acceptance = defer;
        let generation = next.generation;
        let previous = std::mem::replace(&mut *journal, next);
        drop(journal);
        drop(previous);
        Some(generation)
    }

    pub(crate) fn bind_shared_account(
        &self,
        guard: Option<SharedAccountGuard>,
        username: Option<String>,
    ) {
        let mut journal = self.lock();
        if journal.state == SessionState::Closed {
            return;
        }
        let binding = guard.map(|guard| {
            let username = username.or_else(|| {
                let previous = journal.binding.as_ref()?;
                previous
                    .guard
                    .same_scope(&guard)
                    .then(|| previous.username.clone())
                    .flatten()
            });
            Arc::new(SharedBinding { guard, username })
        });
        let expected = binding.as_ref().and_then(|bound| bound.username.as_deref());
        let clear = (journal.binding.is_some() && binding.is_none())
            || expected.is_some_and(|expected| {
                journal
                    .account
                    .as_ref()
                    .is_some_and(|account| !account.matches(expected))
            });
        let previous = clear.then(|| {
            let next = journal.next(if journal.state == SessionState::SignedOut {
                SessionState::SignedOut
            } else {
                SessionState::Open
            });
            std::mem::replace(&mut *journal, next)
        });
        journal.binding = binding;
        drop(journal);
        drop(previous);
    }

    pub(crate) fn generation(&self) -> u64 {
        self.lock().generation
    }

    pub(crate) fn pending(&self, generation: u64) -> DiagnosticAttempt {
        let mut journal = self.lock();
        journal.attempt += 1;
        DiagnosticAttempt(CaptureScope {
            diagnostics: self.clone(),
            generation,
            attempt: Some(journal.attempt),
        })
    }

    pub(crate) async fn capture_for<T>(
        &self,
        ConfirmedOwner(generation): ConfirmedOwner,
        future: impl Future<Output = T>,
    ) -> T {
        // 认证的待确认作用域优先于传输发起方原有的账号归属。
        if CAPTURE_SCOPE.try_with(|_| ()).is_err() {
            return CAPTURE_SCOPE
                .scope(
                    CaptureScope {
                        diagnostics: self.clone(),
                        generation,
                        attempt: None,
                    },
                    future,
                )
                .await;
        }
        future.await
    }

    fn begin(&self) -> Option<CaptureId> {
        CAPTURE_SCOPE
            .try_with(|scope| {
                if !Arc::ptr_eq(&self.0, &scope.diagnostics.0) {
                    return None;
                }
                let mut journal = self.lock();
                let mode = journal.mode?;
                if !journal.accepts(scope.generation) {
                    return None;
                }
                journal.sequence += 1;
                Some(CaptureId {
                    generation: scope.generation,
                    capture_epoch: journal.capture_epoch,
                    attempt: scope.attempt,
                    sequence: journal.sequence,
                    mode,
                })
            })
            .ok()
            .flatten()
    }

    #[cfg(test)]
    fn push(&self, id: &CaptureId, record: &Value) {
        let text = record.to_string();
        let bytes = text.len();
        self.push_record(
            id,
            Record {
                id: *id,
                text,
                deferred: None,
                bytes,
            },
        );
    }

    fn push_deferred(&self, id: &CaptureId, deferred: DeferredRecord) {
        let bytes = deferred.approx_bytes();
        self.push_record(
            id,
            Record {
                id: *id,
                text: String::new(),
                deferred: Some(Arc::new(deferred)),
                bytes,
            },
        );
    }

    fn record_dropped(&self, id: &CaptureId) {
        let mut journal = self.lock();
        if journal.mode.is_none()
            || journal.capture_epoch != id.capture_epoch
            || !journal.accepts(id.generation)
        {
            return;
        }
        journal.completed += 1;
        journal.dropped += 1;
    }

    fn push_record(&self, id: &CaptureId, record: Record) {
        let len = record.bytes;
        let mut journal = self.lock();
        if journal.mode.is_none()
            || journal.capture_epoch != id.capture_epoch
            || !journal.accepts(id.generation)
        {
            return;
        }
        journal.completed += 1;
        if len > MAX_BYTES {
            journal.dropped += 1;
            return;
        }
        if id.attempt.is_some() && journal.bytes + len > MAX_BYTES {
            let confirmed_bytes: usize = journal
                .records
                .iter()
                .filter(|record| record.id.attempt.is_none())
                .map(|record| record.bytes)
                .sum();
            if confirmed_bytes + len > MAX_BYTES {
                journal.dropped += 1;
                return;
            }
        }
        while journal.records.len() >= MAX_RECORDS || journal.bytes + len > MAX_BYTES {
            // 待确认记录不能挤掉已确认的故障现场。预算由两类记录共用。
            let pending = journal
                .records
                .iter()
                .position(|record| record.id.attempt.is_some());
            let Some(index) = pending.or_else(|| id.attempt.is_none().then_some(0)) else {
                journal.dropped += 1;
                return;
            };
            let removed = journal
                .records
                .remove(index)
                .expect("超限时缓冲有可淘汰记录");
            journal.bytes -= removed.bytes;
            journal.dropped += 1;
        }
        journal.bytes += len;
        // 请求可以并发完成，按开始顺序导出，方便关联认证与后续查询。
        let position = journal
            .records
            .iter()
            .position(|record| record.id.sequence > id.sequence)
            .unwrap_or(journal.records.len());
        journal.records.insert(position, record);
    }
}

fn now_ms() -> u64 {
    u64::try_from(
        SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap_or_default()
            .as_millis(),
    )
    .unwrap_or(u64::MAX)
}

pub(crate) struct RecordingTransport<T> {
    pub inner: T,
    pub diagnostics: RawDiagnostics,
    pub route: ConnectionMode,
}

impl<T: HttpTransport> RecordingTransport<T> {
    async fn capture<F>(
        &self,
        method: super::HttpMethod,
        url: String,
        address: AddressProjection,
        pending: F,
    ) -> Result<HttpResponse>
    where
        F: std::future::Future<Output = Result<HttpResponse>> + Send,
    {
        self.capture_response(method, url, address, async move {
            Ok((pending.await?, "complete"))
        })
        .await
    }

    async fn capture_response(
        &self,
        method: super::HttpMethod,
        url: String,
        address: AddressProjection,
        pending: impl std::future::Future<Output = Result<(HttpResponse, &'static str)>> + Send,
    ) -> Result<HttpResponse> {
        // 签到授权码和签名材料即使在维护者原文模式中也不能进入缓冲。
        if address == AddressProjection::Route && super::is_single_use_signin_request(&url) {
            return pending.await.map(|(response, _)| response);
        }
        let id = self.diagnostics.begin();
        let started = now_ms();
        let timer = Instant::now();
        let result = pending.await;
        if let Some(id) = id {
            let meta = DeferredRequestMeta {
                route: self.route,
                method,
                url,
                address,
                started_at_unix_ms: started,
                elapsed_ms: timer.elapsed().as_millis(),
            };
            match &result {
                Ok((response, capture)) => {
                    if response.body.len() > MAX_BYTES {
                        self.diagnostics.record_dropped(&id);
                    } else {
                        let deferred =
                            DeferredRecord::from_response(meta, id.mode, response, capture);
                        self.diagnostics.push_deferred(&id, deferred);
                    }
                }
                Err(error) => {
                    let deferred = DeferredRecord {
                        meta,
                        outcome: DeferredOutcome::TransportError {
                            code: error.code,
                            diagnostic: error.diagnostic().clone(),
                        },
                    };
                    self.diagnostics.push_deferred(&id, deferred);
                }
            }
        }
        result.map(|(response, _)| response)
    }

    async fn capture_upload(
        &self,
        request: HttpRequest,
        body: Option<HttpFileRange>,
        observer: Arc<dyn HttpTransferObserver>,
        address: AddressProjection,
    ) -> Result<HttpResponse> {
        self.capture(
            request.method,
            request.url.clone(),
            address,
            self.inner.upload(request, body, observer),
        )
        .await
    }
}

#[async_trait]
impl<T: HttpTransport> HttpTransport for RecordingTransport<T> {
    async fn download_stream(
        &self,
        request: HttpRequest,
        sink: &mut super::StreamSink,
    ) -> Result<HttpResponse> {
        self.capture_response(
            request.method,
            request.url.clone(),
            AddressProjection::Route,
            async {
                let response = self.inner.download_stream(request, sink).await?;
                Ok((response, sink.capture_kind()))
            },
        )
        .await
    }
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.capture(
            request.method,
            request.url.clone(),
            AddressProjection::Route,
            self.inner.execute(request),
        )
        .await
    }
    async fn execute_write(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.capture(
            request.method,
            request.url.clone(),
            AddressProjection::Route,
            self.inner.execute_write(request),
        )
        .await
    }
    async fn execute_write_checked(
        &self,
        request: HttpRequest,
        permit: &super::WritePermit<'_>,
    ) -> Result<HttpResponse> {
        self.capture(
            request.method,
            request.url.clone(),
            AddressProjection::Route,
            self.inner.execute_write_checked(request, permit),
        )
        .await
    }
    fn reset_connections(&self) {
        self.inner.reset_connections();
    }
    async fn execute_with_fast_connect(&self, request: HttpRequest) -> Result<HttpResponse> {
        self.capture(
            request.method,
            request.url.clone(),
            AddressProjection::Route,
            self.inner.execute_with_fast_connect(request),
        )
        .await
    }
    async fn upload(
        &self,
        request: HttpRequest,
        body: Option<HttpFileRange>,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        self.capture_upload(request, body, observer, AddressProjection::Route)
            .await
    }
    async fn upload_signed_object(
        &self,
        request: HttpRequest,
        body: Option<HttpFileRange>,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        self.capture_upload(request, body, observer, AddressProjection::Object)
            .await
    }
    async fn download(
        &self,
        request: HttpRequest,
        destination: std::fs::File,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        self.capture_response(
            request.method,
            request.url.clone(),
            AddressProjection::Object,
            async {
                let response = self.inner.download(request, destination, observer).await?;
                let capture = if response.status == 200 {
                    "delivered_to_file"
                } else {
                    "complete"
                };
                Ok((response, capture))
            },
        )
        .await
    }
}

#[cfg(test)]
mod tests;
