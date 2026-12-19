//! 按任务读取宿主提供的本机日程和学校缓存，同一份 Core 结果可投影多种校园信息。
mod coverage;
mod entries;
mod intervals;

pub use coverage::week_for_day;
pub use intervals::{BusyPeriods, busy, free_intervals, overlaps};
use intervals::{Span, midnight};

use chrono::NaiveDate;
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use ubaa_core::facade::{
    AccountScope, AgendaQuery, AgendaQueryResult, AgendaStore, CacheError, CacheResult,
    OfflineCache, Week,
};

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct CampusQuery {
    /// 北京时间起日，YYYY-MM-DD，包含当天。
    #[serde(deserialize_with = "date")]
    #[schemars(with = "String", regex(pattern = r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))]
    pub from: NaiveDate,
    /// 北京时间止日，YYYY-MM-DD，不含当天。最多查询 31 天。
    #[serde(deserialize_with = "date")]
    #[schemars(with = "String", regex(pattern = r"^[0-9]{4}-[0-9]{2}-[0-9]{2}$"))]
    pub to: NaiveDate,
    pub task: CampusTask,
    /// 仅在用户询问具体课程、考试或作业名称时启用。个人日程标题只显示在本机。
    #[serde(default)]
    pub include_titles: bool,
    /// 仅在回答需要教室或考场时启用。
    #[serde(default)]
    pub include_locations: bool,
}

/// 反序列化固定格式的校园日期。
/// # Errors
/// 日期不存在或格式不是 YYYY-MM-DD。
pub fn date<'de, D: serde::Deserializer<'de>>(input: D) -> Result<NaiveDate, D::Error> {
    let raw = String::deserialize(input)?;
    raw.parse::<NaiveDate>()
        .ok()
        .filter(|day| raw.len() == 10 && day.to_string() == raw)
        .ok_or_else(|| serde::de::Error::custom("日期应为 YYYY-MM-DD"))
}

