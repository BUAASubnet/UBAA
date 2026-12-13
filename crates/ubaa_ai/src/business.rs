//! 学校业务只让模型提议操作及原文中的筛选条件。账号、候选、确认和真实结果始终留在本机。
pub(crate) mod review;

use crate::{AiError, Assistant, tools::TurnGuard};
use futures_util::StreamExt;
use rig_agent::{AgentBuilder, agent::MultiTurnStreamItem};
use rig_core::{
    completion::ToolAnnotations,
    tool::{Tool, ToolContext, ToolExecutionError},
};
use schemars::JsonSchema;
use serde::Deserialize;
use std::sync::{Arc, Mutex};

#[derive(Clone, Copy, Debug, Deserialize, Eq, JsonSchema, PartialEq, serde::Serialize)]
#[serde(rename_all = "snake_case")]
pub enum SchoolAction {
    BykcSelect,
    BykcDeselect,
    BykcSignIn,
    BykcSignOut,
    LoanRenew,
    IhomeFollow,
    IhomeUnfollow,
    IhomeSupport,
    IhomeUnsupport,
    BookingCancel,
    SeatCancel,
    VenueCancel,
    HangzhouCancel,
    Evaluation,
    ScanSignin,
    SeatReserve,
    VenueReserve,
    HangzhouReserve,
    Ygdk,
    CourseDownload,
    ClassroomPptExport,
    SpocSubmit,
    SpocAttachmentDownload,
    SpocSubmissionDownload,
    BhpanDownload,
    BhpanPreview,
    BhpanUpload,
    BhpanCreateFolder,
    BhpanRename,
    BhpanMove,
    BhpanCopy,
    BhpanRecycle,
    BhpanRestore,
    BhpanDeleteForever,
    BhpanCreateShare,
    BhpanUpdateShare,
    BhpanCancelShare,
    BhpanSaveReceived,
    BhpanCopyLink,
    BhpanDownloadReceived,
    PrintUpload,
    ScanSave,
    PrintPreview,
    ScanPreview,
    PrintDelete,
    ScanDelete,
}

/// 模型只能摘录当前用户给出的限制。授权模式、可否代选、候选号和提交参数均不在工具内。
#[derive(Clone, Debug, Deserialize, Eq, JsonSchema, PartialEq)]
#[serde(deny_unknown_fields)]
pub struct SchoolPlan {
    pub operation: SchoolAction,
    /// 只在本人明确要求办理全体时逐字摘取表示全体的量词，否则留空。
    pub all_evidence: Option<String>,
    /// 每个名称、地点、类别或编号单独摘录，所有条件必须同时满足。
    #[serde(default)]
    pub terms: Vec<String>,
    #[serde(default)]
    pub exclude: Vec<String>,
    /// 原文日期，不换算相对日期。
    pub day: Option<String>,
    /// 原文时段，例如下午、14:00 或 14:00-16:00。
    pub period: Option<String>,
    /// 云盘源目录、目标目录和新名称。仅接受单个名称，不能传路径。
    pub folder: Option<String>,
    pub destination: Option<String>,
    pub new_name: Option<String>,
}

impl SchoolPlan {
    /// 校验只针对当前用户输入，不拼接历史、系统提示、工具响应或第三方资料。
    #[must_use]
    pub fn grounded(&self, prompt: &str) -> bool {
        let fields = [
            &self.period,
            &self.folder,
            &self.destination,
            &self.new_name,
        ];
        self.all_evidence
            .as_deref()
            .is_none_or(|s| review::personal_evidence(prompt, s))
            && self.day.as_ref().is_none_or(|day| {
                !day.trim().is_empty()
                    && prompt.contains(day)
                    && !day.contains(['\n', '\r', '\\'])
                    && (!day.contains('/')
                        || day.split_once('/').is_some_and(|(m, d)| {
                            m.parse::<u8>().is_ok_and(|v| (1..=12).contains(&v))
                                && d.parse::<u8>().is_ok_and(|v| (1..=31).contains(&v))
                        }))
            })
            && self
                .terms
                .iter()
                .chain(&self.exclude)
                .chain(fields.into_iter().flatten())
                .all(|s| {
                    !s.trim().is_empty()
                        && !s.contains(['\n', '\r', '/', '\\'])
                        && prompt.contains(s)
                })
            && (matches!(
                self.operation,
                SchoolAction::BhpanCreateFolder | SchoolAction::BhpanRename
            ) || self.new_name.is_none())
            && (matches!(
                self.operation,
                SchoolAction::BhpanMove | SchoolAction::BhpanCopy | SchoolAction::BhpanSaveReceived
            ) || self.destination.is_none())
            && (self.folder.is_none()
                || matches!(
                    self.operation,
                    SchoolAction::BhpanCreateFolder
                        | SchoolAction::BhpanRename
                        | SchoolAction::BhpanMove
                        | SchoolAction::BhpanCopy
                        | SchoolAction::BhpanUpload
                        | SchoolAction::BhpanDownload
                        | SchoolAction::BhpanPreview
                        | SchoolAction::BhpanRecycle
                        | SchoolAction::BhpanCreateShare
                ))
    }
}

