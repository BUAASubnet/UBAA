use super::{
    LocalError, LocalResult,
    format::{AgendaCommandData, entry_value, render, source_values},
};
use crate::command::{
    AgendaCommand, AgendaCompletionOverride, AgendaOverlayCommand, AgendaScope, Command,
    CommandControl, PreparedCommand,
};
use chrono::{DateTime, Timelike, Utc};
use serde::Deserialize;

use std::{
    collections::BTreeSet,
    fs::{self, OpenOptions},
    io::Write,
    path::{Path, PathBuf},
};
use ubaa_core::facade::{
    AgendaContent, AgendaExportOptions, AgendaItem, AgendaKind, AgendaQuery, AgendaStore,
    AgendaTime, OfflineCache, SchoolAgendaKey, SchoolAgendaOverlay, SharedAccountGuard,
};

pub struct SharedAgendaResult {
    operation: String,
    result: LocalResult<AgendaCommandData>,
    ics: Option<String>,
    scope: SharedAccountGuard,
    diagnostic: Option<String>,
}
impl SharedAgendaResult {
    pub fn render(
        mut self,
        json: bool,
        control: &CommandControl,
        stdout: &mut impl Write,
        stderr: &mut impl Write,
    ) -> i32 {
        if control.check().is_err() {
            self.result = Err(LocalError::Storage);
            self.ics = None;
        }
        if self.scope.check().is_err() {
            self.result = Err(LocalError::StaleIdentity);
            self.ics = None;
        }
        if let Some(message) = self.diagnostic
            && writeln!(stderr, "{message}").is_err()
        {
            return 7;
        }
        if let Some(ics) = self.ics {
            if stdout.write_all(ics.as_bytes()).is_err() {
                return 7;
            }
            crate::command::runtime::finish_output(0, stdout, stderr)
        } else {
            render(json, &self.operation, self.result, stdout, stderr)
        }
    }
}
/// 同一输入快照只执行一次，学校缓存句柄由共享账号服务提供。
#[must_use]
pub fn execute_shared_agenda(
    prepared: &PreparedCommand,
    store: &AgendaStore,
    cache: Option<&OfflineCache>,
    scope: SharedAccountGuard,
    control: &CommandControl,
) -> SharedAgendaResult {
    let Command::Agenda(arguments) = &prepared.plan.cli().command else {
        unreachable!("仅本地日程计划使用此入口")
    };
    let operation = arguments.command.operation().to_owned();
    let mut ics = None;
    let mut diagnostic = None;
    let result = (|| {
        control.check().map_err(|_| LocalError::Storage)?;
        scope.check().map_err(|_| LocalError::StaleIdentity)?;
        let now = AgendaTime::new(
            Utc::now()
                .with_nanosecond(0)
                .ok_or(LocalError::InvalidInput)?
                .fixed_offset(),
        );
        let data = execute(
            &arguments.command,
            &prepared.input,
            prepared.plan.cli().json,
            store,
            cache,
            &scope,
            control,
            now,
            &mut ics,
            &mut diagnostic,
        )?;
        control.check().map_err(|_| LocalError::Storage)?;
        scope.check().map_err(|_| LocalError::StaleIdentity)?;
        Ok(data)
    })();
    SharedAgendaResult {
        operation,
        result,
        ics,
        scope,
        diagnostic,
    }
}

