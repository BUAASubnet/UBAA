//! 仅使用平台授权包与账号独立通知库的后台轮询。
mod delivery;
mod grant;
mod sso;
mod store;
#[cfg(test)]
mod tests;

pub use delivery::{Delivery, PollResult};
pub use grant::{
    DormitoryPollGrant, MailPollGrant, NotificationGrant, SeededGradeBaseline, SsoPollGrant,
    parse_grant_sha256_hex,
};
pub(crate) use sso::GradeEvent;
pub use store::{
    MAX_GRANT_BYTES, ack_deliveries, consume_background_grade_events, revoke_notification_storage,
};

use crate::{
    account::AccountPaths,
    app_service::UpdateGate,
    cache::{CacheError, CacheResult, CachedDormitoryMeter, DORMITORY_METERS_TTL_SECS},
    error::UbaaError,
    facade::{AccountFence, ClientOptions, RuntimeMode, UbaaClient, operation_control},
    features::{dormitory::fetch_public_meter_reading, mail::imap::IncrementalPoll},
    ports::ReqwestTransport,
};
use chrono::Timelike;
use delivery::Alert;
use serde::{Deserialize, Serialize};
use std::{path::Path, time::Duration};
use store::Store;

#[derive(Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
struct MailState {
    epoch: u64,
    uid_validity: Option<u32>,
    last_uid: Option<u32>,
    auth_failed_tripped: bool,
}
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
struct MeterStatus {
    binding: CachedDormitoryMeter,
    low_alert_active: bool,
}
#[derive(Clone, PartialEq, Eq, Serialize, Deserialize)]
struct MeterState {
    meters: Vec<MeterStatus>,
    bound_at_epoch_ms: i64,
    expiry_notified: bool,
}
impl MeterState {
    fn retains_alert(&self, next: &Self, alert: &Alert) -> bool {
        if self.bound_at_epoch_ms != next.bound_at_epoch_ms {
            return false;
        }
        match alert {
            Alert::Expired => true,
            Alert::Low { source, id, .. } => self.meters.iter().any(|old| {
                old.binding.source == *source
                    && old.binding.id == *id
                    && next.meters.iter().any(|m| m.binding == old.binding)
            }),
            _ => false,
        }
    }
}

#[async_trait::async_trait]
trait Sources: Sync {
    async fn sso(
        &self,
        options: ClientOptions,
        grant: &SsoPollGrant,
        observed: &mut sso::Observation,
    ) -> crate::error::Result<()>;
    async fn mail(
        &self,
        grant: &MailPollGrant,
        state: &MailState,
    ) -> crate::error::Result<IncrementalPoll>;
    async fn meter(&self, binding: &CachedDormitoryMeter) -> crate::error::Result<f64>;
}

struct Network;
#[async_trait::async_trait]
impl Sources for Network {
    async fn sso(
        &self,
        options: ClientOptions,
        grant: &SsoPollGrant,
        observed: &mut sso::Observation,
    ) -> crate::error::Result<()> {
        let client = UbaaClient::open_with_options(options)?;
        sso::observe(&client, grant, observed).await
    }
    async fn mail(
        &self,
        g: &MailPollGrant,
        state: &MailState,
    ) -> crate::error::Result<IncrementalPoll> {
        let client = UbaaClient::open_with_options(ClientOptions {
            mode: RuntimeMode::BackgroundIsolated,
            ..Default::default()
        })?;
        client.bind_account_fence(Some(AccountFence::new(g.mail_binding_epoch)));
        let status = client.set_mail_credential(g.email.clone(), g.password.clone(), Vec::new())?;
        let access = client.mail_access(status.binding_epoch)?;
        access
            .imap()
            .await?
            .poll_incremental(state.uid_validity, state.last_uid)
            .await
    }
    async fn meter(&self, binding: &CachedDormitoryMeter) -> crate::error::Result<f64> {
        Ok(
            fetch_public_meter_reading(&ReqwestTransport::new(), binding)
                .await?
                .remaining_kwh,
        )
    }
}

