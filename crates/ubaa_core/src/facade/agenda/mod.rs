//! 本地日程查询不持有 UbaaClient，不可能发起学校请求。
use super::{
    AgendaEntry, AgendaStore, AgendaTime, CacheCompleteness, CacheError, CachePayload, CacheQuery,
    CacheRecord, CacheResult, CacheScope, ConnectionMode, OfflineCache, ReadonlyFeature,
    SchoolAgendaContext, SchoolAgendaItem, Week, YgdkAgendaSettings,
};
use crate::cache::CachedSemesterSchedule;
use chrono::NaiveDate;

const SCHOOL_SOURCES: &[ReadonlyFeature] = &[
    ReadonlyFeature::Bykc,
    ReadonlyFeature::Spoc,
    ReadonlyFeature::Judge,
    ReadonlyFeature::Cgyy,
    ReadonlyFeature::Signin,
    ReadonlyFeature::Exam,
    ReadonlyFeature::Ygdk,
    ReadonlyFeature::Schedule,
];

mod export;
pub use export::AgendaCachedExportResult;

#[derive(Clone, Debug)]
pub struct AgendaQuery {
    pub route: ConnectionMode,
    /// 课表与考试的明确学期；为空时只跳过这两个来源。
    /// 其他来源仍使用同账号、同路线缓存，SPOC 和阳光沿现有缓存的当前选择。
    pub term: String,
    pub from: NaiveDate,
    pub to: NaiveDate,
    pub now: AgendaTime,
    pub include_hidden: bool,
    pub ygdk: YgdkAgendaSettings,
}
impl AgendaQuery {
    #[must_use]
    pub fn new(
        route: ConnectionMode,
        term: String,
        from: NaiveDate,
        to: NaiveDate,
        now: AgendaTime,
    ) -> Self {
        Self {
            route,
            term,
            from,
            to,
            now,
            include_hidden: false,
            ygdk: YgdkAgendaSettings::default(),
        }
    }
}
#[derive(Clone, Debug, PartialEq)]
pub struct AgendaCacheObservation {
    pub scope: CacheScope,
    pub fetched_at: i64,
    pub last_verified_at: i64,
    pub last_attempt_at: i64,
    pub last_attempt_succeeded: bool,
    pub completeness: CacheCompleteness,
}
impl AgendaCacheObservation {
    #[must_use]
    pub fn is_fresh(&self, now: i64, ttl_seconds: i64) -> bool {
        self.last_attempt_succeeded
            && self.completeness == CacheCompleteness::Complete
            && self.last_attempt_at == self.last_verified_at
            && ttl_seconds >= 0
            && now
                .checked_sub(self.last_verified_at)
                .is_some_and(|age| age >= 0 && age <= ttl_seconds)
    }
}
impl From<&CacheRecord> for AgendaCacheObservation {
    fn from(v: &CacheRecord) -> Self {
        Self {
            scope: v.scope.clone(),
            fetched_at: v.fetched_at,
            last_verified_at: v.last_verified_at,
            last_attempt_at: v.last_attempt_at,
            last_attempt_succeeded: v.last_attempt_succeeded,
            completeness: v.completeness,
        }
    }
}
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum AgendaSourceState {
    /// 尚未观测到本地缓存（如首次离线或未访问过的来源）。
    Unobserved,
    /// 已有完整可用缓存。
    Cached,
    /// 已有缓存但存在缺失子作用域、部分结果或投影异常。
    Degraded,
}