fn time(raw: &str) -> LocalResult<AgendaTime> {
    DateTime::parse_from_rfc3339(raw)
        .map(AgendaTime::new)
        .map_err(|_| LocalError::InvalidInput)
}
fn occurrence(scope: AgendaScope, at: Option<&str>) -> LocalResult<Option<AgendaTime>> {
    if !matches!(scope, AgendaScope::All) && at.is_none() {
        return Err(LocalError::InvalidInput);
    }
    at.map(time).transpose()
}
pub(crate) fn validate_arguments(command: &AgendaCommand) -> LocalResult<()> {
    match command {
        AgendaCommand::List { from, to, .. } | AgendaCommand::Export { from, to, .. }
            if from >= to || (*to - *from).num_days() > 3660 =>
        {
            Err(LocalError::InvalidInput)
        }
        AgendaCommand::Edit { scope, at, .. } | AgendaCommand::Delete { scope, at, .. } => {
            occurrence(*scope, at.as_deref()).map(|_| ())
        }
        AgendaCommand::Complete(args) | AgendaCommand::Reopen(args) => {
            args.at.as_deref().map(time).transpose().map(|_| ())
        }
        _ => Ok(()),
    }
}
pub(crate) fn validate_input(command: &AgendaCommand, input: &[u8]) -> LocalResult<()> {
    match command {
        AgendaCommand::Create { .. } | AgendaCommand::Edit { .. } => {
            let value = draft(input)?;
            value.content()?;
            for date in value.exdates.unwrap_or_default() {
                time(&date)?;
            }
        }
        AgendaCommand::Overlay {
            command:
                AgendaOverlayCommand::Set {
                    note_file: Some(_), ..
                },
        } => {
            std::str::from_utf8(input).map_err(|_| LocalError::InvalidInput)?;
        }
        _ => {}
    }
    Ok(())
}
pub(crate) fn input_path(command: &AgendaCommand) -> Option<&Path> {
    match command {
        AgendaCommand::Create { input, .. } | AgendaCommand::Edit { input, .. } => Some(input),
        AgendaCommand::Overlay {
            command:
                AgendaOverlayCommand::Set {
                    note_file: Some(path),
                    ..
                },
        } => Some(path),
        _ => None,
    }
}
pub(crate) fn confirmed(command: &AgendaCommand) -> bool {
    match command {
        AgendaCommand::Create {
            confirm_local_write,
            ..
        }
        | AgendaCommand::Edit {
            confirm_local_write,
            ..
        }
        | AgendaCommand::Delete {
            confirm_local_write,
            ..
        }
        | AgendaCommand::Clear {
            confirm_local_write,
            ..
        }
        | AgendaCommand::Overlay {
            command:
                AgendaOverlayCommand::Set {
                    confirm_local_write,
                    ..
                }
                | AgendaOverlayCommand::Clear {
                    confirm_local_write,
                    ..
                },
        } => *confirm_local_write,
        AgendaCommand::Complete(args) | AgendaCommand::Reopen(args) => args.confirm_local_write,
        _ => true,
    }
}
#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct Draft {
    kind: AgendaKind,
    title: String,
    location: Option<String>,
    notes: Option<String>,
    color: Option<String>,
    start: Option<String>,
    end: Option<String>,
    #[serde(default)]
    all_day: bool,
    due: Option<String>,
    course_key: Option<String>,
    course_name: Option<String>,
    rrule: Option<String>,
    exdates: Option<Vec<String>>,
}
impl Draft {
    fn content(&self) -> LocalResult<AgendaContent> {
        Ok(AgendaContent {
            kind: self.kind,
            title: self.title.clone(),
            location: self.location.clone(),
            notes: self.notes.clone(),
            color: self.color.clone(),
            start: self.start.as_deref().map(time).transpose()?,
            end: self.end.as_deref().map(time).transpose()?,
            all_day: self.all_day,
            due: self.due.as_deref().map(time).transpose()?,
            course_key: self.course_key.clone(),
            course_name: self.course_name.clone(),
        })
    }
}
fn draft(bytes: &[u8]) -> LocalResult<Draft> {
    serde_json::from_slice(bytes).map_err(|_| LocalError::InvalidInput)
}
#[allow(clippy::too_many_arguments, clippy::too_many_lines)]
fn execute(
    command: &AgendaCommand,
    input: &[u8],
    json_mode: bool,
    store: &AgendaStore,
    cache: Option<&OfflineCache>,
    scope: &SharedAccountGuard,
    control: &CommandControl,
    now: AgendaTime,
    ics: &mut Option<String>,
    diagnostic: &mut Option<String>,
) -> LocalResult<AgendaCommandData> {
    if !confirmed(command) && !matches!(command, AgendaCommand::Clear { .. }) {
        return Err(LocalError::InvalidInput);
    }
    match command {
        AgendaCommand::Sync { .. } => Err(LocalError::InvalidInput),
        AgendaCommand::Unsynced => Ok(AgendaCommandData::Unsynced {
            count: store.unsynced_count().map_err(LocalError::from)?,
        }),
        AgendaCommand::Show { id } => Ok(AgendaCommandData::Item {
            item: Some(
                store
                    .get(*id)
                    .map_err(LocalError::from)?
                    .ok_or(LocalError::NotFound)?,
            ),
        }),
        AgendaCommand::List {
            from,
            to,
            school_cache,
            route,
            term,
        } => {
            let query = AgendaQuery::new(
                route.map_or(ubaa_core::facade::ConnectionMode::Direct, Into::into),
                term.clone().unwrap_or_default(),
                *from,
                *to,
                now,
            );
            let result = if *school_cache {
                cache
                    .ok_or(LocalError::CacheMissing)?
                    .query_agenda(store, &query)
            } else {
                store.query_local_agenda(&query)
            }
            .map_err(LocalError::from)?;
            Ok(AgendaCommandData::List {
                from: *from,
                to: *to,
                entries: result.entries.into_iter().map(entry_value).collect(),
                sources: source_values(result.sources, now),
                school_cache_included: *school_cache,
            })
        }
        AgendaCommand::Create { .. } => {
            let draft = draft(input)?;
            let mut item = AgendaItem::new(draft.content()?, now);
            item.rrule = draft.rrule;
            item.exdates = draft
                .exdates
                .unwrap_or_default()
                .iter()
                .map(|v| time(v))
                .collect::<LocalResult<BTreeSet<_>>>()?;
            store.create(item.clone()).map_err(LocalError::from)?;
            Ok(AgendaCommandData::Item { item: Some(item) })
        }
        AgendaCommand::Edit { id, scope, at, .. } => {
            let draft = draft(input)?;
            let exdates = match &draft.exdates {
                Some(dates) => dates
                    .iter()
                    .map(|value| time(value))
                    .collect::<LocalResult<Vec<_>>>()?,
                None => store
                    .get(*id)
                    .map_err(LocalError::from)?
                    .ok_or(LocalError::NotFound)?
                    .exdates
                    .into_iter()
                    .collect(),
            };
            let successor = store
                .edit_draft(
                    *id,
                    (*scope).into(),
                    occurrence(*scope, at.as_deref())?,
                    draft.content()?,
                    (draft.rrule, exdates),
                    now,
                )
                .map_err(LocalError::from)?;
            Ok(AgendaCommandData::Edit {
                item: store.get(*id).map_err(LocalError::from)?,
                successor_id: successor,
            })
        }
        AgendaCommand::Delete { id, scope, at, .. } => {
            store
                .delete(
                    *id,
                    (*scope).into(),
                    occurrence(*scope, at.as_deref())?,
                    now,
                )
                .map_err(LocalError::from)?;
            Ok(AgendaCommandData::Delete {
                id: *id,
                deleted: true,
            })
        }
        AgendaCommand::Complete(args) | AgendaCommand::Reopen(args) => {
            let at = args.at.as_deref().map(time).transpose()?;
            store
                .complete(
                    args.id,
                    at,
                    matches!(command, AgendaCommand::Complete(_)),
                    now,
                )
                .map_err(LocalError::from)?;
            Ok(AgendaCommandData::Item {
                item: store.get(args.id).map_err(LocalError::from)?,
            })
        }
        AgendaCommand::Overlay { command: overlay } => {
            let (source, upstream_id) = match overlay {
                AgendaOverlayCommand::Set {
                    source,
                    upstream_id,
                    ..
                }
                | AgendaOverlayCommand::Clear {
                    source,
                    upstream_id,
                    ..
                } => (source, upstream_id),
            };
            let key = SchoolAgendaKey {
                source: source.clone(),
                upstream_id: upstream_id.clone(),
            };
            match overlay {
                AgendaOverlayCommand::Clear { .. } => {
                    store.clear_overlay(&key, now).map_err(LocalError::from)?;
                }
                AgendaOverlayCommand::Set {
                    completion,
                    hidden,
                    note_file,
                    ..
                } => {
                    let mut value = store
                        .overlay(&key)
                        .map_err(LocalError::from)?
                        .filter(|v| v.deleted_at.is_none())
                        .unwrap_or(SchoolAgendaOverlay {
                            key: key.clone(),
                            completed_at: None,
                            completion_override: false,
                            hidden: false,
                            note: None,
                            updated_at: now,
                            deleted_at: None,
                            locally_modified: true,
                        });
                    if let Some(completion) = completion {
                        value.completed_at =
                            matches!(completion, AgendaCompletionOverride::Complete).then_some(now);
                        value.completion_override =
                            !matches!(completion, AgendaCompletionOverride::Inherit);
                    }
                    if let Some(hidden) = hidden {
                        value.hidden = *hidden;
                    }
                    if note_file.is_some() {
                        let note =
                            std::str::from_utf8(input).map_err(|_| LocalError::InvalidInput)?;
                        value.note = (!note.is_empty()).then(|| note.to_owned());
                    }
                    store.set_overlay(value, now).map_err(LocalError::from)?;
                }
            }
            Ok(AgendaCommandData::Overlay {
                overlay: store.overlay(&key).map_err(LocalError::from)?,
            })
        }
        AgendaCommand::Clear {
            expected_unsynced,
            confirm_local_write,
        } => {
            if !confirm_local_write || expected_unsynced.is_none() {
                let count = store.unsynced_count().map_err(LocalError::from)?;
                *diagnostic = Some(format!(
                    "本机日程有 {count} 条未同步记录；清除需要 --confirm-local-write 和 --expected-unsynced {count}"
                ));
                return Err(LocalError::InvalidInput);
            }
            let expected = expected_unsynced.ok_or(LocalError::InvalidInput)?;
            Ok(AgendaCommandData::Clear {
                cleared_unsynced: store
                    .clear_local_data_if_unsynced(expected)
                    .map_err(LocalError::from)?,
            })
        }
        AgendaCommand::Export {
            from,
            to,
            school_cache,
            route,
            term,
            output,
            stdout,
            overwrite,
            include_hidden,
            exclude_completed,
        } => {
            if *stdout && json_mode {
                return Err(LocalError::InvalidInput);
            }
            let mut query = AgendaQuery::new(
                route.map_or(ubaa_core::facade::ConnectionMode::Direct, Into::into),
                term.clone().unwrap_or_default(),
                *from,
                *to,
                now,
            );
            query.include_hidden = *include_hidden;
            let (snapshot, sources) = if *school_cache {
                let result = cache
                    .ok_or(LocalError::CacheMissing)?
                    .export_agenda_ics(store, &query, !exclude_completed)
                    .map_err(LocalError::from)?;
                (result.snapshot, Some(result.sources))
            } else {
                (
                    store
                        .export_local_ics(&AgendaExportOptions {
                            from: *from,
                            to: *to,
                            generated_at: now,
                            include_hidden: *include_hidden,
                            include_completed: !exclude_completed,
                        })
                        .map_err(LocalError::from)?,
                    None,
                )
            };
            if *stdout {
                *ics = Some(snapshot.ics);
            } else {
                let path = output.as_ref().ok_or(LocalError::InvalidInput)?;
                deliver_file(path, snapshot.ics.as_bytes(), *overwrite, scope, control)?;
            }
            Ok(AgendaCommandData::Export {
                from: *from,
                to: *to,
                exported_count: snapshot.exported_count,
                skipped_unknown_time_count: snapshot.skipped_unknown_time_count,
                delivery: if *stdout { "stdout" } else { "file" },
                school_cache_included: *school_cache,
                sources: sources.map(|sources| source_values(sources, now)),
            })
        }
    }
}
struct PendingFile(PathBuf);
impl Drop for PendingFile {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.0);
    }
}
fn deliver_file(
    path: &Path,
    bytes: &[u8],
    overwrite: bool,
    scope: &SharedAccountGuard,
    control: &CommandControl,
) -> LocalResult<()> {
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or_else(|| Path::new("."));
    let temporary = PendingFile(parent.join(format!(".ubaa-{}.ics", uuid::Uuid::new_v4())));
    let mut options = OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(&temporary.0)
        .map_err(|_| LocalError::Storage)?;
    file.write_all(bytes)
        .and_then(|()| file.sync_all())
        .map_err(|_| LocalError::Storage)?;
    drop(file);
    control.check().map_err(|_| LocalError::Storage)?;
    scope
        .with_current(|| {
            if overwrite {
                if let Ok(metadata) = fs::symlink_metadata(path)
                    && !metadata.file_type().is_file()
                {
                    return Err(LocalError::Storage);
                }
                fs::rename(&temporary.0, path).map_err(|_| LocalError::Storage)?;
            } else {
                fs::hard_link(&temporary.0, path).map_err(|_| LocalError::Storage)?;
            }
            #[cfg(unix)]
            fs::File::open(parent)
                .and_then(|p| p.sync_all())
                .map_err(|_| LocalError::Storage)?;
            Ok(())
        })
        .map_err(|_| LocalError::StaleIdentity)?
}

