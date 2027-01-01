use super::{
    BoundClient, Context, Domain, OpError, OpSuccess, Output, Select, Summary, SyncStore, agenda,
    now, online, pref, vault,
};
use crate::session::Binding;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use ubaa_core::{
    facade::{CloudSyncError, SyncDomainSummary},
    sync::AgendaSyncAction,
};

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Push {
    #[serde(flatten)]
    select: Select,
    #[serde(default)]
    force_republish: bool,
}
#[derive(Serialize, JsonSchema)]
pub(super) struct Report {
    domains: Vec<Outcome>,
}
#[derive(Serialize, JsonSchema)]
struct Outcome {
    domain: &'static str,
    #[serde(skip_serializing_if = "Option::is_none")]
    summary: Option<Summary>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<OpError>,
}

pub(super) async fn pull(ctx: Context, input: Select) -> Output<Report> {
    run(ctx, input, false, false).await
}
pub(super) async fn push(ctx: Context, input: Push) -> Output<Report> {
    run(ctx, input.select, true, input.force_republish).await
}

async fn run(ctx: Context, input: Select, push: bool, force: bool) -> Output<Report> {
    let selected = input.domain()?;
    if matches!(selected, Some(Domain::AiMemory | Domain::AiHistory)) {
        return Err(OpError::invalid(
            "桌面命令不含校园助手模块，不支持同步 ai_memory 或 ai_history",
        ));
    }
    let store = ctx.session().await?.sync_store()?;
    if !store.master_enabled()? {
        return Err(CloudSyncError::Disabled.into());
    }
    let mut domains = Vec::new();
    let mut partial = None;
    let mut bound = None;
    for d in Domain::ALL {
        if matches!(d, Domain::AiMemory | Domain::AiHistory) {
            continue;
        }
        if selected.is_some_and(|s| s != d) {
            continue;
        }
        if !store.domain_enabled(d)? {
            if selected.is_some() {
                return Err(CloudSyncError::Disabled.into());
            }
            continue;
        }
        let result = async {
            let key = if matches!(d, Domain::Agenda | Domain::Preferences) {
                None
            } else {
                Some(
                    ctx.session()
                        .await?
                        .rvk()
                        .await?
                        .ok_or_else(vault::locked)?,
                )
            };
            let client = match &bound {
                Some(b) => b,
                None => bound.insert(online(&ctx).await?),
            };
            Box::pin(sync_one(client, &store, d, key.as_ref(), push, force)).await
        }
        .await;
        let (summary, error) = match result {
            Ok((summary, error)) => (Some(summary.into()), error),
            Err(e) => (None, Some(e)),
        };
        if let Some(e) = &error
            && (partial.is_none() || e.outcome_unknown)
        {
            partial = Some(e.clone().no_retry());
        }
        domains.push(Outcome {
            domain: d.slug(),
            summary,
            error: error.map(OpError::no_retry),
        });
    }
    let mut output = OpSuccess::new(Report { domains });
    output.partial_error = partial;
    Ok(output)
}

async fn sync_one(
    bound: &BoundClient,
    store: &SyncStore,
    d: Domain,
    key: Option<&ubaa_core::facade::cloud_sync::RootVaultKey>,
    push: bool,
    force: bool,
) -> Result<(SyncDomainSummary, Option<OpError>), OpError> {
    let c = &bound.client;
    let s = &bound.session;
    let time = now();
    if matches!(d, Domain::ImportedSchedules | Domain::Preferences) {
        s.bind_cache(c, Binding::Read).await?;
    }
    let summary = match d {
        Domain::Agenda => {
            let action = if force {
                AgendaSyncAction::ForceRepublish
            } else if push {
                AgendaSyncAction::Push
            } else {
                AgendaSyncAction::Pull
            };
            let report = agenda::run_sync(bound, action).await?;
            let summary = SyncDomainSummary {
                domain: d,
                enabled: true,
                status: report.status,
                last_synced_at: report.last_synced_at,
                pending_count: u32::try_from(report.pending_count).unwrap_or(u32::MAX),
                stray_count: report.stray_count,
            };
            return Ok((summary, agenda::sync_result(report.status).1));
        }
        Domain::Preferences => {
            let summary = if push {
                Box::pin(c.push_preferences(store, force, time)).await?
            } else {
                Box::pin(c.pull_preferences(store, time)).await?
            };
            pref::apply_campus(s, store).await?;
            summary
        }
        Domain::PrivatePreferences => {
            let summary = Box::pin(c.sync_private_preferences(
                store,
                key.ok_or_else(vault::locked)?,
                push,
                force,
                time,
            ))
            .await?;
            s.apply_aliases(store).await?;
            summary
        }
        Domain::ImportedSchedules => {
            Box::pin(c.sync_imported_schedules(
                store,
                key.ok_or_else(vault::locked)?,
                push,
                force,
                time,
            ))
            .await?
        }
        Domain::SecretsVault => {
            let (revision, secrets) = s.local_secrets(store, time).await?;
            let result = Box::pin(c.sync_secrets_vault(
                store,
                key.ok_or_else(vault::locked)?,
                secrets,
                push,
                force,
                time,
            ))
            .await?;
            s.apply_secrets(store, revision, result).await?;
            store.domain_summary(d)?
        }
        Domain::AiMemory | Domain::AiHistory => {
            return Err(OpError::invalid(
                "桌面命令不含校园助手模块，不支持同步 ai_memory 或 ai_history",
            ));
        }
    };
    Ok((summary, None))
}
