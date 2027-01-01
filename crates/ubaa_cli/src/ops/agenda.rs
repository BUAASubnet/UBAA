//! 本机日程、离线学校缓存与云盘同步。
use super::{Empty, OpError, OpRegistry, OpSuccess, OperationContext};
use crate::session::Binding;
use chrono::{
    DateTime, FixedOffset, NaiveDate, NaiveDateTime, NaiveTime, TimeDelta, Timelike, Utc,
};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::{
    fs,
    io::Write,
    path::{Path, PathBuf},
    sync::Arc,
};
use ubaa_core::facade::{
    AccountFence, AgendaContent, AgendaEditScope, AgendaEntry, AgendaEntryItem,
    AgendaExportOptions, AgendaItem, AgendaKind, AgendaQuery, AgendaQueryResult,
    AgendaSourceAvailability, AgendaSourceState, AgendaSyncService, AgendaSyncStatus, AgendaTime,
    AgendaTiming, CacheCompleteness, CacheScope, ConnectionMode, ReadonlyFeature, Routed,
    SchoolAgendaKey, SchoolAgendaOverlay, UbaaError, YgdkAgendaSettings,
};
use ubaa_core::sync::AgendaSyncAction;
use ubaa_tools::snapshot::free_intervals;
use uuid::Uuid;

type Context = Arc<OperationContext>;
type Output<T> = Result<OpSuccess<T>, OpError>;

pub fn register(r: &mut OpRegistry) {
    define_op!(r;
        agenda.list, ["agenda", "list"], "按日期列日程，核对 sources 中的状态与缺失范围", LocalRead, false, None, list;
        agenda.show, ["agenda", "show"], "读取一条本机日程及其系列信息", LocalRead, false, None, show;
        agenda.unsynced, ["agenda", "unsynced"], "统计未同步的本机记录", LocalRead, false, None, unsynced;
        agenda.free_slots, ["agenda", "free-slots"], "按已知时段和全天事项算空档，检查 sources 的 state 和 missing_scopes", LocalRead, false, None, free_slots;
        agenda.create, ["agenda", "create"], "创建本机事件或任务，时间使用带偏移的RFC3339格式", LocalWrite, false, None, create;
        agenda.edit, ["agenda", "edit"], "按范围完整替换本机日程，先查 agenda_show 保留未改字段", LocalWrite, false, None, edit;
        agenda.delete, ["agenda", "delete"], "删除单次、从本次起或整个系列", LocalWrite, true, None, delete;
        agenda.complete, ["agenda", "complete"], "标记完成，有日期的事项需指定原始发生时间", LocalWrite, false, None, complete;
        agenda.reopen, ["agenda", "reopen"], "重新打开日程，有日期的事项需指定原始发生时间", LocalWrite, false, None, reopen;
        agenda.overlay.get, ["agenda", "overlay", "get"], "读取学校事项的本机覆盖值", LocalRead, false, None, overlay_get;
        agenda.overlay.set, ["agenda", "overlay", "set"], "仅覆盖学校事项的本机完成状态、可见性或备注", LocalWrite, false, None, overlay_set;
        agenda.overlay.clear, ["agenda", "overlay", "clear"], "清除学校事项的本机覆盖值", LocalWrite, true, None, overlay_clear;
        agenda.clear, ["agenda", "clear"], "清除全部本机日程和覆盖值，包括未同步记录", LocalWrite, true, None, clear;
        agenda.export, ["agenda", "export"], "导出 ICS 文件或文本，学校缓存不支持限定来源", LocalWrite, false, None, export;
        agenda.sync.disable, ["agenda","sync","disable"], "停用日程自动同步并保留本机数据", LocalWrite, false, None, disable;
        agenda.sync.force_republish, ["agenda","sync","force-republish"], "重新发布待核对的日程快照", SchoolWrite, true, None, force_republish;
        agenda.sync.discard_pending, ["agenda","sync","discard-pending"], "丢弃已清空正文的待核对日程记录", LocalWrite, true, None, discard_pending;
        agenda.sync.pull, ["agenda", "sync", "pull"], "从云盘拉取日程并合并到本机", SchoolWrite, false, None, pull;
        agenda.sync.push, ["agenda", "sync", "push"], "向云盘推送日程，云端已变化时先拉取合并", SchoolWrite, true, None, push;
        agenda.sync.create, ["agenda", "sync", "create"], "在云盘创建日程同步文件", SchoolWrite, true, None, sync_create;
    );
}