#[test]
fn 日程命令按本机故障原因输出稳定错误码和处置() {
    use ubaa_core::facade::CacheError;
    for (cause, code, hint) in [
        (
            CacheError::Busy,
            "agenda_busy",
            "本机日程正在使用，请稍后重试",
        ),
        (
            CacheError::Capacity,
            "agenda_capacity",
            "本次日程操作超出容量限制，请减少处理范围或数据量后重试",
        ),
        (
            CacheError::Unavailable,
            "agenda_unavailable",
            "本机日程存储暂不可用，请检查存储访问权限后重试",
        ),
        (
            CacheError::UnsupportedVersion,
            "agenda_unsupported_version",
            "本机日程格式暂不支持，请检查应用版本并保留原文件",
        ),
        (
            CacheError::Corrupt,
            "agenda_corrupt",
            "本机日程无法读取，已保留原文件",
        ),
    ] {
        let mut stdout = Vec::new();
        let exit = render(
            true,
            "list",
            Err(LocalError::from(cause)),
            &mut stdout,
            &mut Vec::new(),
        );
        let value: serde_json::Value = serde_json::from_slice(&stdout).unwrap();
        assert_eq!(exit, 7);
        assert_eq!(
            value["schemaVersion"],
            crate::command::CLI_JSON_SCHEMA_VERSION
        );
        assert_eq!(value["meta"]["accountState"], "active");
        assert_eq!(value["error"]["code"], code);
        assert_eq!(value["error"]["message"], hint);
        assert_eq!(value["error"]["retryable"], false);
    }
}
