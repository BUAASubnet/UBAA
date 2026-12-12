use super::{BridgeAiError, BridgeAiTurn};
use ubaa_ai::SchoolAction;

/// 仅为本机提供操作建议，不携带学校目标或权限。
#[derive(PartialEq, Eq)]
pub enum BridgeAiBusiness {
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

/// 无账号、权限、候选编号和执行能力，只用于当前用户消息。
pub struct BridgeAiBusinessPlan {
    pub operation: BridgeAiBusiness,
    pub terms: Vec<String>,
    pub exclude: Vec<String>,
    pub day: Option<String>,
    pub period: Option<String>,
    pub folder: Option<String>,
    pub destination: Option<String>,
    pub new_name: Option<String>,
}

/// 普通提议与隔离核实一致后交给本轮宿主，不能替代本机授权。
pub struct BridgeAiBusinessDecision {
    pub plan: BridgeAiBusinessPlan,
    pub fields: Option<Vec<String>>,
    pub allow_choice: bool,
    pub preferred: Vec<String>,
    pub latest: Option<bool>,
}

impl BridgeAiTurn {
    /// 仅发送本轮用户原话。提议不一致、查询推荐或证据不足时不交付办理计划。
    /// # Errors
    /// 账号变化、取消或模型提取失败。
    pub async fn verify_business(
        &self,
        prompt: String,
        proposed: BridgeAiBusiness,
    ) -> Result<Option<BridgeAiBusinessDecision>, BridgeAiError> {
        let Some(decision) = self
            .while_active(self.assistant.review_business(&prompt))
            .await?
        else {
            return Ok(None);
        };
        let plan = decision.plan;
        if proposed != BridgeAiBusiness::from(plan.operation) {
            return Ok(None);
        }
        Ok(Some(BridgeAiBusinessDecision {
            plan: BridgeAiBusinessPlan {
                operation: proposed,
                terms: plan.terms,
                exclude: plan.exclude,
                day: plan.day,
                period: plan.period,
                folder: plan.folder,
                destination: plan.destination,
                new_name: plan.new_name,
            },
            allow_choice: decision.allow_choice,
            fields: decision.fields,
            preferred: decision.preferred,
            latest: decision.latest,
        }))
    }

    /// 当前消息只用于识别业务类型，返回值不能直接执行写入。
    /// # Errors
    /// 账号变化、请求取消或未识别出明确的业务时拒绝办理。
    pub async fn bind_business(&self, prompt: String) -> Result<BridgeAiBusiness, BridgeAiError> {
        let action = self.while_active(self.assistant.business(&prompt)).await?;
        Ok(action.into())
    }
}

impl From<SchoolAction> for BridgeAiBusiness {
    fn from(action: SchoolAction) -> Self {
        match action {
            SchoolAction::BookingCancel => BridgeAiBusiness::BookingCancel,
            SchoolAction::BykcSelect => BridgeAiBusiness::BykcSelect,
            SchoolAction::BykcDeselect => BridgeAiBusiness::BykcDeselect,
            SchoolAction::BykcSignIn => BridgeAiBusiness::BykcSignIn,
            SchoolAction::BykcSignOut => BridgeAiBusiness::BykcSignOut,
            SchoolAction::LoanRenew => BridgeAiBusiness::LoanRenew,
            SchoolAction::IhomeFollow => BridgeAiBusiness::IhomeFollow,
            SchoolAction::IhomeUnfollow => BridgeAiBusiness::IhomeUnfollow,
            SchoolAction::IhomeSupport => BridgeAiBusiness::IhomeSupport,
            SchoolAction::IhomeUnsupport => BridgeAiBusiness::IhomeUnsupport,
            SchoolAction::SeatCancel => BridgeAiBusiness::SeatCancel,
            SchoolAction::VenueCancel => BridgeAiBusiness::VenueCancel,
            SchoolAction::HangzhouCancel => BridgeAiBusiness::HangzhouCancel,
            SchoolAction::Evaluation => BridgeAiBusiness::Evaluation,
            SchoolAction::ScanSignin => BridgeAiBusiness::ScanSignin,
            SchoolAction::SeatReserve => BridgeAiBusiness::SeatReserve,
            SchoolAction::VenueReserve => BridgeAiBusiness::VenueReserve,
            SchoolAction::HangzhouReserve => BridgeAiBusiness::HangzhouReserve,
            SchoolAction::Ygdk => BridgeAiBusiness::Ygdk,
            SchoolAction::CourseDownload => BridgeAiBusiness::CourseDownload,
            SchoolAction::ClassroomPptExport => BridgeAiBusiness::ClassroomPptExport,
            SchoolAction::SpocSubmit => BridgeAiBusiness::SpocSubmit,
            SchoolAction::BhpanDownload => BridgeAiBusiness::BhpanDownload,
            SchoolAction::BhpanPreview => BridgeAiBusiness::BhpanPreview,
            SchoolAction::BhpanUpload => BridgeAiBusiness::BhpanUpload,
            SchoolAction::BhpanCreateFolder => BridgeAiBusiness::BhpanCreateFolder,
            SchoolAction::BhpanRename => BridgeAiBusiness::BhpanRename,
            SchoolAction::BhpanMove => BridgeAiBusiness::BhpanMove,
            SchoolAction::BhpanCopy => BridgeAiBusiness::BhpanCopy,
            SchoolAction::BhpanRecycle => BridgeAiBusiness::BhpanRecycle,
            SchoolAction::BhpanRestore => BridgeAiBusiness::BhpanRestore,
            SchoolAction::BhpanDeleteForever => BridgeAiBusiness::BhpanDeleteForever,
            SchoolAction::BhpanCreateShare => BridgeAiBusiness::BhpanCreateShare,
            SchoolAction::BhpanUpdateShare => BridgeAiBusiness::BhpanUpdateShare,
            SchoolAction::BhpanCancelShare => BridgeAiBusiness::BhpanCancelShare,
            SchoolAction::BhpanSaveReceived => BridgeAiBusiness::BhpanSaveReceived,
            SchoolAction::BhpanCopyLink => BridgeAiBusiness::BhpanCopyLink,
            SchoolAction::BhpanDownloadReceived => BridgeAiBusiness::BhpanDownloadReceived,
            SchoolAction::PrintUpload => BridgeAiBusiness::PrintUpload,
            SchoolAction::ScanSave => BridgeAiBusiness::ScanSave,
            SchoolAction::PrintPreview => BridgeAiBusiness::PrintPreview,
            SchoolAction::ScanPreview => BridgeAiBusiness::ScanPreview,
            SchoolAction::PrintDelete => BridgeAiBusiness::PrintDelete,
            SchoolAction::ScanDelete => BridgeAiBusiness::ScanDelete,
        }
    }
}
