use crate::task::{AgendaKind, Proposal, ReadReply, ReadRequest, VerifiedReceipt};
use chrono::{NaiveDate, NaiveDateTime};
use ubaa_core::facade::ConnectionMode;

/// 宿主在每次交接时取当前值。绑定覆盖账号、代次、接收方和读授权版本。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[expect(
    clippy::struct_excessive_bools,
    reason = "启用、自动办理、学校操作和本机事项是四个独立授权项"
)]
pub struct Access {
    pub binding: u64,
    pub route: ConnectionMode,
    pub enabled: bool,
    pub automatic: bool,
    pub school: bool,
    pub agenda: bool,
}

/// 步骤号仅在当前任务句柄内有效。宿主执行一次后，按原号交回结构化结果。
#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Step {
    Select {
        id: u32,
        targets: Vec<String>,
    },
    Confirm {
        id: u32,
        action: Proposal,
    },
    Review {
        id: u32,
        action: Proposal,
        reads: Vec<ReadRequest>,
    },
    Submit {
        id: u32,
        action: Proposal,
    },
    Check {
        id: u32,
        action: Proposal,
        order_id: Option<i32>,
        reads: Vec<ReadRequest>,
    },
    Verified(VerifiedReceipt),
    Stop(Stop),
    Ignored,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Reply {
    Select(String),
    Confirm(bool),
    Cancel,
    /// 原路线重读。宿主还要核对原对象身份、版本、正式业务资格及事项是否已存在。
    Reviewed {
        reads: Vec<ReadReply>,
        same_target: bool,
        eligible: bool,
        already_exists: bool,
    },
    Renewed {
        reference: String,
        due_date: Option<NaiveDate>,
    },
    Submitted {
        order_id: Option<i32>,
    },
    Created {
        kind: AgendaKind,
    },
    Rejected,
    Unknown,
    Failed,
    /// 订单详情和排除本订单后的个人占用。提交收据不能提供实际时间。
    Order {
        order_id: i32,
        order_status: Option<i32>,
        check_status: Option<i32>,
        start: Option<NaiveDateTime>,
        end: Option<NaiveDateTime>,
        reads: Vec<ReadReply>,
    },
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Stop {
    Denied,
    Unrelated,
    Incomplete,
    Unsupported,
    Ineligible,
    Changed,
    Conflict,
    NoMatch,
    Duplicate,
    Rejected,
    Pending,
    Cancelled,
    Unknown,
    Failed,
    Finished,
}