#[derive(Clone, Debug, PartialEq)]
pub struct AgendaSourceAvailability {
    pub feature: ReadonlyFeature,
    pub state: AgendaSourceState,
    pub observations: Vec<AgendaCacheObservation>,
    pub missing_scopes: Vec<CacheScope>,
    /// 仅课表有值；零散周缓存不能成为完整导入证明。
    pub semester_imported: Option<bool>,
    /// 字段缺失、无稳定键或教学周冲突导致无法投影的记录数。
    pub unprojectable_count: usize,
}
#[derive(Clone, Debug, PartialEq)]
pub struct AgendaQueryResult {
    pub entries: Vec<AgendaEntry>,
    pub sources: Vec<AgendaSourceAvailability>,
}
impl AgendaStore {
    /// 学校缓存未打开时仍可查询本机日程。空学期表示宿主尚不知道学期。
    /// 每个学校来源均返回无缓存状态，不推断学校内容或补造时间。
    ///
    /// # Errors
    /// 时间或范围无效、日程已退出、展开超限或日程文件损坏时返回本地错误。
    pub fn query_local_agenda(&self, query: &AgendaQuery) -> CacheResult<AgendaQueryResult> {
        if !query.now.valid() {
            return Err(CacheError::InvalidInput);
        }
        let entries = self.merge_school(query.from, query.to, Vec::new(), query.include_hidden)?;
        let sources = SCHOOL_SOURCES
            .iter()
            .copied()
            .map(|feature| AgendaSourceAvailability {
                feature,
                state: AgendaSourceState::Unobserved,
                observations: Vec::new(),
                missing_scopes: Vec::new(),
                semester_imported: (feature == ReadonlyFeature::Schedule).then_some(false),
                unprojectable_count: 0,
            })
            .collect();
        Ok(AgendaQueryResult { entries, sources })
    }
}
impl OfflineCache {
    /// 仅比较本机随机账号别名，供宿主在学校缓存降级前排除串号。
    #[must_use]
    pub fn matches_agenda_account(&self, agenda: &AgendaStore) -> bool {
        self.account_alias() == agenda.account_alias()
    }
    /// 只读本地业务缓存与同账号日程，返回日期范围内的统一条目和逐范围缓存时间。
    ///
    /// # Errors
    /// 账号不符、退出、输入非法、记录损坏、展开或缓存页数超限时返回稳定本地错误。
    pub fn query_agenda(
        &self,
        agenda: &AgendaStore,
        query: &AgendaQuery,
    ) -> CacheResult<AgendaQueryResult> {
        self.query_agenda_sources(agenda, query, SCHOOL_SOURCES)
    }

    /// 将指定的学校来源与同账号本机日程合并。重复来源只读一次，未选择的来源不参与完整性判断。
    /// 阳光打卡依赖课表的教学周，必须同时选择课表。仅查个人日程可用 `AgendaStore::query_local_agenda`。
    ///
    /// # Errors
    /// 来源不属于日程、缺少必要来源、账号不符或本地查询失败时返回缓存错误。
    pub fn query_agenda_sources(
        &self,
        agenda: &AgendaStore,
        query: &AgendaQuery,
        features: &[ReadonlyFeature],
    ) -> CacheResult<AgendaQueryResult> {
        if !self.matches_agenda_account(agenda)
            || features.iter().any(|f| !SCHOOL_SOURCES.contains(f))
            || (features.contains(&ReadonlyFeature::Ygdk)
                && !features.contains(&ReadonlyFeature::Schedule))
        {
            return Err(CacheError::InvalidInput);
        }
        let (school, sources) = self.school_agenda(query, features)?;
        let entries = agenda.merge_school(query.from, query.to, school, query.include_hidden)?;
        Ok(AgendaQueryResult { entries, sources })
    }
    fn school_agenda(
        &self,
        query: &AgendaQuery,
        features: &[ReadonlyFeature],
    ) -> CacheResult<(Vec<SchoolAgendaItem>, Vec<AgendaSourceAvailability>)> {
        if !query.now.valid() || query.from >= query.to || (query.to - query.from).num_days() > 3660
        {
            return Err(CacheError::InvalidInput);
        }
        let mut records = Vec::new();
        let mut sources = Vec::new();
        self.repository(|repo| {
            repo.read_in_tx(|batch| {
                for &feature in SCHOOL_SOURCES {
                    if !features.contains(&feature) {
                        continue;
                    }
                    let mut state = AgendaSourceAvailability {
                        feature,
                        state: AgendaSourceState::Unobserved,
                        observations: Vec::new(),
                        missing_scopes: Vec::new(),
                        semester_imported: None,
                        unprojectable_count: 0,
                    };
                    agenda_source_in_batch(batch, query, &mut state, &mut records)?;
                    sources.push(state);
                }
                Ok(())
            })
        })?;
        let current_week = records.iter().find_map(|r| match &r.payload {
            CachePayload::Weeks(weeks) => current_week(weeks, &query.term, query.now),
            _ => None,
        });
        let (school, unavailable) = crate::agenda::projection::project_with_diagnostics(
            &records,
            &SchoolAgendaContext {
                now: query.now,
                current_week,
                ygdk: query.ygdk,
            },
        )?;
        for state in &mut sources {
            state.unprojectable_count += unavailable.get(&state.feature).copied().unwrap_or(0);
            state.state = resolve_source_state(state);
        }
        Ok((school, sources))
    }
}
pub(crate) fn home_sources_in_batch(
    batch: &mut crate::cache::ReadBatch<'_>,
    term: String,
    now: AgendaTime,
) -> CacheResult<(Vec<CacheRecord>, Vec<AgendaSourceAvailability>)> {
    let today = now.datetime.date_naive();
    let query = AgendaQuery::new(ConnectionMode::Direct, term, today, today, now);
    let mut records = Vec::new();
    let mut sources = Vec::new();
    for feature in [
        ReadonlyFeature::Bykc,
        ReadonlyFeature::Spoc,
        ReadonlyFeature::Judge,
        ReadonlyFeature::Cgyy,
        ReadonlyFeature::Signin,
        ReadonlyFeature::Exam,
        ReadonlyFeature::Ygdk,
    ] {
        let mut state = AgendaSourceAvailability {
            feature,
            state: AgendaSourceState::Unobserved,
            observations: Vec::new(),
            missing_scopes: Vec::new(),
            semester_imported: None,
            unprojectable_count: 0,
        };
        agenda_source_in_batch(batch, &query, &mut state, &mut records)?;
        state.state = resolve_source_state(&state);
        sources.push(state);
    }
    Ok((records, sources))
}

