//! 在一轮首页读取中，由主客户端和只读实例共享已核验的路线身份（全部 `&self`）。
use super::super::{AuthStatus, ConnectionMode, UbaaClient};
use crate::error::{ErrorKind, Result};
use crate::runtime::RouteSessionState;
use std::sync::{Arc, Mutex, MutexGuard, PoisonError, atomic::Ordering};

#[derive(Clone, Default)]
pub(in crate::facade) struct ReadRecoveryBatch {
    state: Arc<Mutex<BatchState>>,
    single_flight: [Arc<tokio::sync::Mutex<()>>; 2],
}

#[derive(Default)]
struct BatchState {
    serial: u32,
    epoch: u64,
    active: bool,
    routes: [Option<VerifiedRoute>; 2],
}

impl BatchState {
    fn invalidate(&mut self) {
        self.epoch = self.epoch.wrapping_add(1);
        self.routes = [None, None];
    }
}

struct VerifiedRoute {
    authentication: uuid::Uuid,
    policy: u64,
    status: AuthStatus,
}

impl ReadRecoveryBatch {
    fn state(&self) -> MutexGuard<'_, BatchState> {
        self.state.lock().unwrap_or_else(PoisonError::into_inner)
    }

    pub(in crate::facade) fn active_epoch(&self) -> Option<u64> {
        let state = self.state();
        state.active.then_some(state.epoch)
    }

    pub(in crate::facade) fn route_probe_lock(
        &self,
        route: ConnectionMode,
    ) -> Option<Arc<tokio::sync::Mutex<()>>> {
        self.active_epoch()?;
        Some(Arc::clone(&self.single_flight[route_index(route)]))
    }
}

impl UbaaClient {
    /// 撤销当前轮次内已核验身份，下一次恢复重新访问认证服务。
    pub fn invalidate_read_recovery_batch(&self) {
        self.read_recovery_batch.state().invalidate();
    }

    /// 开始一轮只读加载，各功能仍独立解析实际路线。
    pub fn begin_read_recovery_batch(&self) -> u32 {
        let mut batch = self.read_recovery_batch.state();
        batch.serial = batch.serial.wrapping_add(1);
        batch.active = true;
        batch.invalidate();
        batch.serial
    }

    /// 结束原批次。旧批次收尾不影响后来开始的读取。
    pub fn end_read_recovery_batch(&self, serial: u32) {
        let mut batch = self.read_recovery_batch.state();
        if serial == batch.serial {
            batch.active = false;
            batch.invalidate();
        }
    }

    pub(in crate::facade) fn invalidate_recovery_on_error<T>(&self, result: &Result<T>) {
        if result.as_ref().is_err_and(|error| {
            error.kind == ErrorKind::Authentication
                || error.is_main_session_invalidated()
                || error.is_session_conflict()
                || error.is_shared_account_conflict()
        }) {
            self.invalidate_read_recovery_batch();
        }
    }

    pub(in crate::facade) fn cached_recovery_status(
        &self,
        route: ConnectionMode,
    ) -> Option<AuthStatus> {
        let state = self.state_for(route);
        let epoch = self.read_recovery_batch.active_epoch()?;
        if !current_session(state) {
            return None;
        }
        let batch = self.read_recovery_batch.state();
        let saved = batch.routes[route_index(route)].as_ref()?;
        let policy_gen = self.route_generation.load(Ordering::Acquire);
        (batch.active
            && batch.epoch == epoch
            && !state.authentication_revoked()
            && saved.authentication == state.authentication_generation()
            && state.is_store_revision_current()
            && saved.policy == policy_gen)
            .then(|| saved.status.clone())
    }

    pub(in crate::facade) fn remember_recovery_status(
        &self,
        route: ConnectionMode,
        epoch: u64,
        status: &AuthStatus,
    ) {
        let state = self.state_for(route);
        if !current_session(state) {
            return;
        }
        let mut batch = self.read_recovery_batch.state();
        if batch.active && batch.epoch == epoch && !state.authentication_revoked() {
            batch.routes[route_index(route)] = Some(VerifiedRoute {
                authentication: state.authentication_generation(),
                policy: self.route_generation.load(Ordering::Acquire),
                status: status.clone(),
            });
        }
    }
}

fn current_session(state: &RouteSessionState) -> bool {
    state.has_local_session()
}

const fn route_index(route: ConnectionMode) -> usize {
    match route {
        ConnectionMode::Direct => 0,
        ConnectionMode::WebVpn => 1,
    }
}
