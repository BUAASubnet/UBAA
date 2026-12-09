//! 缓存持久合同只包含可再次阅读的数据，不包含写入资格。
use super::{
    CachedBykcChosen, CachedBykcCourse, CachedBykcCoursePage, CachedCgyyDayInfo, CachedCgyyOrder,
    CachedCgyyOrdersPage, CachedEvaluationCourses, CachedGradeScoreBaseline,
    CachedLibBookBookingsPage, CachedLibBookSeat, CachedMaskedProfile, CachedSemesterSchedule,
    CachedSigninClass, CachedYgdkOverview, CachedYgdkRecordsPage, CachedYgdkRecordsSelection,
};
use super::{CachedCampusMetrics, CachedDisplayProfile};
use crate::domain::{
    Assignment, CgyyPurposeTypes, CgyyVenueSite, ClassroomQuery, ConnectionMode, Course,
    ExamArrangement, GradeData, GradeOverview, JudgeAssignmentDetail, JudgeAssignmentSummary,
    LibBookArea, LibBookAreaDetail, LibBookLibrary, Term, TodayClass, Week, WeeklySchedule,
};
use crate::domain::{BykcStatistics, BykcUserProfile, SpocAssignmentDetail, SpocAssignments};
use crate::domain::{NetworkUsage, PortalProfile};
use serde::{Deserialize, Serialize};

/// 独立于 Session 和 Bridge 的业务缓存版本（v9 四表结构 + 不可淘汰 `user_state` + 作用域水位）。
pub const CACHE_SCHEMA_VERSION: u32 = 9;

/// 精确业务查询；日期使用既有校园日期，不在读取时替换成今天。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum CacheQuery {
    ImportedSchedules,
    /// 本学期课表导入进度，可由业务缓存淘汰。
    ScheduleImport {
        term: String,
    },
    MaskedProfile,
    DisplayProfile,
    YgdkRecordsSelection,
    YgdkRecords {
        classify_id: i32,
        page: i32,
        size: i32,
    },
    /// 当前评教任务固定第1页/每页10；不代表历史或全部学期。
    EvaluationCurrent,
    LibBookLibraries {
        day: String,
    },
    LibBookAreas {
        premises_id: String,
        storey_id: Option<String>,
        day: String,
    },
    LibBookAreaDetail {
        area_id: String,
    },
    LibBookSeats {
        area_id: String,
        day: String,
        start_time: String,
        end_time: String,
    },
    LibBookBookings {
        page: i32,
        limit: i32,
    },
    ScheduleToday {
        date: String,
    },
    ScheduleWeek {
        term: String,
        week: i32,
    },
    CgyySites,
    CgyyPurposes,
    CgyyDay {
        site_id: i32,
        date: String,
    },
    CgyyOrders {
        page: i32,
        size: i32,
    },
    CgyyDetail {
        order_id: i32,
    },
    BykcProfile,
    BykcCourses {
        page: i32,
        size: i32,
        all: bool,
    },
    BykcDetail {
        course_id: i64,
    },
    BykcChosen,
    BykcStatistics,
    ScheduleTerms,
    ExamTerms,
    ScheduleWeeks {
        term: String,
    },
    Exams {
        term: String,
    },
    Grades {
        term: String,
    },
    GradesOverview,
    GradeScoreBaseline {
        term: String,
        #[serde(default, skip_serializing_if = "Option::is_none")]
        degree: Option<super::GradeBaselineDegree>,
    },
    JudgeLinkOverrides {
        term: String,
    },
    Classrooms {
        campus: i32,
        date: String,
    },
    SigninToday {
        date: String,
    },
    SpocSelection,
    SpocTerm {
        term: String,
    },
    SpocPage {
        term: String,
        page: u32,
        size: u32,
    },
    SpocDetail {
        assignment_id: String,
    },
    YgdkOverviewSelection {
        week_start: String,
    },
    YgdkOverviewPeriod {
        classify_id: i32,
        term_id: Option<i32>,
        week_start: String,
    },
    JudgeCourses,
    JudgeCourseReview {
        course_id: String,
    },
    JudgeAssignments {
        course_id: String,
    },
    JudgeSummaries {
        include_expired: bool,
    },
    JudgeDetail {
        course_id: String,
        assignment_id: String,
    },
    /// 门户身份与学院，仅供“我的”页展示。
    CampusProfile,
    /// 五项账户指标的逐项最近成功值。
    CampusMetrics,
    /// 网费系统的产品流量表。
    NetworkUsage,
    FinanceIncomes,
}

