//! GUI 与 App 命令使用相同的 Core 日程同步服务。
use super::{BridgeAgendaStore, models::BridgeAgendaTime};
use crate::api::client::{BridgeClient, BridgeError, disposed_error};
use crate::api::mirrors::{AgendaSyncAction, AgendaSyncPhase, AgendaSyncStatus, CacheError};
use crate::frb_generated::StreamSink;
use std::{path::PathBuf, sync::atomic::Ordering};
use ubaa_core::facade as core;
use ubaa_core::sync::AgendaSyncAction as Action;
#[cfg(test)]
mod tests;

#[flutter_rust_bridge::frb]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeAgendaSyncReport {
    pub status: AgendaSyncStatus,
    pub pending_count: u32,
    pub changed_count: u32,
    pub last_synced_at: Option<i64>,
    #[frb(default = 0)]
    pub stray_count: u32,
}
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BridgeAgendaSyncError {
    pub local: Option<CacheError>,
    pub remote: Option<BridgeError>,
}
impl std::fmt::Display for BridgeAgendaSyncError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str("日程同步未完成")
    }
}
impl std::error::Error for BridgeAgendaSyncError {}
impl From<core::AgendaSyncError> for BridgeAgendaSyncError {
    fn from(value: core::AgendaSyncError) -> Self {
        match value {
            core::AgendaSyncError::Local(error) => Self {
                local: Some(error),
                remote: None,
            },
            core::AgendaSyncError::Remote(error) => Self::from(BridgeError::from_core(error, None)),
        }
    }
}
impl From<BridgeError> for BridgeAgendaSyncError {
    fn from(value: BridgeError) -> Self {
        Self {
            local: None,
            remote: Some(value),
        }
    }
}
impl TryFrom<core::AgendaSyncReport> for BridgeAgendaSyncReport {
    type Error = BridgeAgendaSyncError;
    fn try_from(value: core::AgendaSyncReport) -> Result<Self, Self::Error> {
        Ok(Self {
            status: value.status,
            last_synced_at: value.last_synced_at,
            stray_count: value.stray_count,
            pending_count: u32::try_from(value.pending_count)
                .map_err(|_| core::AgendaSyncError::Local(CacheError::Capacity))?,
            changed_count: u32::try_from(value.changed_count)
                .map_err(|_| core::AgendaSyncError::Local(CacheError::Capacity))?,
        })
    }
}
pub struct BridgeAgendaSyncService {
    pub(crate) inner: tokio::sync::Mutex<core::AgendaSyncService>,
    phase: tokio::sync::watch::Receiver<AgendaSyncPhase>,
}
impl BridgeAgendaSyncService {
    #[must_use]
    pub fn open(agenda: &BridgeAgendaStore, config_dir: String) -> Self {
        let core_service = core::AgendaSyncService::new(
            agenda.store.clone(),
            PathBuf::from(config_dir).join("agenda_sync"),
        );
        let phase = core_service.subscribe_phase();
        Self {
            inner: tokio::sync::Mutex::new(core_service),
            phase,
        }
    }
    #[flutter_rust_bridge::frb(sync)]
    #[must_use]
    pub fn phase(&self) -> AgendaSyncPhase {
        *self.phase.borrow()
    }

    /// 立即发送当前阶段，之后只在阶段变化时推送。
    #[expect(clippy::unused_async, reason = "在 FRB 异步运行时启动阶段订阅")]
    pub async fn subscribe_phase(&self, sink: StreamSink<AgendaSyncPhase>) {
        let mut phase = self.phase.clone();
        tokio::spawn(async move {
            loop {
                let current = *phase.borrow_and_update();
                if sink.add(current).is_err() || phase.changed().await.is_err() {
                    break;
                }
            }
        });
    }
}
/// 确认发起时持有的 Core 同步作用域，不能由宿主构造或改写。
#[flutter_rust_bridge::frb(opaque)]
pub struct BridgeAgendaSyncScope {
    inner: core::AgendaSyncScope,
}

impl BridgeClient {
    /// 立即捕获当前作用域；主客户端被独占写入忙时拒绝，避免等待到另一个客户端。
    /// # Errors
    /// 客户端忙或已关闭时不建立创建确认。
    #[flutter_rust_bridge::frb(sync)]
    pub fn capture_agenda_sync_scope(
        &self,
    ) -> Result<BridgeAgendaSyncScope, BridgeAgendaSyncError> {
        let client = self.current_client()?;
        Ok(BridgeAgendaSyncScope {
            inner: client.agenda_sync_scope()?,
        })
    }

    /// 执行一次读取或更新触发。首次创建必须提交原确认作用域。
    /// # Errors
    /// 分别保留本机日程故障与云盘错误，关闭后不交付旧结果。
    pub async fn sync_agenda(
        &self,
        service: &BridgeAgendaSyncService,
        action: AgendaSyncAction,
        now: BridgeAgendaTime,
    ) -> Result<BridgeAgendaSyncReport, BridgeAgendaSyncError> {
        self.sync_agenda_scoped(service, action.into(), now, None)
            .await
    }

    /// 在实际执行客户端锁内校验原确认作用域后，尝试首次创建。
    /// # Errors
    /// 作用域已改变、客户端已关闭或同步失败时返回对应错误。
    pub async fn create_agenda_sync_confirmed(
        &self,
        service: &BridgeAgendaSyncService,
        now: BridgeAgendaTime,
        scope: &BridgeAgendaSyncScope,
    ) -> Result<BridgeAgendaSyncReport, BridgeAgendaSyncError> {
        self.sync_agenda_scoped(service, Action::CreateConfirmed, now, Some(scope))
            .await
    }

    /// # Errors
    /// 账号失效或云盘重发失败。
    pub async fn agenda_sync_force_republish(
        &self,
        service: &BridgeAgendaSyncService,
        now: BridgeAgendaTime,
    ) -> Result<BridgeAgendaSyncReport, BridgeAgendaSyncError> {
        self.sync_agenda_scoped(service, Action::ForceRepublish, now, None)
            .await
    }

    /// # Errors
    /// 账号失效或无法丢弃已清除数据的待核对记录。
    pub async fn agenda_sync_discard_cleared_pending(
        &self,
        service: &BridgeAgendaSyncService,
        now: BridgeAgendaTime,
    ) -> Result<BridgeAgendaSyncReport, BridgeAgendaSyncError> {
        self.sync_agenda_scoped(service, Action::DiscardClearedPending, now, None)
            .await
    }

    async fn sync_agenda_scoped(
        &self,
        service: &BridgeAgendaSyncService,
        action: Action,
        now: BridgeAgendaTime,
        scope: Option<&BridgeAgendaSyncScope>,
    ) -> Result<BridgeAgendaSyncReport, BridgeAgendaSyncError> {
        let now: core::AgendaTime =
            now.try_into()
                .map_err(
                    |error: super::models::BridgeAgendaError| BridgeAgendaSyncError {
                        local: Some(error.failure),
                        remote: None,
                    },
                )?;
        let client = self.current_client()?;
        if action == Action::CreateConfirmed && scope.is_none() {
            return Err(core::AgendaSyncError::Local(CacheError::Superseded).into());
        }
        let mut service = service.inner.lock().await;
        let result = match scope {
            Some(scope) => service.run_confirmed(&client, &scope.inner, now).await,
            None => service.run(&client, action, now).await,
        };
        drop(service);
        if self.is_disposed.load(Ordering::SeqCst) {
            return Err(disposed_error().into());
        }
        result.map_err(BridgeAgendaSyncError::from)?.try_into()
    }
}