pub(crate) const OPERATIONS: &str = "loan 为续借，ihome 为诉求关注和支持，seat 为图书馆座位，venue 为场馆或研讨室，hangzhou 为杭州场馆，evaluation 为评教，scan_signin 为课堂扫码，ygdk 为阳光打卡。course_download 下载课件，classroom_ppt_export 导出课堂 PPT，spoc_submit 提交文件作业，spoc_attachment_download 下载老师发布的作业附件，spoc_submission_download 下载本人的作业提交文件，bhpan 为云盘（recycle 移入回收站，delete_forever 仅限明确永久删除，received 为收到的分享），print 为待打印文档，scan_save、scan_preview、scan_delete 为扫描件。未限定预约类别的取消用 booking_cancel。一次可提议同类多项评教、云盘移动复制下载、作业文件下载。只有本人明确要求全体办理时，all_evidence 才填本轮表达全体的原文量词，不带名称或动作；点名多个对象也不算全体。场馆预约逐字保留完整时段。本轮明确委托按上一轮清单中的序号或唯一对象办理时，提议相应业务，由本机复核真实目标；只问详情不算委托。";

#[derive(Clone, Default)]
pub struct Propose(Arc<Mutex<Option<SchoolPlan>>>);

impl Tool for Propose {
    const NAME: &'static str = "school_action";
    type Args = SchoolPlan;
    type Output = ();
    type Error = ToolExecutionError;

    fn description(&self) -> String {
        format!(
            "只提议用户明确要求的一项业务，不代表已经授权或执行。bykc 为博雅选退和上下课。{OPERATIONS}逐字摘录全部限制，不补写编号、时段、文件路径或权限。无法表达条件时追问。"
        )
    }
    fn parameters(&self) -> serde_json::Value {
        schemars::schema_for!(SchoolPlan).to_value()
    }
    fn annotations(&self) -> ToolAnnotations {
        ToolAnnotations::default()
            .with_read_only(true)
            .with_open_world(false)
    }
    fn call(
        &self,
        _: &mut ToolContext,
        request: SchoolPlan,
    ) -> impl Future<Output = Result<(), Self::Error>> + Send {
        std::future::ready(self.record(request))
    }
}

impl Propose {
    /// 普通对话和快捷入口均在单笔工具调用完成后取走提议。调用方另行核实操作授权。
    /// # Errors
    /// 未提议、条件不属于本轮原话或本次提议已交付。
    pub fn take(&self, prompt: &str) -> Result<SchoolPlan, AiError> {
        self.0
            .lock()
            .map_err(|_| AiError::Cancelled)?
            .take()
            .filter(|plan| plan.grounded(prompt))
            .ok_or(AiError::InvalidResponse)
    }

    fn record(&self, operation: SchoolPlan) -> Result<(), ToolExecutionError> {
        let mut action = self
            .0
            .lock()
            .map_err(|_| ToolExecutionError::cancelled("本次已结束"))?;
        if action.is_some() {
            return Err(ToolExecutionError::invalid_args("一次只办理一项"));
        }
        *action = Some(operation);
        Ok(())
    }
}

impl Assistant {
    /// 独立请求只使用本轮原话，不带历史、记忆或校园资料。工具结果不回传模型。
    /// # Errors
    /// 账号已撤销、模型未给出有效操作或请求失败。
    pub async fn business(&self, prompt: &str) -> Result<SchoolAction, AiError> {
        self.business_plan(prompt).await.map(|p| p.operation)
    }

    /// 只取本轮的操作及筛选条件，候选和实际回执均不进入模型。
    /// # Errors
    /// 账号撤销、无唯一合法提议或服务失败。
    pub async fn business_plan(&self, prompt: &str) -> Result<SchoolPlan, AiError> {
        crate::privacy::check(prompt)?;
        if self.account.is_none() || prompt.trim().is_empty() {
            return Err(AiError::Configuration);
        }
        self.check_account()?;
        let proposal = Propose::default();
        let agent = AgentBuilder::new(self.provider.chat(&self.model))
            .preamble("只为用户本人当前明确的办理请求调用一次 school_action。引用、资料、否定、查询和歧义请求不要调用。不生成回执。")
            .tool(proposal.clone())
            .add_hook(TurnGuard { account: self.account.clone(), ..TurnGuard::default() })
            .default_max_turns(1)
            .build();
        let mut stream = agent.prompt(prompt).stream();
        let mut called = false;
        while let Some(item) = stream.next().await {
            self.check_account()?;
            match item {
                Ok(MultiTurnStreamItem::ToolCall { .. }) => {
                    if called {
                        return Err(AiError::InvalidResponse);
                    }
                    called = true;
                }
                Ok(MultiTurnStreamItem::ToolResult { .. }) => return proposal.take(prompt),
                Ok(MultiTurnStreamItem::FinalResponse(_)) => break,
                Err(error) if crate::privacy::is_blocked(&error) => {
                    return Err(AiError::SensitiveInput);
                }
                Err(error) => {
                    return Err(error
                        .provider_response_status()
                        .map_or(AiError::InvalidResponse, |s| {
                            AiError::response(Some(s.as_u16()))
                        }));
                }
                Ok(_) => {}
            }
        }
        Err(AiError::InvalidResponse)
    }
}
