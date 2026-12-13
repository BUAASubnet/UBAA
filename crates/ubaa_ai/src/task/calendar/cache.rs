//! 核对原业务刷新与实际可读到的同一范围。部分发布可能保留旧记录。
use super::{CalendarEvidence, CalendarOrigin, Coverage, Reader, Source, TaskError, cancelled};
use chrono::Utc;
use ubaa_core::facade::{
    AcademicQuery, AgendaCacheObservation, CacheCompleteness, CacheError, CachePayload,
    CachePublication, CacheQuery, CacheRecord, CacheResult, CacheScope, CgyyCacheQuery,
    CgyyReadData, ErrorCode, OfflineCache, OfflineReadError, OfflineRefresh,
};

pub(super) struct Snapshot {
    pub evidence: CalendarEvidence,
    pub observations: Vec<AgendaCacheObservation>,
}

impl Snapshot {
    pub fn new(source: Source, ttl: i64) -> Self {
        Self {
            evidence: CalendarEvidence {
                source,
                authentication_required: false,
                origin: CalendarOrigin::Missing,
                status: Coverage::Complete,
                route: None,
                verified_at: None,
                ttl_seconds: Some(ttl),
            },
            observations: vec![],
        }
    }

    pub fn observe(&mut self, record: &CacheRecord, online: bool) {
        let evidence = &mut self.evidence;
        evidence.route = Some(record.scope.route);
        evidence.origin = if online && evidence.origin != CalendarOrigin::Cache {
            CalendarOrigin::Online
        } else {
            CalendarOrigin::Cache
        };
        let at = record.last_verified_at;
        evidence.verified_at = Some(evidence.verified_at.map_or(at, |old| old.min(at)));
        if record.completeness != CacheCompleteness::Complete || !record.failed_subscopes.is_empty()
        {
            evidence.degrade(Coverage::Partial);
        } else if !record.is_fresh(
            Utc::now().timestamp(),
            evidence.ttl_seconds.expect("学校来源有有效期"),
        ) {
            evidence.degrade(Coverage::Stale);
        }
        // 学期选择参与 TTL 判断，但不属于 Core 单日日程的观测范围。
        if !matches!(
            record.scope.query,
            CacheQuery::ExamTerms | CacheQuery::ScheduleTerms
        ) {
            self.observations.push(record.into());
        }
    }

    pub fn finish(mut self) -> CalendarEvidence {
        // 只有学期或周次元数据时，不能用它的时间冒充课表或考试的获取时间。
        if !self.observations.iter().any(|o| {
            matches!(
                o.scope.query,
                CacheQuery::ScheduleWeek { .. }
                    | CacheQuery::Exams { .. }
                    | CacheQuery::CgyyOrders { .. }
            )
        }) {
            self.evidence.missing();
        }
        self.evidence
    }
}

pub(super) enum Range {
    Academic(AcademicQuery),
    Orders(i32),
}

impl Range {
    fn scope(&self, reader: &Reader<'_>) -> CacheScope {
        CacheScope {
            route: reader.context.route,
            query: match self {
                Self::Academic(query) => query.cache_query(),
                Self::Orders(page) => CacheQuery::CgyyOrders {
                    page: *page,
                    size: 20,
                },
            },
        }
    }
}

struct Publication {
    payload: CachePayload,
    at: i64,
}

enum Issue {
    Cancelled,
    Authentication,
    Incomplete(Coverage),
}

impl From<CacheError> for Issue {
    fn from(error: CacheError) -> Self {
        match error {
            CacheError::Inactive | CacheError::Superseded => Self::Cancelled,
            CacheError::Unavailable
            | CacheError::Busy
            | CacheError::InvalidInput
            | CacheError::Corrupt
            | CacheError::UnsupportedVersion
            | CacheError::Capacity => Self::Incomplete(Coverage::Failed),
        }
    }
}

impl From<OfflineReadError> for Issue {
    fn from(error: OfflineReadError) -> Self {
        match error {
            OfflineReadError::IdentityMismatch { .. } => Self::Cancelled,
            OfflineReadError::Cache(error) => error.into(),
            OfflineReadError::Read(error)
                if error.error.code == ErrorCode::AuthenticationRequired =>
            {
                Self::Authentication
            }
            OfflineReadError::Read(error) => {
                Self::Incomplete(if error.error.code == ErrorCode::Unsupported {
                    Coverage::Unsupported
                } else {
                    Coverage::Failed
                })
            }
        }
    }
}