/// 一个账号库内的精确查询及最近成功来源；路线不参与业务缓存键。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct CacheScope {
    pub route: ConnectionMode,
    pub query: CacheQuery,
}

/// 仅白名单领域值可写入，禁止任意 JSON、原始响应或 action 投影。
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub enum CachePayload {
    ImportedSchedules(Vec<CachedSemesterSchedule>),
    MaskedProfile(CachedMaskedProfile),
    DisplayProfile(CachedDisplayProfile),
    YgdkRecordsSelection(CachedYgdkRecordsSelection),
    YgdkRecords(CachedYgdkRecordsPage),
    EvaluationCurrent(CachedEvaluationCourses),
    LibBookLibraries(Vec<LibBookLibrary>),
    LibBookAreas(Vec<LibBookArea>),
    LibBookAreaDetail(LibBookAreaDetail),
    LibBookSeats(Vec<CachedLibBookSeat>),
    LibBookBookings(CachedLibBookBookingsPage),
    CgyySites(Vec<CgyyVenueSite>),
    CgyyPurposes(CgyyPurposeTypes),
    CgyyDay(CachedCgyyDayInfo),
    CgyyOrders(CachedCgyyOrdersPage),
    CgyyDetail(CachedCgyyOrder),
    BykcProfile(BykcUserProfile),
    BykcCourses(CachedBykcCoursePage),
    BykcDetail(CachedBykcCourse),
    BykcChosen(CachedBykcChosen),
    BykcStatistics(BykcStatistics),
    Today(Vec<TodayClass>),
    SigninToday(Vec<CachedSigninClass>),
    SpocAssignments(SpocAssignments),
    SpocSelection {
        term: String,
    },
    SpocPage {
        data: SpocAssignments,
        page: u32,
        size: u32,
        has_next: Option<bool>,
        pages: Option<u32>,
    },
    SpocDetail(Box<SpocAssignmentDetail>),
    YgdkOverview(CachedYgdkOverview),
    YgdkOverviewSelection {
        classify_id: i32,
        term_id: Option<i32>,
    },
    Week(WeeklySchedule),
    Terms(Vec<Term>),
    Weeks(Vec<Week>),
    Exams(ExamArrangement),
    Grades(GradeData),
    GradesOverview(GradeOverview),
    GradeScoreBaseline(CachedGradeScoreBaseline),
    JudgeLinkOverrides {
        term: String,
        unlinked: std::collections::BTreeSet<String>,
    },
    Classrooms(ClassroomQuery),
    JudgeCourses(Vec<Course>),
    JudgeCourseReview(JudgeCourseReview),
    JudgeAssignments(Vec<Assignment>),
    JudgeSummaries(Vec<JudgeAssignmentSummary>),
    JudgeDetail(Box<JudgeAssignmentDetail>),
    CampusProfile(PortalProfile),
    CampusMetrics(CachedCampusMetrics),
    NetworkUsage(NetworkUsage),
    FinanceIncomes(crate::domain::FinanceIncomes),
}

/// 部分结果不能宣称本次完整，也不能清空旧的完整集合。
#[derive(Clone, Copy, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum CacheCompleteness {
    Complete,
    Partial,
}

/// 缓存写入策略，独立于读回记录的完整度。
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum CacheWriteMode {
    ReplaceComplete,
    StagePartial,
    MergeSubscopes(Vec<SubscopeFailure>),
    PreservePreviousIfIncomplete,
}

/// 缓存业务写入序号与日程文件变更指纹。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct StorageWatermark {
    pub cache_mutation_seq: u64,
    pub agenda_change_fingerprint: u64,
}

/// 在同一次提交中观察到的发布结果、水位和修订号。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[must_use]
pub struct CommitOutcome {
    pub publication: CachePublication,
    pub revision: u64,
    pub mutation_seq: u64,
}

/// 子作用域失败诊断记录（用于 `JudgeSummaries` / `CampusMetrics` 局部合并降级）。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct SubscopeFailure {
    pub scope: String,
    pub code: String,
    pub message: String,
}

