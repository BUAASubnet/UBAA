use super::{Context, Empty, OpError, OpSuccess, Output};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use ubaa_core::facade::app_service::{AppAnnouncement, AppService, AppUpdateStatus, Consent};

#[derive(Serialize, JsonSchema)]
pub(super) struct Status {
    snapshot: Option<Snapshot>,
    bootstrap_view: Option<Bootstrap>,
    update_gate_active: Option<bool>,
}

#[derive(Serialize, JsonSchema)]
struct Snapshot {
    available: bool,
    consent: &'static str,
    policy_version: Option<u32>,
    agreed_policy_version: Option<u32>,
    telemetry_enabled: Option<bool>,
    telemetry_hard_closed: bool,
    install_id: Option<String>,
    erasing_install_id: Option<String>,
}
#[derive(Serialize, JsonSchema)]
struct Bootstrap {
    update: Option<Update>,
    #[schemars(with = "Vec<Announcement>")]
    announcements: Vec<AppAnnouncement>,
}
#[derive(JsonSchema)]
#[allow(dead_code)]
struct Announcement {
    id: String,
    level: String,
    title: String,
    body: String,
    link_url: Option<String>,
    link_text: Option<String>,
    confirm_text: Option<String>,
    starts_at: String,
    ends_at: Option<String>,
}
#[derive(Serialize, JsonSchema)]
struct Update {
    #[schemars(with = "String")]
    status: AppUpdateStatus,
    latest_version: Option<String>,
    min_supported_version: Option<String>,
    url: Option<String>,
    release_notes: Option<String>,
    gate_active: bool,
    available_dismissed: bool,
    first_seen_at_ms: Option<i64>,
}
pub(super) async fn status(ctx: Context, _: Empty) -> Output<Status> {
    let Some(service) = crate::app_service::open(ctx.root()) else {
        return Ok(OpSuccess::new(Status {
            snapshot: None,
            bootstrap_view: None,
            update_gate_active: None,
        }));
    };
    let state = service.snapshot()?;
    let (consent, policy_version) = match state.consent {
        Consent::Unasked => ("unasked", None),
        Consent::Agreed(v) => ("agreed", Some(v)),
        Consent::ReconsentRequired(v) => ("reconsent_required", Some(v)),
    };
    let snapshot = Snapshot {
        available: state.available,
        consent,
        policy_version,
        agreed_policy_version: state.agreed_policy_version,
        telemetry_enabled: state.telemetry_enabled,
        telemetry_hard_closed: state.telemetry_hard_closed,
        install_id: state.install_id.map(|id| id.to_string()),
        erasing_install_id: state.erasing_install_id.map(|id| id.to_string()),
    };
    let view = service.bootstrap_view()?;
    let bootstrap = Bootstrap {
        announcements: view.announcements,
        update: view.update.map(|u| Update {
            status: u.status,
            latest_version: u.latest_version,
            min_supported_version: u.min_supported_version,
            url: u.url,
            release_notes: u.release_notes,
            gate_active: u.gate_active,
            available_dismissed: u.available_dismissed,
            first_seen_at_ms: u.first_seen_at_ms,
        }),
    };
    Ok(OpSuccess::new(Status {
        snapshot: Some(snapshot),
        bootstrap_view: Some(bootstrap),
        update_gate_active: Some(service.update_gate_active()?),
    }))
}
fn service(ctx: &Context) -> Result<AppService, OpError> {
    crate::app_service::open(ctx.root())
        .ok_or_else(|| OpError::internal("当前安装未接入应用服务或存储不可用"))
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Mark {
    /// 取 `app_service_status` 中的公告 ID。
    id: String,
}
pub(super) async fn mark(ctx: Context, input: Mark) -> Output<()> {
    service(&ctx)?.mark_announcement_read(&input.id)?;
    Ok(OpSuccess::new(()))
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Dismiss {
    /// 取服务状态中的可选更新版本。
    latest_version: String,
}
pub(super) async fn dismiss(ctx: Context, input: Dismiss) -> Output<()> {
    service(&ctx)?.dismiss_update_available(&input.latest_version)?;
    Ok(OpSuccess::new(()))
}