fn agenda_source_in_batch(
    batch: &mut crate::cache::ReadBatch<'_>,
    q: &AgendaQuery,
    state: &mut AgendaSourceAvailability,
    records: &mut Vec<CacheRecord>,
) -> CacheResult<()> {
    let scope = |query| CacheScope {
        route: q.route,
        query,
    };
    let now = q.now.datetime.timestamp();
    match state.feature {
        ReadonlyFeature::Spoc => {
            let record = batch.read_projected(&scope(CacheQuery::SpocSelection), now)?;
            collect(record, scope(CacheQuery::SpocSelection), state, records);
        }
        ReadonlyFeature::Ygdk => {
            let selection = crate::cache::ygdk::selection_scope(q.route, now)?;
            let record = batch.read_projected(&selection, now)?;
            collect(record, selection, state, records);
        }
        ReadonlyFeature::Schedule => {
            if q.term.trim().is_empty() {
                state.semester_imported = Some(false);
            } else {
                agenda_schedule_in_batch(batch, q, state, records)?;
            }
        }
        ReadonlyFeature::Cgyy => {
            let hz = scope(CacheQuery::HangzhouCgyyOrders);
            if let Some(record) = batch.read(&hz, now)? {
                collect(Some(record), hz, state, records);
            }
            let first_scope = scope(CacheQuery::CgyyOrders { page: 0, size: 20 });
            let first = batch.read(&first_scope, now)?;
            let pages = match &first {
                Some(CacheRecord {
                    payload: CachePayload::CgyyOrders(page),
                    ..
                }) => page.total_pages.max(1),
                _ => 1,
            };
            if pages > 1000 {
                return Err(CacheError::Capacity);
            }
            if first.is_some() || state.observations.is_empty() {
                collect(first, first_scope, state, records);
            }
            for page in 1..pages {
                let page_scope = scope(CacheQuery::CgyyOrders { page, size: 20 });
                collect(batch.read(&page_scope, now)?, page_scope, state, records);
            }
        }
        ReadonlyFeature::Bykc => {
            let scope = scope(CacheQuery::BykcChosen);
            collect(batch.read(&scope, now)?, scope, state, records);
        }
        ReadonlyFeature::Judge => {
            let scope = scope(CacheQuery::JudgeSummaries {
                include_expired: false,
            });
            collect(batch.read(&scope, now)?, scope, state, records);
        }
        ReadonlyFeature::Signin => {
            let scope = scope(CacheQuery::SigninToday {
                date: q.now.datetime.format("%Y%m%d").to_string(),
            });
            collect(batch.read(&scope, now)?, scope, state, records);
        }
        ReadonlyFeature::Exam => {
            if !q.term.trim().is_empty() {
                let scope = scope(CacheQuery::Exams {
                    term: q.term.clone(),
                });
                collect(batch.read(&scope, now)?, scope, state, records);
            }
        }
        ReadonlyFeature::Portal
        | ReadonlyFeature::Network
        | ReadonlyFeature::Finance
        | ReadonlyFeature::Ihome
        | ReadonlyFeature::HealthCloud
        | ReadonlyFeature::LibBook
        | ReadonlyFeature::Library
        | ReadonlyFeature::Grades
        | ReadonlyFeature::Classroom
        | ReadonlyFeature::SpocClassroom
        | ReadonlyFeature::Evaluation
        | ReadonlyFeature::Repair
        | ReadonlyFeature::Dormitory => return Err(CacheError::InvalidInput),
    }
    Ok(())
}

