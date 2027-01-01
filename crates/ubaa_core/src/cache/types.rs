//! 缓存持久合同只包含可再次阅读的数据，不包含写入资格。
use super::{
    CachedBykcChosen, CachedCampusMetrics, CachedCgyyOrder, CachedCgyyOrdersPage,
    CachedDisplayProfile, CachedDormitoryMeters, CachedEvaluationCourses, CachedMaskedProfile,
    CachedSemesterSchedule, CachedSigninClass, CachedYgdkOverview,
};
use crate::domain::{
    ConnectionMode, ExamArrangement, GradeData, GradeOverview, JudgeAssignmentDetail,
    JudgeAssignmentSummary, NetworkUsage, PortalProfile, SpocAssignmentDetail, SpocAssignments,
    Term, TodayClass, Week, WeeklySchedule,
};
use serde::{Deserialize, Serialize};

/// 独立于 Session 和 Bridge 的业务缓存版本。
pub const CACHE_SCHEMA_VERSION: u32 = 10;

/// 精确业务查询；日期使用既有校园日期，不在读取时替换成今天。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
#[derive(Clone, Debug, Deserialize, Eq, PartialEq, Serialize)]
pub enum CacheQuery {
    ImportedSchedules,
    MaskedProfile,
    DisplayProfile,
    /// 当前评教任务固定第1页/每页10；不代表历史或全部学期。
    EvaluationCurrent,
    ScheduleToday {
        date: String,
    },
    ScheduleWeek {
        term: String,
        week: i32,
    },
    CgyyOrders {
        page: i32,
        size: i32,
    },
    HangzhouCgyyOrders,
    LibBookBookings {
        page: i32,
        limit: i32,
    },
    LibraryLoans,
    CgyyDetail {
        order_id: i32,
    },
    BykcChosen,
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
    SigninToday {
        date: String,
    },
    SpocSelection,
    SpocTerm {
        term: String,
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
    MailFolders,
    MailInboxSnapshot,
    CampusMetrics,
    /// 网费系统的产品流量表。
    NetworkUsage,
    FinanceIncomes,
    FinancePrivateReimbursements,
    /// 当前宿舍位置对应的唯一电表绑定（仅定位元信息，不含余额）。
    DormitoryMeters,
}

/// 一个账号库内的精确查询及最近成功来源；路线不参与业务缓存键。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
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
    EvaluationCurrent(CachedEvaluationCourses),
    CgyyOrders(CachedCgyyOrdersPage),
    HangzhouCgyyOrders(Vec<super::CachedCgyyOrder>),
    LibraryLoans(crate::domain::LibraryLoans),
    LibBookBookings(crate::domain::LibBookBookingsPage),
    CgyyDetail(CachedCgyyOrder),
    BykcChosen(CachedBykcChosen),
    Today(Vec<TodayClass>),
    SigninToday(Vec<CachedSigninClass>),
    SpocAssignments(SpocAssignments),
    SpocSelection {
        term: String,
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
    JudgeSummaries(Vec<JudgeAssignmentSummary>),
    JudgeDetail(Box<JudgeAssignmentDetail>),
    CampusProfile(PortalProfile),
    MailFolders(Vec<crate::domain::mail::MailFolder>),
    MailInboxSnapshot(crate::domain::mail::MailInboxSnapshot),
    CampusMetrics(CachedCampusMetrics),
    NetworkUsage(NetworkUsage),
    FinanceIncomes(crate::domain::FinanceIncomes),
    FinancePrivateReimbursements(crate::domain::FinancePrivateReimbursements),
    DormitoryMeters(CachedDormitoryMeters),
}

/// 部分结果不能宣称本次完整，也不能清空旧的完整集合。
#[cfg_attr(feature = "json-schema", derive(schemars::JsonSchema))]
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

/// 无锁读取代次栅栏：读取启动时捕获 `meta` 的身份与写单调序。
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

impl CacheQuery {
    pub(crate) const fn tag(&self) -> &'static str {
        match self {
            Self::ImportedSchedules => "ImportedSchedules",
            Self::MaskedProfile => "MaskedProfile",
            Self::DisplayProfile => "DisplayProfile",
            Self::EvaluationCurrent => "EvaluationCurrent",
            Self::ScheduleToday { .. } => "ScheduleToday",
            Self::ScheduleWeek { .. } => "ScheduleWeek",
            Self::CgyyOrders { .. } => "CgyyOrders",
            Self::HangzhouCgyyOrders => "HangzhouCgyyOrders",
            Self::LibBookBookings { .. } => "LibBookBookings",
            Self::LibraryLoans => "LibraryLoans",
            Self::CgyyDetail { .. } => "CgyyDetail",
            Self::BykcChosen => "BykcChosen",
            Self::ScheduleTerms => "ScheduleTerms",
            Self::ExamTerms => "ExamTerms",
            Self::ScheduleWeeks { .. } => "ScheduleWeeks",
            Self::Exams { .. } => "Exams",
            Self::Grades { .. } => "Grades",
            Self::GradesOverview => "GradesOverview",
            Self::SigninToday { .. } => "SigninToday",
            Self::SpocSelection => "SpocSelection",
            Self::SpocTerm { .. } => "SpocTerm",
            Self::SpocDetail { .. } => "SpocDetail",
            Self::YgdkOverviewSelection { .. } => "YgdkOverviewSelection",
            Self::YgdkOverviewPeriod { .. } => "YgdkOverviewPeriod",
            Self::JudgeSummaries { .. } => "JudgeSummaries",
            Self::JudgeDetail { .. } => "JudgeDetail",
            Self::CampusProfile => "CampusProfile",
            Self::MailFolders => "MailFolders",
            Self::MailInboxSnapshot => "MailInboxSnapshot",
            Self::CampusMetrics => "CampusMetrics",
            Self::NetworkUsage => "NetworkUsage",
            Self::FinanceIncomes => "FinanceIncomes",
            Self::FinancePrivateReimbursements => "FinancePrivateReimbursements",
            Self::DormitoryMeters => "DormitoryMeters",
        }
    }