fn now() -> Result<AgendaTime, OpError> {
    Utc::now()
        .with_nanosecond(0)
        .map(|v| AgendaTime::new(v.fixed_offset()))
        .ok_or_else(|| OpError::internal("无法取得当前时间"))
}
type Timestamp = DateTime<FixedOffset>;

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Ygdk {
    /// 纳入阳光打卡。
    enabled: bool,
    /// 标记本周已完成。
    week_done: bool,
    /// 标记本学期已完成。
    term_done: bool,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct SchoolCache {
    /// 限定日程查询和空档计算使用的学校来源。
    sources: Option<Vec<ReadonlyFeature>>,
    /// 阳光打卡提醒设置。
    ygdk: Option<Ygdk>,
    /// 学校缓存所属路线。
    route: ConnectionMode,
    /// 缓存对应的学期代码。
    term: String,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Range {
    /// 起始日 YYYY-MM-DD，包含当天。
    from: NaiveDate,
    /// 结束日 YYYY-MM-DD，不含当天，跨度 1 至 3660 天。
    to: NaiveDate,
    /// 传入后合并指定路线和学期的学校缓存，省略只查本机。
    school_cache: Option<SchoolCache>,
}
impl Range {
    fn query(&self, include_hidden: bool) -> Result<AgendaQuery, OpError> {
        if self.from >= self.to || (self.to - self.from).num_days() > 3660 {
            return Err(OpError::invalid("日程日期范围须为正且不超过3660天"));
        }
        let (route, term) = self
            .school_cache
            .as_ref()
            .map_or((ConnectionMode::Direct, String::new()), |s| {
                (s.route, s.term.clone())
            });
        let mut query = AgendaQuery::new(route, term, self.from, self.to, now()?);
        query.include_hidden = include_hidden;
        if let Some(settings) = self.school_cache.as_ref().and_then(|s| s.ygdk.as_ref()) {
            query.ygdk = YgdkAgendaSettings {
                enabled: settings.enabled,
                week_done: settings.week_done,
                term_done: settings.term_done,
            };
        }
        Ok(query)
    }
    async fn read(
        &self,
        ctx: &OperationContext,
        include_hidden: bool,
        selected: Option<&[ReadonlyFeature]>,
    ) -> Result<AgendaQueryResult, OpError> {
        let query = self.query(include_hidden)?;
        let store = ctx.open_agenda().await?;
        Ok(if let Some(school) = &self.school_cache {
            let selected = match (selected, school.sources.as_deref()) {
                (Some(_), Some(_)) => return Err(OpError::invalid("日程来源只能指定一次")),
                (outer, inner) => outer.or(inner),
            };
            let cache = ctx.open_school_cache().await?;
            match selected {
                Some(features) => cache.query_agenda_sources(&store, &query, features)?,
                None => cache.query_agenda(&store, &query)?,
            }
        } else {
            let mut local = store.query_local_agenda(&query)?;
            if let Some(features) = selected {
                local.sources.retain(|s| features.contains(&s.feature));
            }
            local
        })
    }
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct List {
    /// 与 `school_cache.sources` 只能指定一处。
    sources: Option<Vec<ReadonlyFeature>>,
    #[serde(flatten)]
    range: Range,
    /// 纳入已隐藏事项。
    #[serde(default)]
    include_hidden: bool,
}
#[derive(Serialize, JsonSchema)]
struct Observation {
    scope: CacheScope,
    fetched_at: i64,
    last_verified_at: i64,
    last_attempt_at: i64,
    last_attempt_succeeded: bool,
    completeness: CacheCompleteness,
}
#[derive(Serialize, JsonSchema)]
struct Source {
    observations: Vec<Observation>,
    missing_scopes: Vec<CacheScope>,
    feature: ReadonlyFeature,
    state: SourceState,
    unprojectable_count: usize,
    semester_imported: Option<bool>,
}
#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
enum SourceState {
    Unobserved,
    Cached,
    Degraded,
}
fn sources(values: Vec<AgendaSourceAvailability>) -> Vec<Source> {
    values
        .into_iter()
        .map(|s| Source {
            feature: s.feature,
            observations: s
                .observations
                .into_iter()
                .map(|o| Observation {
                    scope: o.scope,
                    fetched_at: o.fetched_at,
                    last_verified_at: o.last_verified_at,
                    last_attempt_at: o.last_attempt_at,
                    last_attempt_succeeded: o.last_attempt_succeeded,
                    completeness: o.completeness,
                })
                .collect(),
            missing_scopes: s.missing_scopes,
            state: match s.state {
                AgendaSourceState::Unobserved => SourceState::Unobserved,
                AgendaSourceState::Cached => SourceState::Cached,
                AgendaSourceState::Degraded => SourceState::Degraded,
            },
            unprojectable_count: s.unprojectable_count,
            semester_imported: s.semester_imported,
        })
        .collect()
}
#[derive(Serialize, JsonSchema)]
struct Entries {
    entries: Vec<Entry>,
    sources: Vec<Source>,
}
#[derive(Serialize, JsonSchema)]
struct Entry {
    item: Item,
    timing: Timing,
    completed: bool,
    hidden: bool,
    note: Option<String>,
}
#[derive(Serialize, JsonSchema)]
#[serde(tag = "origin", rename_all = "lowercase")]
enum Item {
    Local {
        item_id: Uuid,
        recurrence_id: String,
        content: AgendaContent,
        completed_at: Option<AgendaTime>,
        overridden: bool,
        rrule: Option<String>,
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
#[serde(tag = "kind", rename_all = "snake_case")]
enum Timing {
    Period {
        start: Option<AgendaTime>,
        end: Option<AgendaTime>,
    },
    AllDay {
        from: NaiveDate,
        to: NaiveDate,
    },
    Deadline {
        due: AgendaTime,
    },
    Undated,
}
impl From<AgendaEntry> for Entry {
    fn from(entry: AgendaEntry) -> Self {
        let timing = match entry.timing() {
            AgendaTiming::Period { start, end } => Timing::Period { start, end },
            AgendaTiming::AllDay { from, to } => Timing::AllDay { from, to },
            AgendaTiming::Deadline(due) => Timing::Deadline { due },
            AgendaTiming::Undated => Timing::Undated,
        };
        let item = match entry.item {
            AgendaEntryItem::Local(v) => Item::Local {
                item_id: v.item_id,
                recurrence_id: v.recurrence_id,
                content: v.content,
                completed_at: v.completed_at,
                overridden: v.overridden,
                rrule: v.rrule,
            },
            AgendaEntryItem::School(v) => Item::School {
                key: v.key,
                title: v.title,
                subtitle: v.subtitle,
                location: v.location,
                status_label: v.status_label,
                upstream_completed: v.upstream_status.completed(),
                feature: v.navigation.feature(),
            },
        };
        Self {
            item,
            timing,
            completed: entry.completed,
            hidden: entry.hidden,
            note: entry.note,
        }
    }
}
async fn list(ctx: Context, input: List) -> Output<Entries> {
    let result = input
        .range
        .read(&ctx, input.include_hidden, input.sources.as_deref())
        .await?;
    Ok(OpSuccess::new(Entries {
        entries: result.entries.into_iter().map(Entry::from).collect(),
        sources: sources(result.sources),
    }))
}
fn morning() -> String {
    "08:00".into()
}
fn evening() -> String {
    "22:00".into()
}
const fn half_hour() -> u32 {
    30
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct FreeSlots {
    #[serde(flatten)]
    range: Range,
    /// 每日开始 HH:mm，校园时间。
    #[serde(default = "morning")]
    day_start: String,
    /// 每日结束 HH:mm，须晚于开始。
    #[serde(default = "evening")]
    day_end: String,
    /// 保留空档的最短分钟数，须大于 0。
    #[serde(default = "half_hour")]
    min_duration_minutes: u32,
}
#[derive(Serialize, JsonSchema)]
struct Slots {
    slots: Vec<Slot>,
    sources: Vec<Source>,
}
#[derive(Serialize, JsonSchema)]
struct Slot {
    start: NaiveDateTime,
    end: NaiveDateTime,
}
impl FreeSlots {
    fn intervals(&self, timings: impl Iterator<Item = AgendaTiming>) -> Result<Vec<Slot>, OpError> {
        let clock = |s: &str| {
            NaiveTime::parse_from_str(s, "%H:%M")
                .map_err(|_| OpError::invalid("每日起止时间使用 HH:MM 格式"))
        };
        let (start, end) = (clock(&self.day_start)?, clock(&self.day_end)?);
        if start >= end || self.min_duration_minutes == 0 {
            return Err(OpError::invalid("每日时间范围和最短时长必须为正"));
        }
        let minimum = TimeDelta::minutes(self.min_duration_minutes.into());
        // 只用已知完整时段和全天事项占用时间，截止时刻不推算时长。
        let mut busy: Vec<_> = timings
            .filter_map(|t| match t {
                AgendaTiming::Period {
                    start: Some(a),
                    end: Some(b),
                } if a < b => Some((a.datetime.naive_local(), b.datetime.naive_local())),
                AgendaTiming::AllDay { from, to } => {
                    Some((from.and_time(NaiveTime::MIN), to.and_time(NaiveTime::MIN)))
                }
                _ => None,
            })
            .collect();
        busy.sort_unstable();
        let mut remaining = busy.as_slice();
        let mut slots = Vec::new();
        for day in self
            .range
            .from
            .iter_days()
            .take_while(|d| *d < self.range.to)
        {
            let left = day.and_time(start);
            while let Some(((_, right), tail)) = remaining.split_first()
                && *right <= left
            {
                remaining = tail;
            }
            slots.extend(
                free_intervals(left, day.and_time(end), remaining.iter().copied(), minimum)
                    .into_iter()
                    .map(|(start, end)| Slot { start, end }),
            );
        }
        Ok(slots)
    }
}
async fn free_slots(ctx: Context, input: FreeSlots) -> Output<Slots> {
    let result = input.range.read(&ctx, false, None).await?;
    let slots = input.intervals(result.entries.iter().map(AgendaEntry::timing))?;
    Ok(OpSuccess::new(Slots {
        slots,
        sources: sources(result.sources),
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Id {
    /// 本机事项的 `id`，列表中取 `item.item_id`。
    id: Uuid,
}
async fn show(ctx: Context, input: Id) -> Output<Option<AgendaItem>> {
    Ok(OpSuccess::new(ctx.open_agenda().await?.get(input.id)?))
}
#[derive(Serialize, JsonSchema)]
struct Unsynced {
    count: usize,
}
async fn unsynced(ctx: Context, _: Empty) -> Output<Unsynced> {
    Ok(OpSuccess::new(Unsynced {
        count: ctx.open_agenda().await?.unsynced_count()?,
    }))
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Draft {
    /// 事件需 `start` 和 `end`，任务日期仅用可选的 `due`。
    kind: AgendaKind,
    /// 非空标题，最多 4096 字节。
    title: String,
    /// 事项地点。
    location: Option<String>,
    /// 本机备注。
    notes: Option<String>,
    /// 事项颜色。
    color: Option<String>,
    /// 事件开始，带偏移的 RFC 3339，精确到秒。
    start: Option<Timestamp>,
    /// 事件结束须晚于开始，格式同 `start`。
    end: Option<Timestamp>,
    /// 全天事件起止均为校园时间零点，不含结束日。
    #[serde(default)]
    all_day: bool,
    /// 任务截止时间，带偏移的 RFC 3339，精确到秒。
    due: Option<Timestamp>,
    /// 关联课程标识。
    course_key: Option<String>,
    /// 关联课程名称。
    course_name: Option<String>,
    /// RFC 5545 重复规则正文，省略 RRULE 前缀。
    rrule: Option<String>,
    /// 排除的原始发生时间列表。
    exdates: Option<Vec<Timestamp>>,
}
impl Draft {
    fn content(self) -> AgendaContent {
        AgendaContent {
            kind: self.kind,
            title: self.title,
            location: self.location,
            notes: self.notes,
            color: self.color,
            start: self.start.map(AgendaTime::new),
            end: self.end.map(AgendaTime::new),
            all_day: self.all_day,
            due: self.due.map(AgendaTime::new),
            course_key: self.course_key,
            course_name: self.course_name,
        }
    }
}
async fn create(ctx: Context, mut input: Draft) -> Output<AgendaItem> {
    let rrule = input.rrule.take();
    let exdates = input.exdates.take().unwrap_or_default();
    let mut item = AgendaItem::new(input.content(), now()?);
    item.rrule = rrule;
    item.exdates = exdates.into_iter().map(AgendaTime::new).collect();
    ctx.open_agenda().await?.create(item.clone())?;
    Ok(OpSuccess::new(item))
}

#[derive(Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case", deny_unknown_fields)]
enum Scope {
    This,
    ThisAndFuture,
    All,
}
impl From<Scope> for AgendaEditScope {
    fn from(scope: Scope) -> Self {
        match scope {
            Scope::This => Self::This,
            Scope::ThisAndFuture => Self::ThisAndFuture,
            Scope::All => Self::All,
        }
    }
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Edit {
    /// 本机事项的 `id`，列表中取 `item.item_id`。
    id: Uuid,
    /// 仅本次、从本次起或整个系列。
    scope: Scope,
    /// 原始发生时间，移动后仍用原值，带偏移的 RFC 3339。
    at: Option<Timestamp>,
    #[serde(flatten)]
    draft: Draft,
}
#[derive(Serialize, JsonSchema)]
struct Edited {
    item: Option<AgendaItem>,
    successor_id: Option<Uuid>,
}
async fn edit(ctx: Context, input: Edit) -> Output<Edited> {
    let store = ctx.open_agenda().await?;
    let now = now()?;
    let mut draft = input.draft;
    let rrule = draft.rrule.take();
    let exdates = match draft.exdates.take() {
        Some(dates) => dates.into_iter().map(AgendaTime::new).collect(),
        None => store
            .get(input.id)?
            .ok_or_else(|| OpError::invalid("日程不存在"))?
            .exdates
            .into_iter()
            .collect(),
    };
    let successor_id = store.edit_draft(
        input.id,
        input.scope.into(),
        input.at.map(AgendaTime::new),
        draft.content(),
        (rrule, exdates),
        now,
    )?;
    Ok(OpSuccess::new(Edited {
        item: store.get(input.id)?,
        successor_id,
    }))
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Delete {
    /// 本机事项的 `id`，列表中取 `item.item_id`。
    id: Uuid,
    /// 仅本次、从本次起或整个系列。
    scope: Scope,
    /// 原始发生时间，移动后仍用原值，带偏移的 RFC 3339。
    at: Option<Timestamp>,
}
async fn delete(ctx: Context, input: Delete) -> Output<()> {
    ctx.open_agenda().await?.delete(
        input.id,
        input.scope.into(),
        input.at.map(AgendaTime::new),
        now()?,
    )?;
    Ok(OpSuccess::new(()))
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Completion {
    /// 本机事项的 `id`，列表中取 `item.item_id`。
    id: Uuid,
    /// 原始发生时间，移动后仍用原值，带偏移的 RFC 3339。
    at: Option<Timestamp>,
}
async fn completion(
    ctx: Context,
    input: Completion,
    completed: bool,
) -> Output<Option<AgendaItem>> {
    let store = ctx.open_agenda().await?;
    store.complete(input.id, input.at.map(AgendaTime::new), completed, now()?)?;
    Ok(OpSuccess::new(store.get(input.id)?))
}
async fn complete(ctx: Context, input: Completion) -> Output<Option<AgendaItem>> {
    completion(ctx, input, true).await
}
async fn reopen(ctx: Context, input: Completion) -> Output<Option<AgendaItem>> {
    completion(ctx, input, false).await
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Key {
    /// 学校事项 `item.key` 的来源。
    source: String,
    /// 同一 `key` 中的上游事项标识。
    upstream_id: String,
}
impl From<Key> for SchoolAgendaKey {
    fn from(v: Key) -> Self {
        Self {
            source: v.source,
            upstream_id: v.upstream_id,
        }
    }
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields, rename_all = "snake_case")]
enum Override {
    Complete,
    Reopen,
    Inherit,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct SetOverlay {
    #[serde(flatten)]
    key: Key,
    /// 本机完成状态，`inherit` 恢复跟随学校。
    completion: Option<Override>,
    /// 仅在本机隐藏或显示。
    hidden: Option<bool>,
    /// 空字符串清除备注。
    note: Option<String>,
}
async fn overlay_get(ctx: Context, input: Key) -> Output<Option<SchoolAgendaOverlay>> {
    Ok(OpSuccess::new(
        ctx.open_agenda().await?.overlay(&input.into())?,
    ))
}
async fn overlay_set(ctx: Context, input: SetOverlay) -> Output<Option<SchoolAgendaOverlay>> {
    let store = ctx.open_agenda().await?;
    let key = input.key.into();
    let now = now()?;
    let mut value = store
        .overlay(&key)?
        .filter(|v| v.deleted_at.is_none())
        .unwrap_or_else(|| SchoolAgendaOverlay {
            key: key.clone(),
            completed_at: None,
            completion_override: false,
            hidden: false,
            note: None,
            updated_at: now,
            deleted_at: None,
            locally_modified: true,
        });
    if let Some(state) = input.completion {
        value.completion_override = !matches!(state, Override::Inherit);
        value.completed_at = matches!(state, Override::Complete).then_some(now);
    }
    if let Some(hidden) = input.hidden {
        value.hidden = hidden;
    }
    if let Some(note) = input.note {
        value.note = (!note.is_empty()).then_some(note);
    }
    store.set_overlay(value, now)?;
    Ok(OpSuccess::new(store.overlay(&key)?))
}
async fn overlay_clear(ctx: Context, input: Key) -> Output<()> {
    ctx.open_agenda()
        .await?
        .clear_overlay(&input.into(), now()?)?;
    Ok(OpSuccess::new(()))
}
#[derive(Serialize, JsonSchema)]
struct Cleared {
    cleared_unsynced: usize,
}
async fn clear(ctx: Context, _: Empty) -> Output<Cleared> {
    Ok(OpSuccess::new(Cleared {
        cleared_unsynced: ctx.open_agenda().await?.clear_local_data()?,
    }))
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Export {
    #[serde(flatten)]
    range: Range,
    /// 纳入已隐藏事项。
    #[serde(default)]
    include_hidden: bool,
    /// 排除已完成事项。
    #[serde(default)]
    exclude_completed: bool,
    /// 本机 ICS 保存路径，省略则返回文本。
    output_path: Option<PathBuf>,
    /// 允许覆盖已有普通文件。
    #[serde(default)]
    overwrite: bool,
}
#[derive(Serialize, JsonSchema)]
struct ExportResult {
    exported_count: usize,
    skipped_unknown_time_count: usize,
    #[serde(skip_serializing_if = "Option::is_none")]
    ics: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    output_path: Option<PathBuf>,
    sources: Option<Vec<Source>>,
}
fn save(path: &Path, bytes: &[u8], overwrite: bool, guard: &AccountFence) -> Result<(), OpError> {
    if overwrite && fs::symlink_metadata(path).is_ok_and(|m| !m.is_file()) {
        return Err(OpError::invalid("只能覆盖普通文件"));
    }
    let temp = path.with_file_name(format!(".ubaa-{}.ics", Uuid::new_v4()));
    let mut options = fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    let mut file = options
        .open(&temp)
        .map_err(|_| OpError::invalid("无法创建日程导出文件"))?;
    let result = (|| {
        file.write_all(bytes)
            .and_then(|()| file.sync_all())
            .map_err(|_| OpError::internal("无法写入日程文件"))?;
        drop(file);
        guard
            .with_current(|| {
                if overwrite {
                    fs::rename(&temp, path)
                } else {
                    fs::hard_link(&temp, path)
                }
            })?
            .map_err(|_| OpError::invalid("无法交付日程文件，请检查目标路径和覆盖选项"))
    })();
    let _ = fs::remove_file(temp);
    result
}
async fn export(ctx: Context, input: Export) -> Output<ExportResult> {
    if input
        .range
        .school_cache
        .as_ref()
        .is_some_and(|school| school.sources.is_some())
    {
        return Err(OpError::invalid("日程导出不支持限定学校来源"));
    }
    let query = input.range.query(input.include_hidden)?;
    let store = ctx.open_agenda().await?;
    let (snapshot, sources) = if input.range.school_cache.is_some() {
        let result = ctx.open_school_cache().await?.export_agenda_ics(
            &store,
            &query,
            !input.exclude_completed,
            false,
        )?;
        (result.snapshot, Some(sources(result.sources)))
    } else {
        (
            store.export_local_ics(&AgendaExportOptions {
                from: query.from,
                to: query.to,
                generated_at: query.now,
                include_hidden: query.include_hidden,
                include_completed: !input.exclude_completed,
                deadlines_as_events: false,
            })?,
            None,
        )
    };
    let ics = if let Some(path) = &input.output_path {
        let guard = ctx
            .session()
            .await?
            .guard()
            .ok_or_else(|| OpError::stale("日程账号已变化"))?;
        save(path, snapshot.ics.as_bytes(), input.overwrite, &guard)?;
        None
    } else {
        Some(snapshot.ics)
    };
    Ok(OpSuccess::new(ExportResult {
        exported_count: snapshot.exported_count,
        skipped_unknown_time_count: snapshot.skipped_unknown_time_count,
        ics,
        output_path: input.output_path,
        sources,
    }))
}

#[derive(Serialize, JsonSchema)]
struct SyncResult {
    status: Status,
    pending_count: usize,
    changed_count: usize,
}
#[derive(Serialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub(super) enum Status {
    UpToDate,
    Pending,
    NeedsCreation,
    LocationUnknown,
    Unverified,
    Failed,
    Conflict,
    OutcomeUnknown,
}
async fn sync(ctx: Context, action: AgendaSyncAction) -> Output<SyncResult> {
    let bound = ctx.bind_online(Binding::Sync).await?;
    let route = if action == AgendaSyncAction::DiscardClearedPending {
        None
    } else {
        let username = bound
            .session
            .username()
            .ok_or_else(|| OpError::stale("无法核对日程账号"))?;
        Some(Box::pin(bound.client.verify_bhpan_owner(username)).await?)
    };
    let report = run_sync(&bound, action).await?;
    let (status, error) = sync_result(report.status);
    let data = SyncResult {
        status,
        pending_count: report.pending_count,
        changed_count: report.changed_count,
    };
    let mut output = match route {
        Some(route) => OpSuccess::from(Routed {
            resolution: route.resolution,
            data,
        }),
        None => OpSuccess::new(data),
    };
    output.partial_error = error;
    Ok(output)
}
pub(super) async fn run_sync(
    bound: &super::BoundClient,
    action: AgendaSyncAction,
) -> Result<ubaa_core::facade::AgendaSyncReport, OpError> {
    let mut service = AgendaSyncService::new(
        bound.session.agenda()?,
        bound.session.root().join("agenda_sync"),
    );
    Ok(Box::pin(service.run(&bound.client, action, now()?)).await?)
}
pub(super) fn sync_result(status: AgendaSyncStatus) -> (Status, Option<OpError>) {
    match status {
        AgendaSyncStatus::UpToDate => (Status::UpToDate, None),
        AgendaSyncStatus::Pending => (Status::Pending, None),
        AgendaSyncStatus::NeedsCreation => (
            Status::NeedsCreation,
            Some(OpError::invalid("尚未创建云端日程")),
        ),
        AgendaSyncStatus::LocationUnknown => (
            Status::LocationUnknown,
            Some(OpError::invalid("尚未找到可确认的云端日程")),
        ),
        AgendaSyncStatus::Unverified => (
            Status::Unverified,
            Some(OpError::internal("云端同步能力尚未验证")),
        ),
        AgendaSyncStatus::Failed => (Status::Failed, Some(OpError::internal("同步未完成"))),
        AgendaSyncStatus::Conflict => (
            Status::Conflict,
            Some(OpError::invalid("云端日程已更新，请重新合并")),
        ),
        AgendaSyncStatus::OutcomeUnknown => (
            Status::OutcomeUnknown,
            Some(UbaaError::outcome_unknown("云端提交结果未知，请先拉取核对").into()),
        ),
    }
}
async fn disable(ctx: Context, _: Empty) -> Output<()> {
    super::sync::set_agenda(&ctx.session().await?, false)?;
    Ok(OpSuccess::new(()))
}
async fn force_republish(ctx: Context, _: Empty) -> Output<SyncResult> {
    sync(ctx, AgendaSyncAction::ForceRepublish).await
}
async fn discard_pending(ctx: Context, _: Empty) -> Output<SyncResult> {
    sync(ctx, AgendaSyncAction::DiscardClearedPending).await
}
async fn pull(ctx: Context, _: Empty) -> Output<SyncResult> {
    sync(ctx, AgendaSyncAction::Pull).await
}
async fn push(ctx: Context, _: Empty) -> Output<SyncResult> {
    sync(ctx, AgendaSyncAction::Push).await
}
async fn sync_create(ctx: Context, _: Empty) -> Output<SyncResult> {
    sync(ctx, AgendaSyncAction::CreateConfirmed).await
}

#[cfg(test)]
mod tests {
    use super::super::find_by_id;
    use serde_json::json;

    #[test]
    fn 日程清理与同步不需要确认参数() {
        for name in [
            "agenda.clear",
            "agenda.sync.pull",
            "agenda.sync.push",
            "agenda.sync.create",
        ] {
            let spec = find_by_id(name).unwrap();
            let schema = jsonschema::validator_for(&(spec.input_schema)()).unwrap();
            assert!(schema.is_valid(&json!({})));
            assert!(!schema.is_valid(&json!({"confirm_write":true})));
            assert!(spec.recovery_target.is_none());
        }
    }
}

#[test]
fn 空档按校园日期裁剪跨日和重叠事项并排除全天事项() {
    use serde_json::json;
    let input: FreeSlots =
        serde_json::from_value(json!({"from":"2026-05-01","to":"2026-05-04"})).unwrap();
    let period = |start: &str, end: &str| AgendaTiming::Period {
        start: Some(AgendaTime::new(start.parse().unwrap())),
        end: Some(AgendaTime::new(end.parse().unwrap())),
    };
    let slots = input
        .intervals(
            [
                period("2026-05-01T08:30:00+08:00", "2026-05-01T10:00:00+08:00"),
                period("2026-04-30T23:00:00+08:00", "2026-05-01T09:00:00+08:00"),
                period("2026-05-01T10:25:00+08:00", "2026-05-01T11:00:00+08:00"),
                AgendaTiming::AllDay {
                    from: "2026-05-02".parse().unwrap(),
                    to: "2026-05-03".parse().unwrap(),
                },
            ]
            .into_iter(),
        )
        .unwrap();
    assert_eq!(
        json!(slots),
        json!([
            {"start":"2026-05-01T11:00:00","end":"2026-05-01T22:00:00"},
            {"start":"2026-05-03T08:00:00","end":"2026-05-03T22:00:00"}
        ])
    );
}

#[test]
fn 导出默认保留已有文件且账号失效时不能覆盖() {
    let root = ubaa_test_support::test_temp_dir("ops_export").unwrap();
    let path = root.join("calendar.ics");
    let guard = AccountFence::new(1);
    save(&path, b"one", false, &guard).unwrap();
    assert!(save(&path, b"two", false, &guard).is_err());
    assert_eq!(fs::read(&path).unwrap(), b"one");
    save(&path, b"two", true, &guard).unwrap();
    guard.revoke();
    assert!(save(&path, b"three", true, &guard).is_err());
    assert_eq!(fs::read(&path).unwrap(), b"two");
}

#[tokio::test]
async fn 本机日程可离线编辑查询导出并清除未同步记录() {
    use crate::{session::Session, vault::Vault};
    use serde_json::json;
    let root = ubaa_test_support::test_temp_dir("ops_agenda").unwrap();
    let vault = Vault::memory(root.join("vault")).unwrap();
    let state = json!({"owner":{"username":"fixture","dataId":"a".repeat(32)},"canRestore":true,"revision":1,"pending":null});
    vault
        .coordinate(|tx| tx.write("account-state.v1", &state.to_string()))
        .unwrap();
    let session = Session::open(root.to_path_buf(), Arc::new(vault), || true)
        .await
        .unwrap();
    let ctx = Arc::new(OperationContext::with_factory(session, |_| {
        panic!("本机日程不需要网络客户端")
    }));
    let run = |name: &'static str, args: serde_json::Value| {
        let ctx = ctx.clone();
        async move {
            let spec = super::find_by_id(name).unwrap();
            assert!(
                jsonschema::validator_for(&(spec.input_schema)())
                    .unwrap()
                    .is_valid(&args),
                "{name}"
            );
            let result = super::dispatch_json(ctx, name, args).await.unwrap();
            assert!(
                jsonschema::validator_for(&(spec.output_schema)())
                    .unwrap()
                    .is_valid(&json!(result)),
                "{name}"
            );
            result.data
        }
    };
    let mut draft = json!({"kind":"event","title":"讨论","start":"2026-05-01T09:00:00+08:00","end":"2026-05-01T10:00:00+08:00"});
    let item = run("agenda.create", draft.clone()).await;
    draft["id"] = item["id"].clone();
    draft["scope"] = json!("all");
    draft["title"] = json!("晨会");
    run("agenda.edit", draft).await;
    let range = json!({"from":"2026-05-01","to":"2026-05-02"});
    assert_eq!(
        run("agenda.list", range.clone()).await["entries"][0]["item"]["content"]["title"],
        "晨会"
    );
    assert_eq!(
        run("agenda.free_slots", range.clone()).await["slots"][0]["end"],
        "2026-05-01T09:00:00"
    );
    assert!(
        run("agenda.export", range).await["ics"]
            .as_str()
            .unwrap()
            .contains("晨会")
    );
    let occurrence = json!({"id":item["id"],"at":"2026-05-01T09:00:00+08:00"});
    run("agenda.complete", occurrence.clone()).await;
    run("agenda.reopen", occurrence).await;
    let key = json!({"source":"exam","upstream_id":"fixture"});
    let mut overlay = key.clone();
    overlay["hidden"] = json!(true);
    run("agenda.overlay.set", overlay).await;
    assert_eq!(run("agenda.overlay.get", key.clone()).await["hidden"], true);
    run("agenda.overlay.clear", key).await;
    assert_eq!(run("agenda.unsynced", json!({})).await["count"], 2);
    assert_eq!(run("agenda.clear", json!({})).await["cleared_unsynced"], 2);
    assert!(run("agenda.show", json!({"id":item["id"]})).await.is_null());
}
