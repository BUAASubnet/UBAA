use crate::task::{
    CalendarKind, Proposal, ReadQuery, ReadReply, ReadRequest, SchoolKind, TaskError,
    VerifiedReceipt,
    host::Delivery,
    policy::{Access, Reply, Step, Stop},
};

/// 只表示本轮实际接入的资料类别。忙闲同时依赖校历、个人事项和已有预约。
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Category {
    Classrooms,
    Calendar,
    Agenda,
    Loans,
    Venues,
    Assignments,
    Boya,
    Grades,
    Profile,
    CardBalance,
    UnreadMail,
    Network,
    Ihome,
    Exercise,
    Notices,
    Finance,
    Health,
    Files,
}

impl Category {
    /// 按 ADR 0014 区分日常校园资料与敏感个人资料。
    #[must_use]
    pub const fn is_sensitive(self) -> bool {
        matches!(self, Self::Finance | Self::Health | Self::Files)
    }

    #[must_use]
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Classrooms => "classrooms",
            Self::Calendar => "calendar",
            Self::Agenda => "agenda",
            Self::Loans => "loans",
            Self::Venues => "venues",
            Self::Assignments => "assignments",
            Self::Boya => "boya",
            Self::Grades => "grades",
            Self::Profile => "profile",
            Self::CardBalance => "card_balance",
            Self::UnreadMail => "unread_mail",
            Self::Network => "network",
            Self::Ihome => "ihome",
            Self::Exercise => "exercise",
            Self::Notices => "notices",
            Self::Finance => "finance",
            Self::Health => "health",
            Self::Files => "files",
        }
    }
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct TaskAccess {
    pub account: String,
    pub generation: u64,
    pub service: String,
    /// `binding` 覆盖账号与服务配置版本。自动位只取新版授权与已验证档案的交集。
    pub access: Access,
    pub categories: Vec<Category>,
}

impl TaskAccess {
    pub(super) fn same_profile(&self, current: &Self) -> bool {
        self.account == current.account
            && self.service == current.service
            && Access {
                binding: current.access.binding,
                ..self.access
            } == current.access
            && self
                .categories
                .iter()
                .all(|c| current.categories.contains(c))
            && current
                .categories
                .iter()
                .all(|c| self.categories.contains(c))
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub struct Ticket {
    pub task: u64,
    pub serial: u32,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Phase {
    Running,
    User,
    Authentication,
    Host,
    Executing,
    Checking,
    Finished,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub struct WriteRecord {
    pub action: Proposal,
    pub status: WriteStatus,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum WriteStatus {
    NotExecuted,
    NotSent,
    PossiblySent,
    Rejected,
    Unknown,
    Verified(VerifiedReceipt),
}

#[derive(Debug, PartialEq, Eq)]
pub enum Event {
    Continue,
    Delivery(Delivery),
    Need { ticket: Ticket, request: Request },
    Finished(Stop),
    Error(TaskError),
    Ignored,
}

#[derive(Clone, Debug, PartialEq, Eq)]
pub enum Request {
    Local(crate::task::local::Command),
    Permission(Category),
    Reads(Vec<ReadRequest>),
    Action(Step),
    Authenticate,
}

#[derive(Debug, PartialEq, Eq)]
pub enum Response {
    Local(crate::task::local::Observation),
    Permission(bool),
    /// 宿主已在原账号与接收方下追加持久许可，后续步骤仍需复核。
    PermissionSaved,
    Reads(Vec<ReadReply>),
    Action(Reply),
    Authenticate,
    Authenticated(bool),
    Interrupted,
    /// 原路线续借核对明确未生效。
    Unchanged,
}

fn categories(query: &ReadQuery) -> &'static [Category] {
    match query {
        ReadQuery::Calendar {
            kind: CalendarKind::Free | CalendarKind::Busy,
            ..
        } => &[Category::Calendar, Category::Agenda, Category::Venues],
        ReadQuery::Calendar { .. } => &[Category::Calendar],
        ReadQuery::Loans => &[Category::Loans],
        ReadQuery::Venues { .. } => &[Category::Venues],
    }
}

impl Request {
    pub(super) fn categories(&self) -> Vec<Category> {
        let (reads, action): (&[_], _) = match self {
            Self::Local(crate::task::local::Command::Plan(plan)) => return plan.categories(),
            Self::Local(crate::task::local::Command::Records(items)) => {
                return items
                    .iter()
                    .flat_map(|record| record.categories().iter().copied())
                    .collect();
            }
            Self::Reads(batch) => (batch, None),
            Self::Action(
                Step::Review { action, reads, .. } | Step::Check { action, reads, .. },
            ) => (reads, Some(action)),
            Self::Action(Step::Confirm { action, .. } | Step::Submit { action, .. }) => {
                (&[], Some(action))
            }
            Self::Local(
                crate::task::local::Command::Guide(_)
                | crate::task::local::Command::Memory(..)
                | crate::task::local::Command::Business(_),
            )
            | Self::Permission(_)
            | Self::Authenticate
            | Self::Action(
                Step::Select { .. }
                | Step::Ignored
                | Step::Verified(_)
                | Step::Declined
                | Step::Stop(_),
            ) => return vec![],
        };
        let target = action.map(|a| match a {
            Proposal::School {
                action: SchoolKind::Renew,
                ..
            } => Category::Loans,
            Proposal::School {
                action: SchoolKind::Reserve,
                ..
            } => Category::Venues,
            Proposal::Agenda { .. } => Category::Agenda,
        });
        reads
            .iter()
            .flat_map(|r| categories(&r.query))
            .copied()
            .chain(target)
            .collect()
    }

    pub(super) fn phase(&self) -> Phase {
        match self {
            Self::Permission(_) | Self::Action(Step::Select { .. } | Step::Confirm { .. }) => {
                Phase::User
            }
            Self::Authenticate => Phase::Authentication,
            Self::Action(Step::Submit { .. }) => Phase::Executing,
            Self::Action(Step::Check { .. }) => Phase::Checking,
            Self::Local(_) | Self::Reads(_) | Self::Action(_) => Phase::Host,
        }
    }
}