    #[must_use]
    pub(crate) fn watermark_tags(&self) -> Vec<String> {
        match self {
            Self::BykcChosen => vec!["__bykc:lists".into()],
            Self::CgyyOrders { .. } => vec!["__cgyy:orders".into()],
            Self::CgyyDetail { order_id } => {
                vec![
                    "__cgyy:details_all".into(),
                    format!("__cgyy:order:{order_id}"),
                ]
            }
            Self::YgdkOverviewSelection { .. } | Self::YgdkOverviewPeriod { .. } => {
                vec!["__ygdk:overview".into()]
            }
            Self::SpocSelection | Self::SpocTerm { .. } => {
                vec!["__spoc:lists".into()]
            }
            Self::SpocDetail { assignment_id } => vec![format!("__spoc:detail:{assignment_id}")],
            Self::MailFolders => vec!["__mail:all".into(), "__mail:folders".into()],
            Self::MailInboxSnapshot => vec!["__mail:all".into(), "__mail:folder:INBOX".into()],
            Self::HangzhouCgyyOrders => vec!["__hangzhou:orders".into()],
            Self::LibBookBookings { .. } => vec!["__libbook:bookings".into()],
            Self::LibraryLoans | Self::CampusMetrics => vec!["__library:loans".into()],
            Self::SigninToday { .. }
            | Self::EvaluationCurrent
            | Self::ImportedSchedules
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
            | Self::JudgeSummaries { .. }
            | Self::JudgeDetail { .. }
            | Self::CampusProfile
            | Self::NetworkUsage
            | Self::FinanceIncomes
            | Self::FinancePrivateReimbursements
            | Self::DormitoryMeters => Vec::new(),
        }
    }
}