/// 无锁读取代次栅栏：读取启动时捕获 `control` 的身份与写单调序。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ReadFence {
    pub database_id: [u8; 16],
    pub account_epoch: u64,
    pub started_seq: u64,
}

/// 一个缓存范围的不可写读取记录。
#[derive(Clone, Debug, Deserialize, PartialEq, Serialize)]
pub struct CacheRecord {
    pub scope: CacheScope,
    pub payload: CachePayload,
    pub fetched_at: i64,
    pub last_attempt_at: i64,
    pub last_verified_at: i64,
    pub last_attempt_succeeded: bool,
    pub revision: i64,
    pub completeness: CacheCompleteness,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub failed_subscopes: Vec<SubscopeFailure>,
}
impl CacheRecord {
    /// 时钟倒退或上次尝试失败时不能把旧数据称为新鲜。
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

/// 账号内密文业务载荷限额；数据库页开销独立受 `SQLite` 页数约束。
#[derive(Clone, Copy, Debug)]
pub struct CacheLimits {
    pub soft_bytes: u64,
    pub hard_bytes: u64,
}
impl Default for CacheLimits {
    fn default() -> Self {
        Self {
            soft_bytes: 50 * 1024 * 1024,
            hard_bytes: 100 * 1024 * 1024,
        }
    }
}

/// 成功保存或因部分更新保留原完整结果。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[must_use]
pub enum CachePublication {
    Stored,
    Preserved,
}

/// 只含稳定类别，不携带 SQL、路径、账号或正文。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum CacheError {
    Unavailable,
    Busy,
    InvalidInput,
    Corrupt,
    UnsupportedVersion,
    Inactive,
    Superseded,
    Capacity,
}
impl std::fmt::Display for CacheError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::Unavailable => "本地缓存暂不可用",
            Self::Busy => "本地缓存正被占用，请稍后重试",
            Self::InvalidInput => "缓存范围无效",
            Self::Corrupt => "缓存或密钥无法校验",
            Self::UnsupportedVersion => "缓存版本暂不支持",
            Self::Inactive => "本机账号已退出",
            Self::Superseded => "缓存任务已失效",
            Self::Capacity => "本地缓存容量不足",
        })
    }
}
impl std::error::Error for CacheError {}
pub type CacheResult<T> = Result<T, CacheError>;

/// 只有仓库能创建的读取凭据；不是学校写入意图，也不包含认证材料。
#[derive(Clone)]
pub struct CacheReadTicket {
    pub(super) account: String,
    pub(super) scope: CacheScope,
    pub(super) epoch: u64,
    pub(super) database_id: [u8; 16],
    pub(super) revision: i64,
    pub(super) started_seq: u64,
    pub(super) generation: u64,
    pub(super) lineage: Option<i64>,
    pub(super) local: Option<std::sync::Arc<()>>,
}

impl CacheReadTicket {
    pub(crate) fn set_source_route(&mut self, route: ConnectionMode) {
        self.scope.route = route;
    }
    pub(crate) fn scope(&self) -> &CacheScope {
        &self.scope
    }

    #[cfg(test)]
    pub(crate) const fn request_revision(&self) -> i64 {
        self.revision
    }
}

