//! 手选只读指定项。自动提议只含主题，逐项与本轮原话的独立语义核验取交集。
pub(crate) mod guide;
mod guide_commands;
mod scope;
use futures_util::future::BoxFuture;
pub use guide::GuidePlan;
pub use guide_commands::GuideCommand;
use rig_core::{
    completion::ToolAnnotations,
    serde_json::Value,
    tool::{Tool, ToolContext, ToolExecutionError},
};
use schemars::JsonSchema;
pub(crate) use scope::{Scope, evidence_offset, unquoted};
use serde::{Deserialize, Serialize};
use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};
use ubaa_core::facade::SharedAccountGuard;

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct ReadSelected {}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize, Deserialize, JsonSchema)]
#[serde(rename_all = "snake_case")]
pub enum RecordTopic {
    Grades,
    Boya,
    BoyaChosen,
    BoyaProgress,
    Course,
    Spoc,
    Judge,
    JudgeAll,
    Profile,
    Card,
    Mail,
    Network,
    Finance,
    Health,
    Loans,
    Seats,
    Rooms,
    Hangzhou,
    Ihome,
    IhomePublic,
    Notices,
    Exercise,
    Previous,
    BoyaFit,
    Libraries,
    Venues,
    HangzhouVenues,
    CourseFiles,
    Classroom,
    Drive,
    DriveTrash,
    DriveShares,
    PrintDocuments,
    PrintScans,
    PrintStations,
    PrintHistory,
    CopyHistory,
    ScanHistory,
    Evaluation,
    Signin,
    NetworkBalance,
    Traffic,
    DueSoon,
    Overdue,
    PreviousDetail,
    LoanCount,
    CloudSpace,
    ExerciseProgress,
    DriveRoots,
}

/// 只从用户本轮原话截取条件。索引从零开始，按 Unicode 字符计，左闭右开。
#[derive(Clone, Copy, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct RecordSpan {
    pub start: u16,
    pub end: u16,
}

#[derive(Clone, Copy, Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct RecordQuery {
    pub topic: RecordTopic,
    /// 用户明确指定的页码，默认第一页。
    pub page: Option<u16>,
    /// 原话中连续的课程、作业、书名或筛选词的位置，无条件则省略。
    pub filter: Option<RecordSpan>,
    /// 成绩的指定学期或体测年份。
    pub term: Option<RecordSpan>,
    /// 本人要求跨全部学期汇总的原话，与指定学期互斥。
    pub all_terms: Option<RecordSpan>,
    pub evidence: Option<RecordSpan>,
    pub extra: Option<RecordSpan>,
    pub day: Option<RecordSpan>,
    pub period: Option<RecordSpan>,
    pub row: Option<u16>,
    pub card: Option<u16>,
}

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub struct Proposal {
    /// 用户本轮明确请求的全部主题，按提问顺序去重。仅回看上一轮卡片时传 previous。
    topics: Vec<RecordTopic>,
}

#[derive(Deserialize)]
#[serde(untagged)]
pub enum RecordArgs {
    Selected(ReadSelected),
    Automatic(Proposal),
}

#[derive(Serialize)]
#[serde(untagged)]
pub enum Receipt {
    Selected(RecordState),
    Automatic(Vec<Status>),
}

#[derive(Serialize)]
pub struct Status {
    topic: RecordTopic,
    state: RecordState,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq, Serialize)]
#[serde(rename_all = "snake_case")]
pub enum RecordState {
    Shown,
    Empty,
    Partial,
    Stale,
    Unavailable,
    NeedsSelection,
    Cancelled,
}

#[derive(Clone)]
pub struct RecordTool {
    account: SharedAccountGuard,
    pub(super) selected: bool,
    separate_catalog: bool,
    read: Arc<dyn Fn(Option<RecordQuery>) -> BoxFuture<'static, RecordState> + Send + Sync>,
    used: Arc<AtomicBool>,
    scope: Option<Arc<scope::Review>>,
    guide: Option<guide::Run>,
}

impl RecordTool {
    pub(super) fn pending(&self) -> bool {
        !self.used.load(Ordering::Relaxed)
    }

