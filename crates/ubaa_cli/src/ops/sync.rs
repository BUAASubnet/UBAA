//! 跨设备同步。账号、密钥和本机业务数据共用当前命令的账号快照。
mod pref;
mod transfer;
mod vault;
use super::{BoundClient, Empty, OpError, OpRegistry, OpSuccess, OperationContext, agenda};
use crate::session::{Binding, Session};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::sync::Arc;
use ubaa_core::facade::{SyncDomain as Domain, SyncDomainSummary, SyncStatus, UserDb};

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        sync.status, ["sync","status"], "离线查看同步开关、保险库与各域状态", LocalRead, false, None, status;
        sync.detect, ["sync","detect"], "只读探测云盘同步数据和保险库", SchoolReadNoRetry, false, None, vault::detect;
        sync.enable, ["sync","enable"], "开启同步总开关或指定域", LocalWrite, false, None, enable;
        sync.disable, ["sync","disable"], "关闭同步总开关或指定域", LocalWrite, false, None, disable;
        sync.init_vault, ["sync","init-vault"], "创建加密保险库并在本机解锁", SchoolWrite, false, None, vault::init;
        sync.unlock, ["sync","unlock"], "从云盘解锁指定保险库", SchoolReadNoRetry, false, None, vault::unlock, writes_local;
        sync.lock, ["sync","lock"], "清除本机保存的同步根密钥", LocalWrite, false, None, vault::lock;
        sync.change_passphrase, ["sync","change-passphrase"], "用新口令发布下一版本的保险库密钥封装", SchoolWrite, true, None, vault::change;
        sync.reset_vault, ["sync","reset-vault"], "重置加密保险库，保留云端旧保险库", SchoolWrite, true, None, vault::reset;
        sync.pull, ["sync","pull"], "拉取并合并已开启的同步域", SchoolReadNoRetry, false, None, transfer::pull, writes_local;
        sync.push, ["sync","push"], "合并并发布已开启的同步域", SchoolWrite, true, None, transfer::push;
        sync.pref.get, ["sync","pref","get"], "读取本机同步偏好", LocalRead, false, None, pref::get;
        sync.pref.set, ["sync","pref","set"], "设置本机同步偏好", LocalWrite, false, None, pref::set;
        sync.pref.list, ["sync","pref","list"], "列出本机同步偏好", LocalRead, false, None, pref::list;
    );
}

fn now() -> i64 {
    chrono::Utc::now().timestamp_millis()
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Select {
    /// 同步域名称，省略时操作总开关或所有已启用域。
    #[serde(default)]
    #[schemars(schema_with = "domain_schema")]
    domain: Option<String>,
}
fn domain_schema(_: &mut schemars::SchemaGenerator) -> schemars::Schema {
    let mut names: Vec<_> = Domain::ALL.into_iter().map(Domain::slug).collect();
    names.push("all");
    schemars::json_schema!({"type":"string","enum":names})
}

impl Select {
    fn domain(&self) -> Result<Option<Domain>, OpError> {
        self.domain
            .as_deref()
            .filter(|slug| *slug != "all")
            .map(|slug| {
                Domain::ALL
                    .into_iter()
                    .find(|d| d.slug() == slug)
                    .ok_or_else(|| OpError::invalid("未知同步域，请用 sync status 查看域名"))
            })
            .transpose()
    }
}

#[derive(Serialize, JsonSchema)]
struct Summary {
    domain: &'static str,
    enabled: bool,
    status: agenda::Status,
    last_synced_at: Option<i64>,
    pending_count: u32,
    stray_count: u32,
}
impl From<SyncDomainSummary> for Summary {
    fn from(s: SyncDomainSummary) -> Self {
        Self {
            domain: s.domain.slug(),
            enabled: s.enabled,
            status: agenda::sync_result(s.status).0,
            last_synced_at: s.last_synced_at,
            pending_count: s.pending_count,
            stray_count: s.stray_count,
        }
    }
}

#[derive(Serialize, JsonSchema)]
struct Status {
    master_enabled: bool,
    #[serde(flatten)]
    vault: vault::State,
    domains: Vec<Summary>,
}

async fn status(ctx: Context, _: Empty) -> Output<Status> {
    let session = ctx.session().await?;
    let store = session.user_db().await?;
    let mut domains = store.all_domain_summaries()?;
    for domain in &mut domains {
        if domain.domain == Domain::Agenda {
            let agenda = session.agenda()?;
            domain.last_synced_at = agenda.last_synced_at()?;
            domain.pending_count = u32::try_from(agenda.unsynced_count()?).unwrap_or(u32::MAX);
            domain.status = if domain.pending_count > 0 {
                SyncStatus::Pending
            } else if domain.last_synced_at.is_some() {
                SyncStatus::UpToDate
            } else {
                SyncStatus::Unverified
            };
        }
    }
    Ok(OpSuccess::new(Status {
        master_enabled: store.master_enabled()?,
        vault: vault::state(&session, &store).await?,
        domains: domains.into_iter().map(Into::into).collect(),
    }))
}

pub(super) async fn set_agenda(session: &Session, enabled: bool) -> Result<(), OpError> {
    let store = session.user_db().await?;
    let agenda = session.agenda()?;
    if enabled {
        agenda.enable_sync()?;
    } else {
        agenda.disable_sync()?;
    }
    Ok(store.set_domain_enabled(Domain::Agenda, enabled)?)
}
#[derive(Serialize, JsonSchema)]
struct Setting {
    domain: Option<String>,
    enabled: bool,
}
async fn toggle(ctx: Context, input: Select, enabled: bool) -> Output<Setting> {
    let domain = input.domain()?;
    let session = ctx.session().await?;
    if input.domain.as_deref() == Some("all") {
        let store = session.user_db().await?;
        set_agenda(&session, enabled).await?;
        for d in Domain::ALL {
            if d != Domain::Agenda {
                store.set_domain_enabled(d, enabled)?;
            }
        }
    }
    match domain {
        Some(Domain::Agenda) => set_agenda(&session, enabled).await?,
        Some(d) => session.user_db().await?.set_domain_enabled(d, enabled)?,
        None => session.user_db().await?.set_master_enabled(enabled)?,
    }
    Ok(OpSuccess::new(Setting {
        domain: input.domain,
        enabled,
    }))
}
async fn enable(ctx: Context, input: Select) -> Output<Setting> {
    toggle(ctx, input, true).await
}
async fn disable(ctx: Context, input: Select) -> Output<Setting> {
    toggle(ctx, input, false).await
}

async fn online(ctx: &OperationContext) -> Result<BoundClient, OpError> {
    let bound = ctx.bind_online(Binding::Sync).await?;
    let owner = bound
        .session
        .username()
        .ok_or_else(|| OpError::stale("无法核对同步账号"))?;
    Box::pin(bound.client.verify_bhpan_owner(owner)).await?;
    Ok(bound)
}
