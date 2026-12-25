use super::{LocalError, LocalResult};
use crate::command::CLI_JSON_SCHEMA_VERSION;
use chrono::NaiveDate;
use schemars::JsonSchema;
use serde::Serialize;
use std::io::Write;
use ubaa_core::facade::{
    AgendaContent, AgendaEntryItem, AgendaItem, AgendaTime, AgendaTiming, CacheCompleteness,
    CacheScope, ReadonlyFeature, SchoolAgendaKey, SchoolAgendaOverlay,
};
use uuid::Uuid;

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
pub(crate) struct AgendaJsonEnvelope<'a> {
    schema_version: u32,
    ok: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    data: Option<AgendaCommandData>,
    #[serde(skip_serializing_if = "Option::is_none")]
    error: Option<LocalFailure<LocalError>>,
    meta: AgendaMeta<'a>,
}

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase", deny_unknown_fields)]
struct AgendaMeta<'a> {
    feature: &'static str,
    operation: &'a str,
    account_state: &'static str,
}

#[derive(Serialize, JsonSchema)]
pub(super) struct LocalFailure<C> {
    pub code: C,
    pub kind: &'static str,
    pub retryable: bool,
    pub message: &'static str,
}
impl<C> LocalFailure<C> {
    pub(super) fn new(code: C, message: &'static str) -> Self {
        Self {
            code,
            kind: "local",
            retryable: false,
            message,
        }
    }
}

#[derive(Serialize, JsonSchema)]
#[serde(untagged, rename_all_fields = "camelCase", deny_unknown_fields)]
pub(super) enum AgendaCommandData {
    Unsynced {
        count: usize,
    },
    Item {
        item: Option<AgendaItem>,
    },
    Edit {
        item: Option<AgendaItem>,
        successor_id: Option<Uuid>,
    },
    Delete {
        id: Uuid,
        deleted: bool,
    },
    Overlay {
        overlay: Option<SchoolAgendaOverlay>,
    },
    Clear {
        cleared_unsynced: usize,
    },
    List {
        from: NaiveDate,
        to: NaiveDate,
        entries: Vec<Entry>,
        sources: Vec<Source>,
        school_cache_included: bool,
    },
    Export {
        from: NaiveDate,
        to: NaiveDate,
        exported_count: usize,
        skipped_unknown_time_count: usize,
        delivery: &'static str,
        school_cache_included: bool,
        sources: Option<Vec<Source>>,
    },
}

#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
pub(super) struct Source {
    feature: ReadonlyFeature,
    observations: Vec<Observation>,
    missing_scopes: Vec<CacheScope>,
    semester_imported: Option<bool>,
    unprojectable_count: usize,
}
#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
struct Observation {
    scope: CacheScope,
    fetched_at: i64,
    last_verified_at: i64,
    last_attempt_at: i64,
    last_attempt_succeeded: bool,
    completeness: CacheCompleteness,
    fresh: bool,
}

pub(super) fn source_values(
    sources: Vec<ubaa_core::facade::AgendaSourceAvailability>,
    now: AgendaTime,
) -> Vec<Source> {
    sources
        .into_iter()
        .map(|source| Source {
            feature: source.feature,
            observations: source
                .observations
                .into_iter()
                .map(|observation| Observation {
                    fresh: observation.is_fresh(now.datetime.timestamp(), 300),
                    scope: observation.scope,
                    fetched_at: observation.fetched_at,
                    last_verified_at: observation.last_verified_at,
                    last_attempt_at: observation.last_attempt_at,
                    last_attempt_succeeded: observation.last_attempt_succeeded,
                    completeness: observation.completeness,
                })
                .collect(),
            missing_scopes: source.missing_scopes,
            semester_imported: source.semester_imported,
            unprojectable_count: source.unprojectable_count,
        })
        .collect()
}

#[derive(Serialize, JsonSchema)]
pub(super) struct Entry {
    item: Item,
    timing: Timing,
    completed: bool,
    hidden: bool,
    note: Option<String>,
}
#[derive(Serialize, JsonSchema)]
#[serde(
    tag = "origin",
    rename_all = "lowercase",
    rename_all_fields = "camelCase"
)]
enum Item {
    Local {
        occurrence: Occurrence,
    },
    School {
        key: SchoolAgendaKey,
        title: String,
        subtitle: String,
        location: Option<String>,
        status_label: String,
        upstream_completed: bool,
        feature: ReadonlyFeature,
    },
}
#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "camelCase")]
struct Occurrence {
    item_id: Uuid,
    recurrence_id: String,
    content: AgendaContent,
    completed_at: Option<AgendaTime>,
    overridden: bool,
}
#[derive(Serialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case")]
enum Timing {
    Period {
        start: Option<AgendaTime>,
        end: Option<AgendaTime>,
    },
    Deadline {
        due: AgendaTime,
    },
    AllDay {
        from: NaiveDate,
        to: NaiveDate,
    },
    Undated,
}

