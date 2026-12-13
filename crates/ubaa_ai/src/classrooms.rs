//! 空教室搜索。校区由宿主根据用户明确选择绑定，不使用模型猜测的校区编号。
mod sections;

use chrono::{Datelike, Days, Timelike};
use futures_util::{
    FutureExt,
    future::{AbortHandle, Abortable, Either, Shared, select},
};
use rig_core::{
    completion::ToolAnnotations,
    tool::{Tool, ToolContext, ToolExecutionError},
};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use std::future::{Pending, pending};
use std::sync::Arc;
use ubaa_core::facade::{
    AgendaTime, SharedAccountGuard, UbaaClient, UbaaError, with_operation_control,
};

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

impl StudyRequest {
    fn resolve(&mut self, now: AgendaTime) -> Result<String, QueryError> {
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
        Ok(date.to_string())
    }
}

/// 仅供本轮注册。克隆共享同一撤销信号，不关闭宿主的学校客户端。
#[derive(Clone)]
pub struct ClassroomTool {
    client: Arc<UbaaClient>,
    account: SharedAccountGuard,
    campus: Option<Campus>,
    now: AgendaTime,
    card: Option<Arc<dyn Fn(Answer) -> bool + Send + Sync>>,
    stop: AbortHandle,
    cancelled: Shared<Abortable<Pending<()>>>,
}
impl ClassroomTool {
    /// 校区只接受本轮明确选择或宿主已有的合法选择。无选择传 `None`。
    ///
    /// # Errors
    /// 客户端尚未绑定共享账号时拒绝注册。
    pub fn new(
        client: Arc<UbaaClient>,
        campus: Option<Campus>,
        now: AgendaTime,
    ) -> Result<Self, QueryError> {
        let account = client.shared_account_guard().ok_or(QueryError::Cancelled)?;
        let (stop, registration) = AbortHandle::new_pair();
        Ok(Self {
            client,
            account,
            campus,
            now,
            card: None,
            stop,
            cancelled: Abortable::new(pending(), registration).shared(),
        })
    }
    /// 在本轮账号仍有效时同步投递精简的空教室卡片。接收方关闭即停止本轮。
    #[must_use]
    pub fn with_card(mut self, receive: impl Fn(Answer) -> bool + Send + Sync + 'static) -> Self {
        self.card = Some(Arc::new(receive));
        self
    }

    /// 立即停止等待，并阻止本轮后续读取。
    pub fn cancel(&self) {
        self.stop.abort();
    }

    pub(super) fn is_cancelled(&self) -> bool {
        self.stop.is_aborted()
    }

    pub(super) fn check(&self) -> Result<(), QueryError> {
        if self.is_cancelled() {
            return Err(QueryError::Cancelled);
        }
        self.account.check().map_err(|_| QueryError::Cancelled)
    }

    /// 仅向 Core 查询一个校区的一天，按节次在本地筛选。
    ///
    /// # Errors
    /// 日期或时段无效、账号失效、操作已取消或 Core 未提供成功结果。
    pub async fn search(&self, mut request: StudyRequest) -> Result<Answer, QueryError> {
        self.check()?;
        let Some(campus) = self.campus else {
            return Ok(Answer::NeedCampus);
        };
        let date = request.resolve(self.now)?;
        let stop = self.stop.clone();
        let read = with_operation_control(
            move || {
                if stop.is_aborted() {
                    Err(UbaaError::invalid_input("查询已撤销"))
                } else {
                    Ok(())
                }
            },
            self.client.classroom_search(campus as i32, &date),
        );
        let Either::Right((result, _)) = select(self.cancelled.clone(), std::pin::pin!(read)).await
        else {
            return Err(QueryError::Cancelled);
        };
        let answer = result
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
            .and_then(|response| {
                if response.data.code != 0 {
                    return Err(QueryError::Unavailable);
                }
                Ok(sections::filter(response.data, request, campus, date))
            });
        self.check()?;
        answer
    }
}
impl Tool for ClassroomTool {
    const NAME: &'static str = "find_study_classrooms";
    type Args = StudyRequest;
    type Output = Answer;
    type Error = QueryError;
    fn parameters(&self) -> serde_json::Value {
        schemars::schema_for!(StudyRequest).to_value()
    }
    fn annotations(&self) -> ToolAnnotations {
        ToolAnnotations::default().with_read_only(true)
    }
    fn description(&self) -> String {
        let scope = match self.campus {
            None => "未选校区，请先询问用户选择学院路、沙河或杭州",
            Some(Campus::Xueyuanlu) => "已选学院路",
            Some(Campus::Shahe) => "已选沙河",
            Some(Campus::Hangzhou) => "已选杭州",
        };
        format!(
            "按北京时间查指定日期自习空教室。{scope}。校区不符时请用户切换。\
             下周三用 next_week=3，下午可按第6至10节（840至1095分钟）查询。\
             仅引用返回的节次，课间开放未知，不可把候选说成连续可用。\
             partial 表示部分记录缺失或无法按校历解释，more 表示还有匹配教室。"
        )
    }
    fn map_error(&self, error: QueryError) -> ToolExecutionError {
        match error {
            QueryError::Cancelled => ToolExecutionError::cancelled(error.to_string()),
            QueryError::InvalidRequest => ToolExecutionError::invalid_args(error.to_string()),
            QueryError::Unavailable => ToolExecutionError::other(error.to_string()),
        }
    }
    async fn call(&self, _: &mut ToolContext, args: StudyRequest) -> Result<Answer, QueryError> {
        let answer = self.search(args).await?;
        if let Some(card) = &self.card {
            let delivered = self
                .account
                .with_current(|| !self.stop.is_aborted() && card(answer.clone()))
                .map_err(|_| QueryError::Cancelled)?;
            if !delivered {
                return Err(QueryError::Cancelled);
            }
            self.check()?;
        }
        Ok(answer)
    }
}