fn quiet_hours(g: &NotificationGrant, now: i64) -> CacheResult<bool> {
    let local = chrono::DateTime::from_timestamp_millis(now)
        .ok_or(CacheError::InvalidInput)?
        .with_timezone(&chrono_tz::Asia::Shanghai);
    let minutes = local.hour() * 60 + local.minute();
    let (start, end) = (u32::from(g.dnd_start_minutes), u32::from(g.dnd_end_minutes));
    Ok(g.dnd_enabled
        && if start > end {
            minutes >= start || minutes < end
        } else {
            (start..end).contains(&minutes)
        })
}

async fn query<T>(
    deadline: tokio::time::Instant,
    work: impl Future<Output = crate::error::Result<T>>,
) -> crate::error::Result<T> {
    operation_control::check()?;
    if tokio::time::Instant::now() >= deadline {
        return Err(UbaaError::network_error("后台轮询超时"));
    }
    let control = operation_control::current();
    let stopped = async {
        match control {
            Some(c) => c.stopped().await,
            None => std::future::pending().await,
        }
    };
    tokio::select! {
        biased;
        error=stopped=>Err(error),
        ()=tokio::time::sleep_until(deadline)=>Err(UbaaError::network_error("后台轮询超时")),
        result=work=>result,
    }
}

async fn poll_mail(
    sources: &dyn Sources,
    g: Option<&MailPollGrant>,
    state: &mut Option<MailState>,
    deadline: tokio::time::Instant,
) -> Vec<Alert> {
    let Some(g) = g.filter(|g| g.enabled) else {
        // 关闭提醒后再次开启需要静默建基线，但不能借此重试已被拒绝的凭据。
        if !state.as_ref().is_some_and(|s| s.auth_failed_tripped) {
            *state = None;
        }
        return Vec::new();
    };
    let state = state.get_or_insert_with(MailState::default);
    if state.epoch != g.mail_binding_epoch {
        *state = MailState {
            epoch: g.mail_binding_epoch,
            ..Default::default()
        };
    }
    if state.auth_failed_tripped {
        return Vec::new();
    }
    let poll = match query(deadline, sources.mail(g, state)).await {
        Ok(poll) => poll,
        Err(e) if e.diagnostic().reason.as_deref() == Some("mail_authentication_failed") => {
            state.auth_failed_tripped = true;
            return vec![Alert::Rebind];
        }
        Err(_) => return Vec::new(),
    };
    state.uid_validity = Some(poll.uid_validity);
    if poll.baseline_initialized {
        state.last_uid = Some(poll.highest_uid);
        return Vec::new();
    }
    state.last_uid = Some(poll.highest_uid.max(state.last_uid.unwrap_or_default()));
    let messages: Vec<_> = poll
        .new_messages
        .into_iter()
        .filter(|m| {
            !m.from.iter().any(|sender| {
                g.self_addresses
                    .iter()
                    .any(|s| s.eq_ignore_ascii_case(&sender.address))
            })
        })
        .collect();
    if messages.len() >= 3 {
        return vec![Alert::Summary(messages.len())];
    }
    messages
        .into_iter()
        .map(|m| Alert::Mail {
            uid: m.target.uid,
            sender: m.from.into_iter().next().map_or_default(|a| {
                a.name
                    .as_deref()
                    .map(str::trim)
                    .filter(|name| !name.is_empty())
                    .map_or(a.address, str::to_owned)
            }),
            subject: m.subject,
        })
        .collect()
}