impl CacheScope {
    pub(crate) fn validate(&self) -> CacheResult<()> {
        let id = |s: &str| !s.trim().is_empty() && s.len() <= 1024;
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
            CacheQuery::LibBookBookings { page, limit } => *page > 0 && *limit > 0,
            CacheQuery::CgyyOrders { page, size } => *page >= 0 && *size > 0,
            CacheQuery::CgyyDetail { order_id } => *order_id > 0,
            CacheQuery::SigninToday { date } => chrono::NaiveDate::parse_from_str(date, "%Y%m%d")
                .is_ok_and(|value| value.format("%Y%m%d").to_string() == *date),
            CacheQuery::SpocDetail { assignment_id } => id(assignment_id),
            CacheQuery::ScheduleToday { date } => {
                chrono::NaiveDate::parse_from_str(date, "%Y-%m-%d")
                    .is_ok_and(|value| value.format("%Y-%m-%d").to_string() == *date)
            }
            CacheQuery::SpocTerm { term }
            | CacheQuery::ScheduleWeeks { term }
            | CacheQuery::Exams { term } => id(term),
            CacheQuery::Grades { term } => id(term) && super::valid_grade_baseline_term(term),
            CacheQuery::ScheduleWeek { term, week } => id(term) && *week > 0,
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
            _ => return None,
        })
    }
    fn campus_matches(&self, query: &CacheQuery) -> Option<bool> {
        Some(match (self, query) {
            (Self::CampusProfile(v), CacheQuery::CampusProfile) => {
                !v.identity.trim().is_empty() && !v.department.trim().is_empty()
            }
            (Self::MailFolders(folders), CacheQuery::MailFolders) => {
                folders.iter().all(|f| !f.name.is_empty())
            }
            (Self::MailInboxSnapshot(page), CacheQuery::MailInboxSnapshot) => {
                page.folder.eq_ignore_ascii_case("INBOX")
                    && page.uid_validity > 0
                    && page.items.iter().all(|m| {
                        m.target.uid_validity == page.uid_validity
                            && m.target.folder == page.folder
                            && m.target.uid > 0
                    })
            }
            (Self::CampusMetrics(v), CacheQuery::CampusMetrics) => v.valid(),
            (Self::FinanceIncomes(v), CacheQuery::FinanceIncomes) => {
                v.entries.len() == v.total as usize
            }
            (Self::FinancePrivateReimbursements(v), CacheQuery::FinancePrivateReimbursements) => {
                v.entries.len() == v.total as usize
            }
            (Self::NetworkUsage(v), CacheQuery::NetworkUsage) => {
                v.products.iter().all(|p| !p.product_name.trim().is_empty())
            }
            (Self::DormitoryMeters(v), CacheQuery::DormitoryMeters) => v.valid(),
            _ => return None,
        })
    }
    fn grades_matches(&self, query: &CacheQuery) -> Option<bool> {
        Some(match (self, query) {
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

            (Self::MaskedProfile(value), CacheQuery::MaskedProfile) => value.valid(),
            (Self::DisplayProfile(value), CacheQuery::DisplayProfile) => value.valid(),
            (Self::CgyyOrders(v), CacheQuery::CgyyOrders { page, size }) => {
                v.number == *page && v.size == *size
            }
            (Self::HangzhouCgyyOrders(items), CacheQuery::HangzhouCgyyOrders) => {
                items.iter().all(|o| o.id > 0)
            }
            (Self::LibraryLoans(data), CacheQuery::LibraryLoans) => {
                data.entries.len() == data.total as usize
            }
            (Self::LibBookBookings(v), CacheQuery::LibBookBookings { page, limit }) => {
                v.page == *page
                    && v.limit == *limit
                    && v.bookings.iter().all(|b| {
                        b.cancel_target.is_none()
                            && b.cancel_eligibility == crate::domain::ActionEligibility::Unknown
                    })
            }
            (Self::CgyyDetail(v), CacheQuery::CgyyDetail { order_id }) => v.id == *order_id,
            (Self::BykcChosen(v), CacheQuery::BykcChosen) => {
                !v.semester_start.trim().is_empty() && !v.semester_end.trim().is_empty()
            }
            (Self::EvaluationCurrent(_), CacheQuery::EvaluationCurrent)
            | (Self::SigninToday(_), CacheQuery::SigninToday { .. })
            | (Self::Terms(_), CacheQuery::ScheduleTerms | CacheQuery::ExamTerms)
            | (Self::Weeks(_), CacheQuery::ScheduleWeeks { .. })
            | (Self::Exams(_), CacheQuery::Exams { .. })
            | (Self::Today(_), CacheQuery::ScheduleToday { .. })
            | (Self::Week(_), CacheQuery::ScheduleWeek { .. })
            | (Self::JudgeSummaries(_), CacheQuery::JudgeSummaries { .. }) => true,
            (Self::SpocDetail(data), CacheQuery::SpocDetail { assignment_id }) => {
                &data.assignment_id == assignment_id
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

fn valid_observation_week(raw: &str) -> bool {
    use chrono::Datelike;
    chrono::NaiveDate::parse_from_str(raw, "%Y-%m-%d").is_ok_and(|day| {
        day.format("%Y-%m-%d").to_string() == raw && day.weekday() == chrono::Weekday::Mon
    })
}