fn agenda_schedule_in_batch(
    batch: &mut crate::cache::ReadBatch<'_>,
    q: &AgendaQuery,
    state: &mut AgendaSourceAvailability,
    records: &mut Vec<CacheRecord>,
) -> CacheResult<()> {
    let now = q.now.datetime.timestamp();
    let imported_scope = CacheScope {
        route: q.route,
        query: CacheQuery::ImportedSchedules,
    };
    let imported = batch.read(&imported_scope, now)?;
    state.semester_imported = Some(
        matches!(&imported, Some(CacheRecord { payload: CachePayload::ImportedSchedules(values), .. }) if values.iter().any(|s| s.term_code == q.term)),
    );
    let scope = CacheScope {
        route: q.route,
        query: CacheQuery::ScheduleWeeks {
            term: q.term.clone(),
        },
    };
    let weeks = agenda_schedule_record_in_batch(batch, &scope, imported.as_ref(), now)?;
    let values = match &weeks {
        Some(CacheRecord {
            payload: CachePayload::Weeks(weeks),
            ..
        }) => {
            if let Ok(weeks) = CachedSemesterSchedule::normalized_weeks(&q.term, weeks.clone()) {
                weeks
            } else {
                state.unprojectable_count += weeks.len().max(1);
                Vec::new()
            }
        }
        _ => Vec::new(),
    };
    collect(weeks, scope, state, records);
    for week in values {
        let start = crate::agenda::projection::parse_date(&week.start_date);
        let end = crate::agenda::projection::parse_date(&week.end_date);
        if week.term != q.term
            || week.serial_number <= 0
            || start
                .zip(end)
                .is_none_or(|(a, b)| !(0..=6).contains(&(b - a).num_days()))
        {
            state.unprojectable_count += 1;
            continue;
        }
        if !start.zip(end).is_some_and(|(a, b)| a < q.to && b >= q.from) {
            continue;
        }
        let scope = CacheScope {
            route: q.route,
            query: CacheQuery::ScheduleWeek {
                term: q.term.clone(),
                week: week.serial_number,
            },
        };
        collect(
            agenda_schedule_record_in_batch(batch, &scope, imported.as_ref(), now)?,
            scope,
            state,
            records,
        );
    }
    Ok(())
}

fn agenda_schedule_record_in_batch(
    batch: &mut crate::cache::ReadBatch<'_>,
    scope: &CacheScope,
    imported: Option<&CacheRecord>,
    now: i64,
) -> CacheResult<Option<CacheRecord>> {
    let direct = batch.read(scope, now)?;
    let projected = imported
        .map(|r| crate::cache::project_imported_schedule(r, scope.clone(), now))
        .transpose()?
        .flatten();
    Ok(crate::cache::newest_schedule(direct, projected))
}
fn collect(
    record: Option<CacheRecord>,
    missing: CacheScope,
    state: &mut AgendaSourceAvailability,
    records: &mut Vec<CacheRecord>,
) {
    if let Some(record) = record {
        state.observations.push((&record).into());
        records.push(record);
    } else {
        state.missing_scopes.push(missing);
    }
}

fn resolve_source_state(state: &AgendaSourceAvailability) -> AgendaSourceState {
    if state.observations.is_empty() {
        return AgendaSourceState::Unobserved;
    }
    let any_partial_or_failed = state
        .observations
        .iter()
        .any(|obs| obs.completeness != CacheCompleteness::Complete || !obs.last_attempt_succeeded);
    if any_partial_or_failed || !state.missing_scopes.is_empty() || state.unprojectable_count > 0 {
        AgendaSourceState::Degraded
    } else {
        AgendaSourceState::Cached
    }
}
fn current_week(weeks: &[Week], term: &str, now: AgendaTime) -> Option<Week> {
    let weeks = CachedSemesterSchedule::normalized_weeks(term, weeks.to_vec()).ok()?;
    let day = now.datetime.date_naive();
    let candidates = weeks
        .iter()
        .filter(|w| {
            w.term == term
                && w.serial_number > 0
                && crate::agenda::projection::parse_date(&w.start_date).is_some_and(|s| s <= day)
                && crate::agenda::projection::parse_date(&w.end_date).is_some_and(|e| day <= e)
        })
        .collect::<Vec<_>>();
    let [week] = candidates.as_slice() else {
        return None;
    };
    let mut week = (*week).clone();
    week.cur_week = true;
    Some(week)
}
pub mod reminders;
#[cfg(test)]
mod tests;
