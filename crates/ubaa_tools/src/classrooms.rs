//! 以宿主指定的校区和北京时间查询空教室，只累计窗口内的空闲课时。
mod sections;
pub use sections::{free_runs, free_sections};

use chrono::{Datelike, Days, Timelike};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use ubaa_core::facade::{AgendaTime, ClassroomQuery, UbaaClient};

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub enum Campus {
    #[serde(rename = "学院路")]
    Xueyuanlu = 1,
    #[serde(rename = "沙河")]
    Shahe = 2,
    #[serde(rename = "杭州")]
    Hangzhou = 3,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum Day {
    /// 北京日期 YYYY-MM-DD。
    Date(#[schemars(with = "String")] chrono::NaiveDate),
    /// 下个自然周的星期几，周一为 1，周日为 7。
    NextWeek(#[schemars(range(min = 1, max = 7))] u8),
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct StudyRequest {
    pub day: Day,
    /// 北京时间，距零点的分钟数。
    #[schemars(range(max = 1439))]
    pub start_minute: u16,
    /// 同日结束时间，距零点的分钟数，不含该时刻。
    #[schemars(range(max = 1440))]
    pub end_minute: u16,
    /// 要求连续自习的分钟数。两小时填 120，两节课只计 90 分钟，不计课间。
    #[schemars(range(min = 1, max = 1440))]
    pub min_minutes: u16,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(tag = "kind", rename_all = "snake_case")]
pub enum Answer {
    NeedCampus,
    Rooms {
        date: String,
        campus: Campus,
        min_minutes: u16,
        continuity: Continuity,
        rooms: Vec<Room>,
        /// 存在缺失或无法按校历解释的记录，未推算其可用时间。
        partial: bool,
        /// 仅列出前五间匹配教室。
        more: bool,
    },
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub enum Continuity {
    #[serde(rename = "单节内满足时长")]
    WithinSection,
    #[serde(rename = "仅供候选：相邻节次列为空闲，课间是否开放未知，无法保证连续时长")]
    BreaksUnknown,
    #[serde(rename = "已知节次中未找到匹配，不能断言没有空教室")]
    NoMatch,
}

#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct Room {
    pub building: String,
    pub name: String,
    pub sections: Vec<Section>,
}
#[derive(Clone, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
pub struct Section {
    pub number: u8,
    /// 校历作息与请求窗口交集的北京时间 HH:MM。
    pub start: String,
    pub end: String,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum QueryError {
    InvalidRequest,
    Unavailable,
    Cancelled,
}
impl std::fmt::Display for QueryError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        f.write_str(match self {
            Self::InvalidRequest => "请核对自习日期、时段和所需时长",
            Self::Unavailable => "无法取得可用的空教室数据",
            Self::Cancelled => "查询已撤销",
        })
    }
}
impl std::error::Error for QueryError {}

/// 已确定校区、北京日期和剩余窗口。读取和筛选使用同一次解析的结果。
pub struct ResolvedQuery {
    campus: Campus,
    date: String,
    request: StudyRequest,
}

impl ResolvedQuery {
    #[must_use]
    pub fn date(&self) -> &str {
        &self.date
    }

    /// 对同一校区、日期的 Core 响应做纯本地节次筛选。
    /// # Errors
    /// 学校未返回成功结果时不能判断教室是否空闲。
    pub fn filter(self, response: ClassroomQuery) -> Result<Answer, QueryError> {
        if response.code != 0 {
            return Err(QueryError::Unavailable);
        }
        Ok(sections::filter(
            response,
            self.request,
            self.campus,
            self.date,
        ))
    }
}

impl StudyRequest {
    /// 按校园时间解析相对日期，今天只考虑尚未过去的整分钟。
    /// # Errors
    /// 日期、剩余时间窗口或所需时长无效时拒绝查询。
    pub fn resolve(mut self, campus: Campus, now: AgendaTime) -> Result<ResolvedQuery, QueryError> {
        let local = now.datetime.with_timezone(&chrono_tz::Asia::Shanghai);
        let today = local.date_naive();
        let date = match self.day {
            Day::Date(date) => date,
            Day::NextWeek(day @ 1..=7) => {
                let offset = 7 + u32::from(day) - today.weekday().number_from_monday();
                today
                    .checked_add_days(Days::new(offset.into()))
                    .ok_or(QueryError::InvalidRequest)?
            }
            Day::NextWeek(_) => return Err(QueryError::InvalidRequest),
        };
        if date == today {
            let minute = local.num_seconds_from_midnight().div_ceil(60);
            self.start_minute = self
                .start_minute
                .max(u16::try_from(minute).map_err(|_| QueryError::InvalidRequest)?);
        }
        if date < today
            || date.year() > 9999
            || self.end_minute > 1440
            || self.min_minutes == 0
            || self.end_minute.saturating_sub(self.start_minute) < self.min_minutes
        {
            return Err(QueryError::InvalidRequest);
        }
        Ok(ResolvedQuery {
            campus,
            date: date.to_string(),
            request: self,
        })
    }
}

/// 使用已绑定的学校客户端查询一天的空教室。校区由宿主授权，不接受额外选择条件。
/// # Errors
/// 账号失效、时间无效或查询失败时不返回教室数据。
pub async fn search(
    client: &UbaaClient,
    campus: Campus,
    now: AgendaTime,
    request: StudyRequest,
) -> Result<Answer, QueryError> {
    let account = client.shared_account_guard().ok_or(QueryError::Cancelled)?;
    account.check().map_err(|_| QueryError::Cancelled)?;
    let query = request.resolve(campus, now)?;
    let result = client.classroom_search(campus as i32, query.date()).await;
    account.check().map_err(|_| QueryError::Cancelled)?;
    result
        .map_err(|failure| {
            let error = failure.error;
            if error.is_client_closed()
                || error.is_shared_account_conflict()
                || error.is_session_conflict()
            {
                QueryError::Cancelled
            } else {
                QueryError::Unavailable
            }
        })
        .and_then(|response| query.filter(response.data))
}