impl CacheQuery {
    #[must_use]
    pub(crate) const fn is_user_state(&self) -> bool {
        match self {
            Self::ImportedSchedules
            | Self::JudgeLinkOverrides { .. }
            | Self::GradeScoreBaseline { .. } => true,
            Self::ScheduleImport { .. }
            | Self::MaskedProfile
            | Self::DisplayProfile
            | Self::YgdkRecordsSelection
            | Self::YgdkRecords { .. }
            | Self::EvaluationCurrent
            | Self::LibBookLibraries { .. }
            | Self::LibBookAreas { .. }
            | Self::LibBookAreaDetail { .. }
            | Self::LibBookSeats { .. }
            | Self::LibBookBookings { .. }
            | Self::ScheduleToday { .. }
            | Self::ScheduleWeek { .. }
            | Self::CgyySites
            | Self::CgyyPurposes
            | Self::CgyyDay { .. }
            | Self::CgyyOrders { .. }
            | Self::CgyyDetail { .. }
            | Self::BykcProfile
            | Self::BykcCourses { .. }
            | Self::BykcDetail { .. }
            | Self::BykcChosen
            | Self::BykcStatistics
            | Self::ScheduleTerms
            | Self::ExamTerms
            | Self::ScheduleWeeks { .. }
            | Self::Exams { .. }
            | Self::Grades { .. }
            | Self::GradesOverview
            | Self::Classrooms { .. }
            | Self::SigninToday { .. }
            | Self::SpocSelection
            | Self::SpocTerm { .. }
            | Self::SpocPage { .. }
            | Self::SpocDetail { .. }
            | Self::YgdkOverviewSelection { .. }
            | Self::YgdkOverviewPeriod { .. }
            | Self::JudgeCourses
            | Self::JudgeCourseReview { .. }
            | Self::JudgeAssignments { .. }
            | Self::JudgeSummaries { .. }
            | Self::JudgeDetail { .. }
            | Self::CampusProfile
            | Self::CampusMetrics
            | Self::NetworkUsage
            | Self::FinanceIncomes => false,
        }
    }

    pub(super) const fn is_user_preference(&self) -> bool {
        matches!(
            self,
            Self::JudgeLinkOverrides { .. } | Self::GradeScoreBaseline { .. }
        )
    }

    #[must_use]
    pub(crate) fn watermark_tags(&self) -> Vec<String> {
        match self {
            Self::BykcProfile
            | Self::BykcCourses { .. }
            | Self::BykcChosen
            | Self::BykcStatistics => {
                vec!["__bykc:lists".into()]
            }
            Self::BykcDetail { course_id } => vec![format!("__bykc:detail:{course_id}")],
            Self::LibBookBookings { .. } => vec!["__libbook:bookings".into()],
            Self::LibBookLibraries { day } => vec![
                "__libbook:all".into(),
                format!("__libbook:day:{day}"),
                format!("__libbook:day_only:{day}"),
            ],
            Self::LibBookAreas { day, .. } => vec![
                "__libbook:all".into(),
                format!("__libbook:day:{day}"),
                format!("__libbook:day_only:{day}"),
                "__libbook:areas_any".into(),
            ],
            Self::LibBookAreaDetail { area_id } => vec![
                "__libbook:all".into(),
                format!("__libbook:area:{area_id}"),
                format!("__libbook:area_only:{area_id}"),
                "__libbook:areas_any".into(),
            ],
            Self::LibBookSeats { area_id, day, .. } => vec![
                "__libbook:all".into(),
                format!("__libbook:day:{day}"),
                format!("__libbook:area:{area_id}"),
                format!("__libbook:area_day:{area_id}:{day}"),
            ],
            Self::CgyyOrders { .. } => vec!["__cgyy:orders".into()],
            Self::CgyyDetail { order_id } => {
                vec![
                    "__cgyy:details_all".into(),
                    format!("__cgyy:order:{order_id}"),
                ]
            }
            Self::CgyyDay { site_id, date } => vec![
                "__cgyy:days_all".into(),
                format!("__cgyy:site:{site_id}"),
                format!("__cgyy:date:{date}"),
                format!("__cgyy:site_date:{site_id}:{date}"),
            ],
            Self::YgdkRecordsSelection
            | Self::YgdkOverviewSelection { .. }
            | Self::YgdkOverviewPeriod { .. } => vec!["__ygdk:overview".into()],
            Self::YgdkRecords { classify_id, .. } => {
                vec![format!("__ygdk:classify:{classify_id}")]
            }
            Self::SpocSelection | Self::SpocTerm { .. } | Self::SpocPage { .. } => {
                vec!["__spoc:lists".into()]
            }
            Self::SpocDetail { assignment_id } => vec![format!("__spoc:detail:{assignment_id}")],
            Self::CampusMetrics => vec!["__library:loans".into()],
            Self::SigninToday { .. }
            | Self::EvaluationCurrent
            | Self::CgyySites
            | Self::CgyyPurposes
            | Self::ImportedSchedules
            | Self::ScheduleImport { .. }
            | Self::MaskedProfile
            | Self::DisplayProfile
            | Self::ScheduleToday { .. }
            | Self::ScheduleWeek { .. }
            | Self::ScheduleTerms
            | Self::ExamTerms
            | Self::ScheduleWeeks { .. }
            | Self::Exams { .. }
            | Self::Grades { .. }
            | Self::GradesOverview
            | Self::GradeScoreBaseline { .. }
            | Self::JudgeLinkOverrides { .. }
            | Self::Classrooms { .. }
            | Self::JudgeCourses
            | Self::JudgeCourseReview { .. }
            | Self::JudgeAssignments { .. }
            | Self::JudgeSummaries { .. }
            | Self::JudgeDetail { .. }
            | Self::CampusProfile
            | Self::NetworkUsage
            | Self::FinanceIncomes => Vec::new(),
        }
    }
}