fn published<T>(result: OfflineRefresh<T>, expected: &CacheScope) -> Result<(T, i64), Issue> {
    if let Some(error) = result.save_error {
        return Err(error.into());
    }
    if &result.scope != expected
        || result.resolution.mode != expected.route
        || result.online_route != Some(expected.route)
    {
        return Err(Issue::Incomplete(Coverage::Failed));
    }
    Ok((result.data, result.fetched_at))
}

impl Reader<'_> {
    async fn refresh_range(
        &self,
        cache: &OfflineCache,
        range: Range,
        scope: &CacheScope,
    ) -> Result<Publication, Issue> {
        let (payload, at) = match range {
            Range::Academic(query) => published(
                self.client.refresh_cached_academic(cache, query).await?,
                scope,
            )?,
            Range::Orders(page) => {
                let query = CgyyCacheQuery::Orders { page, size: 20 };
                let value = self.client.refresh_cached_cgyy(cache, query).await?;
                let (data, at) = published(value.result, scope)?;
                let CgyyReadData::Orders(orders) = data else {
                    return Err(Issue::Incomplete(Coverage::Failed));
                };
                if !value.complete || value.publication != Some(CachePublication::Stored) {
                    return Err(Issue::Incomplete(Coverage::Partial));
                }
                (CachePayload::CgyyOrders(orders.into()), at)
            }
        };
        Ok(Publication { payload, at })
    }

    pub async fn load(
        &self,
        source: &mut Snapshot,
        range: Range,
    ) -> Result<Option<CacheRecord>, TaskError> {
        let Some(cache) = self.context.cache.as_ref() else {
            source.evidence.degrade(Coverage::Failed);
            return Ok(None);
        };
        let scope = range.scope(self);
        // 学期或分页依据只有旧副本时，不用旧参数继续在线请求。
        let publication = if self.refresh && source.evidence.status == Coverage::Complete {
            self.check()?;
            let result = self.refresh_range(cache, range, &scope).await;
            self.check()?;
            match result {
                Ok(value) => Some(value),
                Err(Issue::Cancelled) => return Err(cancelled()),
                Err(Issue::Authentication) => {
                    source.evidence.authentication_required = true;
                    source.evidence.degrade(Coverage::Failed);
                    return Ok(None);
                }
                Err(Issue::Incomplete(status)) => {
                    source.evidence.degrade(status);
                    None
                }
            }
        } else {
            None
        };
        let record = match read_record(cache, &scope) {
            Ok(Some(record)) if record.scope == scope => record,
            Err(CacheError::Inactive | CacheError::Superseded) => return Err(cancelled()),
            Ok(_) | Err(_) => {
                source.evidence.degrade(Coverage::Failed);
                return Ok(None);
            }
        };
        let online = publication.is_some_and(|value| {
            value.at == record.last_verified_at && value.payload == record.payload
        });
        if self.refresh && !online && source.evidence.status == Coverage::Complete {
            source.evidence.degrade(Coverage::Partial);
        }
        source.observe(&record, online);
        Ok(Some(record))
    }
}

// 日程先读精确周，再退至完整导入。导入投影沿用调用方传入的路线，必须先核实原记录。
fn read_record(cache: &OfflineCache, scope: &CacheScope) -> CacheResult<Option<CacheRecord>> {
    let now = Utc::now().timestamp();
    let exact = cache.read(scope, now)?;
    if exact.is_some()
        || !matches!(
            scope.query,
            CacheQuery::ScheduleWeeks { .. }
                | CacheQuery::ScheduleWeek { .. }
                | CacheQuery::ScheduleTerms
        )
    {
        return Ok(exact);
    }
    let imported = CacheScope {
        route: scope.route,
        query: CacheQuery::ImportedSchedules,
    };
    if !cache
        .read(&imported, now)?
        .is_some_and(|record| record.scope == imported)
    {
        return Ok(None);
    }
    cache.read_imported_schedule(scope.route, scope.query.clone())
}