async fn poll_meter(
    sources: &dyn Sources,
    g: Option<&DormitoryPollGrant>,
    state: &mut Option<MeterState>,
    now: i64,
    deadline: tokio::time::Instant,
) -> Vec<Alert> {
    let Some(g) = g.filter(|g| g.enabled) else {
        return Vec::new();
    };
    let state = state.get_or_insert_with(|| MeterState {
        meters: Vec::new(),
        bound_at_epoch_ms: g.bound_at_epoch_ms,
        expiry_notified: false,
    });
    if state.bound_at_epoch_ms != g.bound_at_epoch_ms {
        state.bound_at_epoch_ms = g.bound_at_epoch_ms;
        state.expiry_notified = false;
        state.meters.clear();
    }
    state.meters.retain(|m| g.bindings.contains(&m.binding));
    for binding in &g.bindings {
        if !state.meters.iter().any(|m| &m.binding == binding) {
            state.meters.push(MeterStatus {
                binding: binding.clone(),
                low_alert_active: false,
            });
        }
    }
    if now.saturating_sub(g.bound_at_epoch_ms) > DORMITORY_METERS_TTL_SECS * 1000 {
        if state.expiry_notified {
            return Vec::new();
        }
        state.expiry_notified = true;
        return vec![Alert::Expired];
    }
    let readings = futures_util::future::join_all(
        state
            .meters
            .iter()
            .map(|m| query(deadline, sources.meter(&m.binding))),
    )
    .await;
    let mut alerts = Vec::new();
    for (meter, reading) in state.meters.iter_mut().zip(readings) {
        let Ok(kwh) = reading else { continue };
        let low = kwh < g.low_threshold_kwh;
        if low && !meter.low_alert_active {
            alerts.push(Alert::Low {
                kind: meter.binding.kind,
                source: meter.binding.source,
                id: meter.binding.id,
                kwh,
            });
        }
        meter.low_alert_active = low;
    }
    alerts
}

pub struct BackgroundPollRunner<'a> {
    root: &'a Path,
}
impl<'a> BackgroundPollRunner<'a> {
    #[must_use]
    pub const fn new(root: &'a Path) -> Self {
        Self { root }
    }

    /// 在共享网络预算内独立读取邮箱、公开电表和授权的普通 SSO 来源。
    /// # Errors
    /// 本地存储、授权格式或更新门控不可用。
    pub async fn run_poll(
        &self,
        grant: &NotificationGrant,
        expected_sealed_sha256: Option<[u8; 32]>,
        now_ms: i64,
        budget_ms: u64,
        allow_ocr: bool,
    ) -> CacheResult<PollResult> {
        self.poll_with(
            grant,
            expected_sealed_sha256,
            now_ms,
            Duration::from_millis(budget_ms),
            allow_ocr,
            &Network,
        )
        .await
    }

    async fn poll_with(
        &self,
        g: &NotificationGrant,
        expected_sealed_sha256: Option<[u8; 32]>,
        now: i64,
        budget: Duration,
        allow_ocr: bool,
        sources: &dyn Sources,
    ) -> CacheResult<PollResult> {
        let deadline = tokio::time::Instant::now()
            .checked_add(budget)
            .ok_or(CacheError::InvalidInput)?;
        let store = Store::new(self.root, g, expected_sealed_sha256)?;
        let quiet = quiet_hours(g, now)?;
        let gate = UpdateGate::open(self.root).map_err(|_| CacheError::Unavailable)?;
        if let Some(gate) = &gate
            && gate
                .background_active()
                .map_err(|_| CacheError::Unavailable)?
        {
            return Ok(PollResult {
                status: "blocked_update_required",
                deliveries: Vec::new(),
            });
        }
        let result = async {
            let snapshot = store.snapshot()?;
            let mut next = snapshot.state.clone();
            let (sso, mut alerts, meter) = tokio::join!(
                Box::pin(sso::poll(
                    sources,
                    g,
                    &mut next.sso,
                    gate,
                    allow_ocr,
                    now,
                    deadline
                )),
                poll_mail(sources, g.mail.as_ref(), &mut next.mail, deadline),
                poll_meter(
                    sources,
                    g.dormitory.as_ref(),
                    &mut next.meter,
                    now,
                    deadline
                )
            );
            alerts.extend(meter);
            let (updates, events) = sso?;
            alerts.extend(updates);
            store.commit(snapshot, &next, alerts, events, now, quiet)
        }
        .await;
        match result {
            Ok(deliveries) => Ok(PollResult {
                status: "ok",
                deliveries,
            }),
            Err(CacheError::Superseded | CacheError::Inactive) => Ok(PollResult {
                status: "revoked",
                deliveries: Vec::new(),
            }),
            Err(error) => Err(error),
        }
    }
}