// Serde 的内部标签单元变体默认忽略额外字段。无参数任务也必须拒绝额外选择条件。
fn no_parameters<'de, D: serde::Deserializer<'de>>(input: D) -> Result<(), D::Error> {
    #[derive(Deserialize)]
    #[serde(deny_unknown_fields)]
    struct Empty {}
    Empty::deserialize(input).map(|_| ())
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case", deny_unknown_fields)]
pub enum CampusTask {
    #[serde(deserialize_with = "no_parameters")]
    Schedule,
    #[serde(deserialize_with = "no_parameters")]
    Exams,
    #[serde(deserialize_with = "no_parameters")]
    Assignments,
    #[serde(deserialize_with = "no_parameters")]
    Personal,
    #[serde(deserialize_with = "no_parameters")]
    Conflicts,
    /// 在每日窗口内找连续可用时间。起止为距零点的分钟数，结束小于开始表示跨夜。
    Study {
        #[schemars(range(max = 1439))]
        start_minute: u16,
        #[schemars(range(max = 1440))]
        end_minute: u16,
        #[schemars(range(min = 1))]
        min_minutes: u16,
    },
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum QueryError {
    InvalidRange,
    InvalidWindow,
    ScopeMismatch,
    InvalidTtl,
}

impl CampusQuery {
    /// 只读取任务需要的来源。缓存由宿主按当前账号打开，缺缓存时保留个人日程。
    /// # Errors
    /// 查询范围不符、账号不一致或 Core 无法读取时返回本机缓存错误。
    pub fn read(
        &self,
        scope: &AgendaQuery,
        agenda: &AgendaStore,
        cache: Option<&OfflineCache>,
        account: AccountScope,
    ) -> CacheResult<AgendaQueryResult> {
        self.validate_scope(scope)
            .map_err(|_| CacheError::InvalidInput)?;
        let Some(cache) = cache else {
            return agenda.query_local_agenda(scope);
        };
        if !cache.matches_agenda_account(agenda) {
            return Err(CacheError::Inactive);
        }
        let features: Vec<_> = self
            .task
            .sources(account)
            .iter()
            .filter_map(|s| s.feature())
            .collect();
        if features.is_empty() {
            agenda.query_local_agenda(scope)
        } else {
            cache.query_agenda_sources(agenda, scope, &features)
        }
    }

    fn validate_scope(&self, scope: &AgendaQuery) -> Result<(), QueryError> {
        self.validate()?;
        if self.from != scope.from || self.to != scope.to {
            return Err(QueryError::ScopeMismatch);
        }
        Ok(())
    }

    /// 在宿主读取 Core 前校验请求。
    ///
    /// # Errors
    /// 日期区间为空、超过 31 天或学习窗口无效。
    pub fn validate(&self) -> Result<(), QueryError> {
        if !(1..=31).contains(&(self.to - self.from).num_days()) {
            return Err(QueryError::InvalidRange);
        }
        if let CampusTask::Study {
            start_minute,
            end_minute,
            min_minutes,
        } = self.task
            && (start_minute >= 1440
                || end_minute > 1440
                || start_minute == end_minute
                || min_minutes == 0)
        {
            return Err(QueryError::InvalidWindow);
        }
        Ok(())
    }
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Source {
    Schedule,
    Exam,
    Spoc,
    Judge,
    Personal,
    Cgyy,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Coverage {
    Complete,
    Partial,
    Missing,
    Stale,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct SourceStatus {
    pub source: Source,
    pub state: Coverage,
}

/// 工具只向模型返回 `model`。`ui` 由宿主用来解析本次结果的临时编号。
#[derive(Clone, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct CampusResult {
    pub model: ModelResult,
    pub ui: Vec<UiItem>,
    /// 交集可能恰好覆盖整段预约。精确时段与参与项编号只供本机冲突卡使用。
    pub conflicts: Vec<Conflict>,
}

#[derive(Clone, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct UiItem {
    pub id: String,
    pub source: Source,
    pub title: String,
    /// 仅取课程或考试投影的地点，不从副标题提取教师或座位信息。
    pub location: Option<String>,
    pub timing: When,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct ModelResult {
    /// 完整性只针对列出的来源。非完整结果只说明已知事项，不证明其他时间空闲。
    pub sources: Vec<SourceStatus>,
    pub answer: Answer,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Answer {
    /// 相关数据不完整，无法得出结论。
    Unknown,
    Items {
        items: Vec<Item>,
    },
    Conflicts {
        count: usize,
    },
    Study {
        slots: Vec<Interval>,
    },
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct Item {
    pub id: String,
    pub source: Source,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    pub location: Option<String>,
    pub timing: When,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum When {
    Period {
        start: String,
        end: String,
    },
    /// 只知道其中一个端点，不能据此计算占用时长。
    PartialPeriod {
        start: Option<String>,
        end: Option<String>,
    },
    Deadline {
        due: String,
    },
    AllDay {
        from: String,
        to: String,
    },
    /// 只知道所在日期，没有可用的完整时段。
    DateOnly {
        date: String,
    },
}

/// 北京时间 RFC 3339，含开始，不含结束。
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct Interval {
    pub start: String,
    pub end: String,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct Conflict {
    pub interval: Interval,
    pub ids: Vec<String>,
}

/// 宿主按来源给出的缓存有效期，单位为秒。个人日程直接读取本机，不使用有效期。
#[derive(Clone, Copy, Debug)]
pub struct CampusTtl {
    /// 周课表和北京研讨室预约共用的占用数据有效期。
    pub schedule: i64,
    pub exam: i64,
    pub spoc: i64,
    pub judge: i64,
}

impl CampusTtl {
    #[must_use]
    pub fn valid(self) -> bool {
        [self.schedule, self.exam, self.spoc, self.judge]
            .into_iter()
            .all(|ttl| ttl >= 0)
    }
}

// 原生宿主采用统一有效期时可直接传入秒数。
impl From<i64> for CampusTtl {
    fn from(seconds: i64) -> Self {
        Self {
            schedule: seconds,
            exam: seconds,
            spoc: seconds,
            judge: seconds,
        }
    }
}

/// `scope` 是宿主已核准的 Core 查询，`agenda` 必须是该查询的成功结果。
/// `weeks` 为同一学期的教学周日期，缺少覆盖时不能据此推断无课。
///
/// # Errors
/// 时间范围、学习窗口或新鲜度时限无效，或请求与宿主核准的日期不符。
pub fn query(
    request: &CampusQuery,
    scope: &AgendaQuery,
    agenda: &AgendaQueryResult,
    weeks: &[Week],
    ttl_seconds: impl Into<CampusTtl>,
    account: AccountScope,
) -> Result<CampusResult, QueryError> {
    query_items(
        request,
        scope,
        agenda,
        weeks,
        ttl_seconds.into(),
        account,
        |_| {},
    )
}

#[doc = "按结果顺序向已授权的本机宿主提供事项原文。\n# Errors\n时间范围或来源不符时返回查询错误。"]
pub fn query_items(
    request: &CampusQuery,
    scope: &AgendaQuery,
    agenda: &AgendaQueryResult,
    weeks: &[Week],
    ttl_seconds: CampusTtl,
    account: AccountScope,
    mut visit: impl FnMut(&ubaa_core::facade::AgendaEntry),
) -> Result<CampusResult, QueryError> {
    let Prepared {
        rows,
        sources,
        bounds,
    } = prepare(request, scope, agenda, weeks, ttl_seconds, account)?;
    let complete = sources.iter().all(|s| s.state == Coverage::Complete);
    let mut ui = Vec::new();
    let mut conflicts = Vec::new();
    let answer = match request.task {
        CampusTask::Study {
            start_minute,
            end_minute,
            min_minutes,
        } => {
            if complete {
                Answer::Study {
                    slots: intervals::study(
                        &rows,
                        bounds,
                        scope.now.datetime,
                        start_minute,
                        end_minute,
                        min_minutes,
                    )?,
                }
            } else {
                Answer::Unknown
            }
        }
        CampusTask::Conflicts => {
            (conflicts, ui) = intervals::conflicts(&rows);
            if conflicts.is_empty() && !complete {
                Answer::Unknown
            } else {
                Answer::Conflicts {
                    count: conflicts.len(),
                }
            }
        }
        CampusTask::Schedule
        | CampusTask::Exams
        | CampusTask::Personal
        | CampusTask::Assignments => {
            if rows.is_empty() && !complete {
                Answer::Unknown
            } else {
                let mut items = Vec::new();
                for (index, row) in rows.iter().enumerate() {
                    visit(row.entry);
                    items.push(row.item(index, request));
                    ui.push(row.ui(index));
                }
                Answer::Items { items }
            }
        }
    };
    Ok(CampusResult {
        model: ModelResult { sources, answer },
        conflicts,
        ui,
    })
}

struct Prepared<'a> {
    rows: Vec<entries::Row<'a>>,
    sources: Vec<SourceStatus>,
    bounds: Span,
}

fn prepare<'a>(
    request: &CampusQuery,
    scope: &AgendaQuery,
    agenda: &'a AgendaQueryResult,
    weeks: &[Week],
    ttl_seconds: CampusTtl,
    account: AccountScope,
) -> Result<Prepared<'a>, QueryError> {
    request.validate_scope(scope)?;
    if !ttl_seconds.valid() {
        return Err(QueryError::InvalidTtl);
    }
    let bounds = Span::new(midnight(scope.from)?, midnight(scope.to)?);
    let mut sources = coverage::sources(
        request.task.sources(account),
        scope,
        agenda,
        weeks,
        ttl_seconds,
    );
    let rows = entries::collect(&agenda.entries, request.task, bounds, &mut sources)?;
    Ok(Prepared {
        rows,
        sources,
        bounds,
    })
}