pub(super) fn entry_value(entry: ubaa_core::facade::AgendaEntry) -> Entry {
    let timing = match entry.timing() {
        AgendaTiming::Period { start, end } => Timing::Period { start, end },
        AgendaTiming::Deadline(due) => Timing::Deadline { due },
        AgendaTiming::AllDay { from, to } => Timing::AllDay { from, to },
        AgendaTiming::Undated => Timing::Undated,
    };
    let item = match entry.item {
        AgendaEntryItem::Local(value) => Item::Local {
            occurrence: Occurrence {
                item_id: value.item_id,
                recurrence_id: value.recurrence_id,
                content: value.content,
                completed_at: value.completed_at,
                overridden: value.overridden,
            },
        },
        AgendaEntryItem::School(value) => Item::School {
            key: value.key,
            title: value.title,
            subtitle: value.subtitle,
            location: value.location,
            status_label: value.status_label,
            upstream_completed: value.upstream_status.completed(),
            feature: value.navigation.feature(),
        },
    };
    Entry {
        item,
        timing,
        completed: entry.completed,
        hidden: entry.hidden,
        note: entry.note,
    }
}

pub(super) fn render<O: Write, E: Write>(
    json_mode: bool,
    operation: &str,
    result: LocalResult<AgendaCommandData>,
    stdout: &mut O,
    stderr: &mut E,
) -> i32 {
    let exit = result.as_ref().err().map_or(0, |e| e.exit());
    if json_mode {
        let unavailable = matches!(
            result,
            Err(LocalError::RegistrationRequired
                | LocalError::MaterialUnavailable
                | LocalError::MaterialCorrupt
                | LocalError::Storage
                | LocalError::StaleIdentity)
        );
        let meta = AgendaMeta {
            feature: "agenda",
            operation,
            account_state: if unavailable { "unavailable" } else { "active" },
        };
        let value = AgendaJsonEnvelope {
            schema_version: CLI_JSON_SCHEMA_VERSION,
            ok: result.is_ok(),
            error: result
                .as_ref()
                .err()
                .map(|&error| LocalFailure::new(error, error.message())),
            data: result.ok(),
            meta,
        };
        if serde_json::to_writer(&mut *stdout, &value).is_err() || writeln!(stdout).is_err() {
            return 7;
        }
    } else {
        match result {
            Ok(AgendaCommandData::Unsynced { count }) => {
                if writeln!(stdout, "本机日程待同步记录：{count}").is_err() {
                    return 7;
                }
            }
            Ok(AgendaCommandData::List {
                from,
                to,
                entries,
                sources,
                ..
            }) => {
                if human_list(from, to, &entries, &sources, stdout).is_err() {
                    return 7;
                }
            }
            Ok(data) => {
                if serde_json::to_writer_pretty(&mut *stdout, &data).is_err()
                    || writeln!(stdout).is_err()
                {
                    return 7;
                }
            }
            Err(error) => {
                if writeln!(stderr, "错误：{}", error.message()).is_err() {
                    return 7;
                }
            }
        }
    }
    crate::command::runtime::finish_output(exit, stdout, stderr)
}

fn human_list(
    from: NaiveDate,
    to: NaiveDate,
    entries: &[Entry],
    sources: &[Source],
    stdout: &mut impl Write,
) -> std::io::Result<()> {
    writeln!(stdout, "本机日程 {from} 至 {to}（结束日期不含）")?;
    for entry in entries {
        let title = match &entry.item {
            Item::Local { occurrence } => &occurrence.content.title,
            Item::School { title, .. } => title,
        };
        let state = if entry.completed {
            "已完成"
        } else {
            "未完成"
        };
        writeln!(
            stdout,
            "{state} | {title} | {}",
            serde_json::to_string(&entry.timing)?
        )?;
    }
    if entries.is_empty() {
        writeln!(stdout, "范围内没有事项。")?;
    }
    for source in sources {
        let missing = source.missing_scopes.len();
        let stale = source
            .observations
            .iter()
            .filter(|observation| !observation.fresh)
            .count();
        writeln!(
            stdout,
            "学校缓存 {}：缺少 {missing} 个范围，过期或不完整 {stale} 个范围。",
            serde_json::to_string(&source.feature)?
        )?;
    }
    Ok(())
}
