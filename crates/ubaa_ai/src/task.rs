//! 校园助手的单次任务。宿主通过 `session::TaskSession` 步进，业务身份和提交参数留在本机。
pub mod calendar;
pub mod host;
pub mod local;
mod model;
pub mod policy;
pub mod session;
#[cfg(test)]
mod tests;
mod tools;

pub use model::ModelTask;
#[cfg(test)]
pub(crate) use model::mock;

use crate::AiError;
use chrono::{NaiveDate, NaiveDateTime};
use serde::{Deserialize, Serialize};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Limits {
    pub requests: usize,
    pub tools: usize,
}

#[derive(Clone, Copy, Debug, Default, PartialEq, Eq)]
pub struct TaskUsage {
    pub requests: usize,
    pub tools: usize,
    /// 任一轮未报告该项时不展示累计值。
    pub input_tokens: Option<u64>,
    pub output_tokens: Option<u64>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum TaskError {
    Model(AiError),
    Budget,
    InvalidCall,
    RepeatedCall,
    InvalidReply,
    Waiting,
    Finished,
}

impl From<AiError> for TaskError {
    fn from(error: AiError) -> Self {
        Self::Model(error)
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Decision {
    Local(local::Command),
    /// 同一批查询互不依赖，宿主按权限并行执行。
    Read(Vec<ReadRequest>),
    /// 仅通过工具参数和短引用校验。当前委托、资格和执行许可由本机策略判定。
    Propose {
        id: u32,
        proposal: Proposal,
    },
    /// 模型停止提议。宿主展示已查到的事实、本机选项和真实回执。
    Answer(Answer),
}

/// 仅表达模型停止的原因，不向宿主交付未经核实的自由文本或办理状态。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Answer {
    ReadOnly,
    NeedsChoice,
    Insufficient,
    Unverified,
}

/// 自动办理首轮声明。每种动作至多一项，只能收窄本机允许的范围。
#[derive(Clone, Copy, Debug, Default, PartialEq, Eq, Deserialize)]
#[serde(default, deny_unknown_fields)]
pub struct Declaration {
    pub school: Option<SchoolKind>,
    pub agenda: Option<AgendaKind>,
    pub allow_choice: bool,
    pub after_school: bool,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum SchoolKind {
    Renew,
    Reserve,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum AgendaKind {
    Todo,
    Event,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub enum Proposal {
    #[serde(rename = "propose_school_action")]
    School { action: SchoolKind, target: String },
    #[serde(rename = "propose_agenda_change")]
    Agenda {
        kind: AgendaKind,
        title: String,
        // 只由策略从查询或回执算出，不能从工具参数反序列化。
        #[serde(skip)]
        at: Option<NaiveDateTime>,
        #[serde(skip)]
        end: Option<NaiveDateTime>,
        source: Option<String>,
    },
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReadRequest {
    pub id: u32,
    pub query: ReadQuery,
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize)]
#[serde(deny_unknown_fields)]
pub enum ReadQuery {
    #[serde(rename = "query_calendar")]
    Calendar {
        kind: CalendarKind,
        date: Option<NaiveDate>,
    },
    #[serde(skip)]
    Loans,
    #[serde(rename = "search_venues")]
    Venues {
        date: NaiveDate,
        campus: Option<String>,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Deserialize, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum CalendarKind {
    Exams,
    Schedule,
    Busy,
    Free,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct ReadReply {
    pub id: u32,
    pub status: Coverage,
    pub rows: Vec<Row>,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum Coverage {
    Complete,
    Partial,
    Stale,
    Failed,
    Unsupported,
}

/// 仅放本次允许外发的字段。场地引用对应一个具体时段。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Row {
    Calendar {
        name: String,
        /// 只有日期时保留该日期，开始和结束时间均留空。
        date: Option<NaiveDate>,
        start: Option<NaiveDateTime>,
        end: Option<NaiveDateTime>,
        not_arranged: bool,
    },
    Loan {
        reference: String,
        title: String,
        due_date: Option<NaiveDate>,
        can_renew_times: Option<u32>,
    },
    Venue {
        reference: String,
        levels: Vec<String>,
        start: NaiveDateTime,
        end: NaiveDateTime,
        available: bool,
        restriction: Option<String>,
    },
}

/// 宿主已核实的成功结果。预约时间来自订单详情，不能从提议或提交收据推算。
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
#[serde(tag = "verified", rename_all = "snake_case")]
pub enum VerifiedReceipt {
    Renewed {
        #[serde(rename = "ref")]
        reference: String,
        due_date: Option<NaiveDate>,
    },
    Reserved {
        #[serde(rename = "ref")]
        reference: String,
        start: NaiveDateTime,
        end: NaiveDateTime,
    },
    Created {
        kind: AgendaKind,
    },
}