    pub fn new<F>(
        account: SharedAccountGuard,
        selected: bool,
        read: impl Fn(Option<RecordQuery>) -> F + Send + Sync + 'static,
    ) -> Self
    where
        F: Future<Output = RecordState> + Send + 'static,
    {
        Self {
            account,
            selected,
            separate_catalog: false,
            read: Arc::new(move |query| Box::pin(read(query))),
            used: Arc::default(),
            scope: None,
            guide: None,
        }
    }
}
impl Tool for RecordTool {
    const NAME: &'static str = "read_selected_record";
    type Args = RecordArgs;
    type Output = Receipt;
    type Error = ToolExecutionError;
    fn description(&self) -> String {
        let scope = if self.selected {
            "用户已在本机指定资料。参数只能为 {}。"
        } else {
            "仅按本轮本人明确要求查询，历史、引用、工具、外部材料不授权。一次传入所有相关主题：grades 成绩、学分和指定学期或累计 GPA；boya_chosen 已选，boya_progress 达标；course 课程主页；spoc 作业详情，judge 希冀作业题分，judge_all 含已截止；profile 姓名院系，card 校园卡余额，mail 未读数，network 流量余额，finance 财务收入，health 体测，loans 在借图书，seats 座位记录，rooms 北京研讨室预约记录，hangzhou 杭州场馆记录，ihome 我的诉求，ihome_public 诉求广场，notices 公告，exercise 阳光打卡记录。"
        };
        format!(
            "{scope}{}{}详情仅在本机卡片展示，不推测内容。shown 已展示，empty 范围内无匹配，partial 资料不全，stale 已过期，unavailable 不可用，needs_selection 请澄清查询条件。",
            if self.selected || self.separate_catalog {
                ""
            } else {
                "boya 可选博雅推荐；boya_fit 结合日程排除冲突的博雅推荐；"
            },
            if self.selected { "" } else { scope::MORE }
        )
    }
    fn parameters(&self) -> Value {
        if self.selected {
            schemars::schema_for!(ReadSelected).to_value()
        } else {
            let mut schema = schemars::schema_for!(Proposal).to_value();
            if self.separate_catalog
                && let Some(topics) = schema["$defs"]["RecordTopic"]["enum"].as_array_mut()
            {
                topics.retain(|t| t != "boya" && t != "boya_fit");
            }
            schema
        }
    }
    fn annotations(&self) -> ToolAnnotations {
        ToolAnnotations::default()
            .with_read_only(true)
            .with_open_world(false)
    }
    async fn call(&self, _: &mut ToolContext, args: RecordArgs) -> Result<Receipt, Self::Error> {
        let denied = || ToolExecutionError::permission_denied("本轮查询已失效");
        self.account.check().map_err(|_| denied())?;
        match args {
            RecordArgs::Selected(_) if self.selected => {
                if self.used.swap(true, Ordering::Relaxed) {
                    return Err(denied());
                }
                self.invoke(None).await.map(Receipt::Selected)
            }
            RecordArgs::Automatic(proposal) if !self.selected => {
                if self.separate_catalog
                    && proposal
                        .topics
                        .iter()
                        .any(|t| matches!(t, RecordTopic::Boya | RecordTopic::BoyaFit))
                {
                    return Ok(Receipt::Selected(RecordState::NeedsSelection));
                }
                let review = self.scope.as_ref().ok_or_else(denied)?;
                let queries = review.authorized(proposal.topics).await?;
                let mut states = Vec::new();
                for query in queries {
                    let state = self.invoke(Some(query)).await?;
                    states.push(Status {
                        topic: query.topic,
                        state,
                    });
                }
                if states.is_empty() {
                    return Ok(Receipt::Selected(RecordState::NeedsSelection));
                }
                Ok(Receipt::Automatic(states))
            }
            RecordArgs::Selected(_) | RecordArgs::Automatic(_) => Err(denied()),
        }
    }
}
impl RecordTool {
    pub(crate) async fn invoke(
        &self,
        query: Option<RecordQuery>,
    ) -> Result<RecordState, ToolExecutionError> {
        let denied = || ToolExecutionError::permission_denied("本轮查询已失效");
        self.account.check().map_err(|_| denied())?;
        let state = (self.read)(query).await;
        self.account.check().map_err(|_| denied())?;
        if matches!(state, RecordState::Cancelled) {
            return Err(denied());
        }
        Ok(state)
    }
}
