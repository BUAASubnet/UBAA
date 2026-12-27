//! 每请求栈上上下文 `RequestContext` 与取消令牌。

use std::collections::BTreeSet;
use std::future::Future;
use std::sync::{
    Arc, Mutex,
    atomic::{AtomicBool, Ordering},
};

use tokio::sync::Notify;

#[derive(Clone, Default)]
pub(crate) struct TaskNetworkObservation {
    pub(crate) failure_domain: Option<String>,
    pub(crate) reached_domains: BTreeSet<String>,
}

tokio::task_local! {
    static TASK_OBSERVATION: Arc<Mutex<TaskNetworkObservation>>;
}

pub(crate) async fn with_task_observation<T>(
    fut: impl Future<Output = T>,
) -> (T, TaskNetworkObservation) {
    let obs = Arc::new(Mutex::new(TaskNetworkObservation::default()));
    let result = TASK_OBSERVATION.scope(Arc::clone(&obs), fut).await;
    let snapshot = obs
        .lock()
        .unwrap_or_else(std::sync::PoisonError::into_inner)
        .clone();
    (result, snapshot)
}

pub(crate) fn task_failure_domain() -> Option<String> {
    TASK_OBSERVATION
        .try_with(|obs| {
            obs.lock()
                .unwrap_or_else(std::sync::PoisonError::into_inner)
                .failure_domain
                .clone()
        })
        .ok()
        .flatten()
}

pub(crate) fn record_task_failure_domain(domain: &str) {
    let _ = TASK_OBSERVATION.try_with(|obs| {
        obs.lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .failure_domain = Some(domain.to_owned());
    });
}

pub(crate) fn record_task_reached_domain(domain: &str) {
    let _ = TASK_OBSERVATION.try_with(|obs| {
        obs.lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
            .reached_domains
            .insert(domain.to_owned());
    });
}

/// 细粒度请求取消令牌；`on_network_changed` 绝不触发此令牌，仅取消陈旧查询或主动关闭。
#[derive(Clone, Default)]
pub(crate) struct CancellationToken {
    inner: Arc<CancellationState>,
}

#[derive(Default)]
struct CancellationState {
    cancelled: AtomicBool,
    notify: Notify,
}

impl CancellationToken {
    #[must_use]
    pub(crate) fn new() -> Self {
        Self::default()
    }

    pub(crate) fn same_token(&self, other: &Self) -> bool {
        Arc::ptr_eq(&self.inner, &other.inner)
    }

    pub(crate) fn cancel(&self) {
        self.inner.cancelled.store(true, Ordering::Release);
        self.inner.notify.notify_waiters();
    }

    #[must_use]
    pub(crate) fn is_cancelled(&self) -> bool {
        self.inner.cancelled.load(Ordering::Acquire)
    }

    pub(crate) async fn cancelled(&self) {
        let notified = self.inner.notify.notified();
        if !self.is_cancelled() {
            notified.await;
        }
    }
}

/// 每次操作栈上分配的请求上下文，隔离并发请求间的临时观测状态。
pub(crate) struct RequestContext {
    pub(crate) use_fast_connect: bool,
    pub(crate) non_idempotent_boundary_crossed: bool,
    pub(crate) campus_network_write_status: Option<u16>,
    pub(crate) network_failure_domain: Option<String>,
    pub(crate) reached_domains: BTreeSet<String>,
    pub(crate) cancellation: CancellationToken,
}

impl RequestContext {
    #[must_use]
    pub(crate) fn for_read(use_fast_connect: bool) -> Self {
        Self {
            use_fast_connect,
            non_idempotent_boundary_crossed: false,
            campus_network_write_status: None,
            network_failure_domain: None,
            reached_domains: BTreeSet::new(),
            cancellation: CancellationToken::new(),
        }
    }
}
