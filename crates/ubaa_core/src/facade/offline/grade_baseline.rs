use super::{
    CacheError, CachePayload, CacheQuery, CacheResult, CacheScope, OfflineCache, UbaaClient,
};
use crate::cache::{
    CacheCompleteness, CachedGradeScoreBaseline, GradeBaselineDegree, OfflineRepository,
};
use crate::domain::ConnectionMode;

fn scope(route: ConnectionMode, term: &str, degree: Option<GradeBaselineDegree>) -> CacheScope {
    CacheScope {
        route,
        query: CacheQuery::GradeScoreBaseline {
            term: term.into(),
            degree,
        },
    }
}

fn read(
    repository: &mut OfflineRepository,
    scope: &CacheScope,
    now: i64,
) -> CacheResult<Option<CachedGradeScoreBaseline>> {
    repository
        .read(scope, now)?
        .map(|record| {
            if let CachePayload::GradeScoreBaseline(value) = record.payload
                && record.completeness == CacheCompleteness::Complete
                && value.valid()
            {
                return Ok(value);
            }
            Err(CacheError::Corrupt)
        })
        .transpose()
}

fn save(
    repository: &mut OfflineRepository,
    route: ConnectionMode,
    value: CachedGradeScoreBaseline,
    degree: Option<GradeBaselineDegree>,
    now: i64,
) -> CacheResult<()> {
    let ticket = repository.begin_read(scope(route, &value.term_code, degree))?;
    repository
        .publish(
            &ticket,
            CachePayload::GradeScoreBaseline(value),
            now,
            CacheCompleteness::Complete,
        )
        .map(|_| ())
}

impl OfflineCache {
    /// 精确学期的派生基线，不获取网络锁或恢复认证。
    ///
    /// # Errors
    /// 仓库、账号生命周期、范围或密文无效时保留缓存错误分类。
    pub fn read_grade_score_baseline(
        &self,
        route: ConnectionMode,
        term: &str,
    ) -> CacheResult<Option<CachedGradeScoreBaseline>> {
        self.repository(|repository| {
            read(
                repository,
                &scope(route, term, None),
                chrono::Utc::now().timestamp(),
            )
        })
    }

    /// 同一本地锁内读取原基线并保存本次完整观察，返回比较所需的原值。
    ///
    /// # Errors
    /// 空集合、非法字段、保存失败或退出/清理栅栏均返回错误，不制造首次观察。
    pub fn update_grade_score_baseline(
        &self,
        route: ConnectionMode,
        latest: CachedGradeScoreBaseline,
    ) -> CacheResult<Option<CachedGradeScoreBaseline>> {
        if !latest.valid() {
            return Err(CacheError::InvalidInput);
        }
        self.repository(|repo| update(repo, route, latest, None))
    }
}

fn update(
    repository: &mut OfflineRepository,
    route: ConnectionMode,
    latest: CachedGradeScoreBaseline,
    degree: Option<GradeBaselineDegree>,
) -> CacheResult<Option<CachedGradeScoreBaseline>> {
    if !latest.valid() {
        return Err(CacheError::InvalidInput);
    }
    let now = chrono::Utc::now().timestamp();
    let current_scope = scope(route, &latest.term_code, degree);
    let previous = read(repository, &current_scope, now)?;
    save(repository, route, latest, degree, now)?;
    Ok(previous)
}

impl UbaaClient {
    /// 读取统一仓储内当前账号的成绩基线。
    ///
    /// # Errors
    /// 账号版本失效、学期无效或仓库读取失败。
    pub fn read_grade_score_baseline(
        &self,
        route: ConnectionMode,
        term: &str,
        degree: Option<GradeBaselineDegree>,
    ) -> CacheResult<Option<CachedGradeScoreBaseline>> {
        self.repository.with_sqlite(|repo| {
            read(
                repo,
                &scope(route, term, degree),
                chrono::Utc::now().timestamp(),
            )
        })
    }

    /// 保存新观察，返回比较所需的原值。
    ///
    /// # Errors
    /// 账号版本失效、参数非法或仓库事务失败。
    pub fn update_grade_score_baseline(
        &self,
        route: ConnectionMode,
        latest: CachedGradeScoreBaseline,
        degree: Option<GradeBaselineDegree>,
    ) -> CacheResult<Option<CachedGradeScoreBaseline>> {
        self.repository
            .with_sqlite(|repo| update(repo, route, latest, degree))
    }
}