impl CacheScope {
    pub(crate) fn validate(&self) -> CacheResult<()> {
        let id = |s: &str| !s.trim().is_empty() && s.len() <= 1024;
        let date = |s: &str| {
            chrono::NaiveDate::parse_from_str(s, "%Y-%m-%d")
                .is_ok_and(|v| v.format("%Y-%m-%d").to_string() == s)
        };
        let valid = match &self.query {
            CacheQuery::YgdkOverviewSelection { week_start } => valid_observation_week(week_start),
            CacheQuery::YgdkOverviewPeriod {
                classify_id,
                term_id,
                week_start,
            } => {
                *classify_id > 0
                    && term_id.is_none_or(|id| id > 0)
                    && valid_observation_week(week_start)
            }
            CacheQuery::YgdkRecords {
                classify_id,
                page,
                size,
            } => *classify_id > 0 && *page > 0 && *size > 0,
            CacheQuery::LibBookLibraries { day } => date(day),
            CacheQuery::LibBookAreas {
                premises_id,
                storey_id,
                day,
            } => id(premises_id) && storey_id.as_deref().is_none_or(id) && date(day),
            CacheQuery::LibBookAreaDetail { area_id } => id(area_id),
            CacheQuery::LibBookSeats {
                area_id,
                day,
                start_time,
                end_time,
            } => id(area_id) && date(day) && start_time.len() <= 1024 && end_time.len() <= 1024,
            CacheQuery::LibBookBookings { page, limit } => *page > 0 && *limit > 0,
            CacheQuery::CgyyDay { site_id, date } => {
                *site_id > 0
                    && chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d")
                        .is_ok_and(|value| value.format("%Y-%m-%d").to_string() == *date)
            }
            CacheQuery::CgyyOrders { page, size } => *page >= 0 && *size > 0,
            CacheQuery::CgyyDetail { order_id } => *order_id > 0,
            CacheQuery::BykcCourses { page, size, .. } => *page > 0 && *size > 0,
            CacheQuery::BykcDetail { course_id } => *course_id > 0,
            CacheQuery::SigninToday { date } => chrono::NaiveDate::parse_from_str(date, "%Y%m%d")
                .is_ok_and(|value| value.format("%Y%m%d").to_string() == *date),
            CacheQuery::SpocDetail { assignment_id } => id(assignment_id),
            CacheQuery::SpocPage { term, page, size } => id(term) && *page > 0 && *size == 15,
            CacheQuery::ScheduleToday { date } | CacheQuery::Classrooms { date, .. } => {
                chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d")
                    .is_ok_and(|value| value.format("%Y-%m-%d").to_string() == *date)
            }
            CacheQuery::SpocTerm { term }
            | CacheQuery::ScheduleImport { term }
            | CacheQuery::ScheduleWeeks { term }
            | CacheQuery::Exams { term }
            | CacheQuery::JudgeLinkOverrides { term } => id(term),
            CacheQuery::Grades { term } => {
                id(term) && crate::features::grades::parse_term_code(term).is_ok()
            }
            CacheQuery::GradeScoreBaseline { term, .. } => {
                id(term) && super::valid_grade_baseline_term(term)
            }
            CacheQuery::ScheduleWeek { term, week } => id(term) && *week > 0,
            CacheQuery::JudgeAssignments { course_id }
            | CacheQuery::JudgeCourseReview { course_id } => id(course_id),
            CacheQuery::JudgeDetail {
                course_id,
                assignment_id,
            } => id(course_id) && id(assignment_id),
            _ => true,
        };
        if valid {
            Ok(())
        } else {
            Err(CacheError::InvalidInput)
        }
    }
}
impl CachePayload {
    /// SPOC 与校园快照的专用匹配，其他范围返回 None。
    fn spoc_matches(&self, query: &CacheQuery) -> Option<bool> {
        if let Some(matches) = self.campus_matches(query) {
            return Some(matches);
        }
        Some(match (self, query) {
            (Self::SpocSelection { term }, CacheQuery::SpocSelection) => {
                !term.trim().is_empty() && term.len() <= 1024
            }
            (Self::SpocAssignments(data), CacheQuery::SpocTerm { term }) => &data.term_code == term,
            (
                Self::SpocPage {
                    data, page, size, ..
                },
                CacheQuery::SpocPage {
                    term,
                    page: requested_page,
                    size: requested_size,
                },
            ) => &data.term_code == term && page == requested_page && size == requested_size,
            _ => return None,
        })
    }
    fn campus_matches(&self, query: &CacheQuery) -> Option<bool> {
        Some(match (self, query) {
            (Self::CampusProfile(v), CacheQuery::CampusProfile) => {
                !v.identity.trim().is_empty() && !v.department.trim().is_empty()
            }
            (Self::CampusMetrics(v), CacheQuery::CampusMetrics) => v.valid(),
            (Self::FinanceIncomes(v), CacheQuery::FinanceIncomes) => {
                v.entries.len() == v.total as usize
            }
            (Self::NetworkUsage(v), CacheQuery::NetworkUsage) => {
                v.products.iter().all(|p| !p.product_name.trim().is_empty())
            }
            _ => return None,
        })
    }
    fn grades_matches(&self, query: &CacheQuery) -> Option<bool> {
        Some(match (self, query) {
            (
                Self::JudgeLinkOverrides { term, unlinked },
                CacheQuery::JudgeLinkOverrides { term: requested },
            ) => {
                term == requested
                    && unlinked
                        .iter()
                        .all(|id| !id.trim().is_empty() && id.len() <= 1024)
            }
            (Self::GradeScoreBaseline(data), CacheQuery::GradeScoreBaseline { term, .. }) => {
                &data.term_code == term && data.valid()
            }
            (Self::GradesOverview(data), CacheQuery::GradesOverview) => {
                !data.graduate || data.statistics.is_some()
            }
            (Self::Grades(data), CacheQuery::Grades { term }) => {
                &data.term_code == term
                    && data.grades.iter().all(|grade| {
                        grade.credit.is_none_or(f64::is_finite)
                            && grade.term_code.as_ref().is_none_or(|value| value == term)
                    })
            }
            _ => return None,
        })
    }
    pub(super) fn matches(&self, query: &CacheQuery) -> bool {
        if let Some(matches) = self
            .spoc_matches(query)
            .or_else(|| self.grades_matches(query))
        {
            return matches;
        }
        match (self, query) {
            (
                Self::YgdkOverviewSelection {
                    classify_id,
                    term_id,
                },
                CacheQuery::YgdkOverviewSelection { .. },
            ) => *classify_id > 0 && term_id.is_none_or(|id| id > 0),
            (
                Self::YgdkOverview(data),
                CacheQuery::YgdkOverviewPeriod {
                    classify_id,
                    term_id,
                    ..
                },
            ) => data.classify_id == *classify_id && data.summary.term_id == *term_id,

            (Self::ImportedSchedules(values), CacheQuery::ScheduleImport { term }) => {
                matches!(values.as_slice(), [value] if &value.term_code == term && value.is_valid())
            }
            (Self::ImportedSchedules(values), CacheQuery::ImportedSchedules) => {
                super::schedule::valid_collection(values)
            }
            (Self::MaskedProfile(value), CacheQuery::MaskedProfile) => value.valid(),
            (Self::DisplayProfile(value), CacheQuery::DisplayProfile) => value.valid(),
            (Self::YgdkRecordsSelection(v), CacheQuery::YgdkRecordsSelection) => v.classify_id > 0,
            (
                Self::YgdkRecords(v),
                CacheQuery::YgdkRecords {
                    classify_id,
                    page,
                    size,
                },
            ) => v.classify_id == *classify_id && v.page == *page && v.size == *size,
            (Self::LibBookAreaDetail(v), CacheQuery::LibBookAreaDetail { area_id }) => {
                &v.id == area_id
            }
            (Self::LibBookBookings(v), CacheQuery::LibBookBookings { page, limit }) => {
                v.page == *page && v.limit == *limit
            }
            (Self::CgyyDay(v), CacheQuery::CgyyDay { site_id, date }) => {
                v.venue_site_id == *site_id && v.reservation_date == *date
            }
            (Self::CgyyOrders(v), CacheQuery::CgyyOrders { page, size }) => {
                v.number == *page && v.size == *size
            }
            (Self::CgyyDetail(v), CacheQuery::CgyyDetail { order_id }) => v.id == *order_id,
            (Self::BykcDetail(v), CacheQuery::BykcDetail { course_id }) => v.id == *course_id,
            (Self::BykcChosen(v), CacheQuery::BykcChosen) => {
                !v.semester_start.trim().is_empty() && !v.semester_end.trim().is_empty()
            }
            (Self::EvaluationCurrent(_), CacheQuery::EvaluationCurrent)
            | (Self::LibBookLibraries(_), CacheQuery::LibBookLibraries { .. })
            | (Self::LibBookAreas(_), CacheQuery::LibBookAreas { .. })
            | (Self::LibBookSeats(_), CacheQuery::LibBookSeats { .. })
            | (Self::CgyySites(_), CacheQuery::CgyySites)
            | (Self::CgyyPurposes(_), CacheQuery::CgyyPurposes)
            | (Self::BykcProfile(_), CacheQuery::BykcProfile)
            | (Self::BykcStatistics(_), CacheQuery::BykcStatistics)
            | (Self::BykcCourses(_), CacheQuery::BykcCourses { .. })
            | (Self::SigninToday(_), CacheQuery::SigninToday { .. })
            | (Self::Terms(_), CacheQuery::ScheduleTerms | CacheQuery::ExamTerms)
            | (Self::Weeks(_), CacheQuery::ScheduleWeeks { .. })
            | (Self::Exams(_), CacheQuery::Exams { .. })
            | (Self::Today(_), CacheQuery::ScheduleToday { .. })
            | (Self::Week(_), CacheQuery::ScheduleWeek { .. })
            | (Self::JudgeCourses(_), CacheQuery::JudgeCourses)
            | (Self::JudgeSummaries(_), CacheQuery::JudgeSummaries { .. }) => true,
            (Self::SpocDetail(data), CacheQuery::SpocDetail { assignment_id }) => {
                &data.assignment_id == assignment_id
            }
            (Self::Classrooms(data), CacheQuery::Classrooms { .. }) => data.code == 0,
            (Self::JudgeCourseReview(review), CacheQuery::JudgeCourseReview { course_id }) => {
                review
                    .summaries
                    .iter()
                    .all(|item| &item.course_id == course_id)
            }
            (Self::JudgeAssignments(items), CacheQuery::JudgeAssignments { course_id }) => {
                items.iter().all(|v| &v.course_id == course_id)
            }
            (
                Self::JudgeDetail(item),
                CacheQuery::JudgeDetail {
                    course_id,
                    assignment_id,
                },
            ) => &item.course_id == course_id && &item.assignment_id == assignment_id,
            _ => false,
        }
    }
}

/// 本次尝试时间与数据原始来源时间分别保存，复用缓存不伪装网络新鲜度。
#[derive(Clone, Copy)]
pub struct CacheObservation {
    pub source_at: i64,
    pub attempted_at: i64,
}

/// 历史低频判断与对应索引修订绑定，不是永久课程黑名单。
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub struct JudgeCourseReview {
    pub index_revision: i64,
    pub index_checked_at: i64,
    pub next_index_check_at: i64,
    pub all_items_historical: bool,
    /// 紧凑课程摘要只用于排序和复查依据，不替代逐项详情的新鲜度判断。
    #[serde(default)]
    pub summaries: Vec<JudgeAssignmentSummary>,
}

fn valid_observation_week(raw: &str) -> bool {
    use chrono::Datelike;
    chrono::NaiveDate::parse_from_str(raw, "%Y-%m-%d").is_ok_and(|day| {
        day.format("%Y-%m-%d").to_string() == raw && day.weekday() == chrono::Weekday::Mon
    })
}
