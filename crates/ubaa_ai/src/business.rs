//! 学校业务只让模型提议操作类型。账号、候选、确认和真实结果始终留在本机。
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

#[derive(Clone, Copy, Debug, Deserialize, Eq, JsonSchema, PartialEq)]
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

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
struct Proposal {
    operation: SchoolAction,
}

#[derive(Clone, Default)]
struct Propose(Arc<Mutex<Option<SchoolAction>>>);

impl Tool for Propose {
    const NAME: &'static str = "school_action";
    type Args = Proposal;
    type Output = ();
    type Error = ToolExecutionError;

    fn description(&self) -> String {
        "只提议用户明确要求的一项业务，不代表已经授权或执行。bykc 为博雅选退和上下课，loan 为续借，ihome 为诉求关注和支持，seat 为图书馆座位，venue 为场馆或研讨室，hangzhou 为杭州场馆，evaluation 为评教，scan_signin 为课堂扫码，ygdk 为阳光打卡。course_download 下载课件，classroom_ppt_export 导出课堂 PPT，spoc_submit 提交文件作业，bhpan 为云盘（recycle 移入回收站，delete_forever 仅限明确永久删除，received 为收到的分享），print 为待打印文档，scan_save、scan_preview、scan_delete 为扫描件。只传操作类型，文件和参数由用户在本机选择。".into()
    }
    fn parameters(&self) -> serde_json::Value {
        schemars::schema_for!(Proposal).to_value()
    }
    fn annotations(&self) -> ToolAnnotations {
        ToolAnnotations::default()
            .with_read_only(true)
            .with_open_world(false)
    }
    fn call(
        &self,
        _: &mut ToolContext,
        request: Proposal,
    ) -> impl Future<Output = Result<(), Self::Error>> + Send {
        std::future::ready(self.record(request.operation))
    }
}

impl Propose {
    fn record(&self, operation: SchoolAction) -> Result<(), ToolExecutionError> {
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
        while let Some(item) = stream.next().await {
            self.check_account()?;
            match item {
                Ok(MultiTurnStreamItem::ToolResult { .. }) => {
                    return proposal
                        .0
                        .lock()
                        .map_err(|_| AiError::Cancelled)?
                        .take()
                        .ok_or(AiError::InvalidResponse);
                }
                Ok(MultiTurnStreamItem::FinalResponse(_)) => break,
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
