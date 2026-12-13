use super::{CampusTask, CampusTtl, Coverage, Source, SourceStatus};
use chrono::NaiveDate;
use ubaa_core::facade::{
    AccountScope, AgendaQuery, AgendaQueryResult, AgendaSourceAvailability, AgendaSourceState,
    CacheCompleteness, CacheQuery, CampusArea, ReadonlyFeature, Week,
};

impl CampusTask {
    pub(crate) fn sources(self, account: AccountScope) -> &'static [Source] {
        match self {
            CampusTask::Schedule => &[Source::Schedule],
            CampusTask::Exams => &[Source::Exam],
            CampusTask::Assignments => &[Source::Spoc, Source::Judge],
            CampusTask::Personal => &[Source::Personal],
            CampusTask::Conflicts | CampusTask::Study { .. } => match account.effective_campus() {
                CampusArea::Beijing => &[
                    Source::Schedule,
                    Source::Exam,
                    Source::Personal,
                    Source::Cgyy,
                ],
                CampusArea::Hangzhou => &[Source::Schedule, Source::Exam, Source::Personal],
            },
        }
    }
}

impl Source {
    #[must_use]
    pub fn feature(self) -> Option<ReadonlyFeature> {
        Some(match self {
            Self::Schedule => ReadonlyFeature::Schedule,
            Self::Exam => ReadonlyFeature::Exam,
            Self::Spoc => ReadonlyFeature::Spoc,
            Self::Judge => ReadonlyFeature::Judge,
            Self::Cgyy => ReadonlyFeature::Cgyy,
            Self::Personal => return None,
        })
    }
}

pub(super) fn sources(
    requested: &[Source],
    scope: &AgendaQuery,
    agenda: &AgendaQueryResult,
    weeks: &[Week],
    ttl: CampusTtl,
) -> Vec<SourceStatus> {
    requested
        .iter()
        .map(|&source| SourceStatus {
            source,
            state: state(source, scope, agenda, weeks, ttl),
        })
        .collect()
}

fn state(
    source: Source,
    scope: &AgendaQuery,
    agenda: &AgendaQueryResult,
    weeks: &[Week],
    ttl: CampusTtl,
) -> Coverage {
    // Core 成功展开本地日程后才会返回查询结果。
    let seconds = match source {
        Source::Schedule | Source::Cgyy => ttl.schedule,
        Source::Exam => ttl.exam,
        Source::Spoc => ttl.spoc,
        Source::Judge => ttl.judge,
        Source::Personal => return Coverage::Complete,
    };
    let Some(s) = agenda
        .sources
        .iter()
        .find(|s| Some(s.feature) == source.feature())
    else {
        return Coverage::Missing;
    };
    if s.state == AgendaSourceState::Unobserved || s.observations.is_empty() {
        return Coverage::Missing;
    }
    if s.state == AgendaSourceState::Degraded
        || !s.missing_scopes.is_empty()
        || s.unprojectable_count != 0
        || s.observations
            .iter()
            .any(|o| o.completeness != CacheCompleteness::Complete)
        || (source == Source::Schedule && !covers_days(s, scope, weeks))
    {
        return Coverage::Partial;
    }
    if s.observations
        .iter()
        .any(|o| !o.is_fresh(scope.now.datetime.timestamp(), seconds))
    {
        return Coverage::Stale;
    }
    Coverage::Complete
}

fn week_date(raw: &str) -> Option<NaiveDate> {
    NaiveDate::parse_from_str(raw.trim().split([' ', 'T']).next()?, "%Y-%m-%d").ok()
}

// 教学周的结束日包含当天。周次元数据本身不能证明已经读到每一天的课表。
fn covers_days(s: &AgendaSourceAvailability, scope: &AgendaQuery, weeks: &[Week]) -> bool {
    // semester_imported 描述整学期导入情况；单周缓存也能完整覆盖指定日期。
    if !s.observations.iter().any(
        |o| matches!(&o.scope.query, CacheQuery::ScheduleWeeks { term } if term == &scope.term),
    ) {
        return false;
    }
    for day in scope.from.iter_days().take_while(|d| *d < scope.to) {
        let Some(w) = week_for_day(&scope.term, weeks, day) else {
            return false;
        };
        if !s.observations.iter().any(|o| {
            matches!(&o.scope.query, CacheQuery::ScheduleWeek { term, week }
            if term == &scope.term && *week == w.serial_number)
        }) {
            return false;
        }
    }
    true
}

/// 只返回指定学期中唯一覆盖该日期的教学周，刷新与覆盖判断共用同一边界。
#[must_use]
pub fn week_for_day<'a>(term: &str, weeks: &'a [Week], day: NaiveDate) -> Option<&'a Week> {
    let mut covering = weeks.iter().filter(|w| {
        w.term == term
            && w.serial_number > 0
            && week_date(&w.start_date)
                .zip(week_date(&w.end_date))
                .is_some_and(|(a, b)| (0..=6).contains(&(b - a).num_days()) && a <= day && day <= b)
    });
    let week = covering.next()?;
    covering.next().is_none().then_some(week)
}
