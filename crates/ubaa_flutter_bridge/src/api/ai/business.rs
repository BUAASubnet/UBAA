use super::{BridgeAiError, BridgeAiTurn};
use ubaa_ai::{
    AiError, ReviewedBusiness, SchoolAction,
    agenda_tools::{Actions, Task},
};

pub(super) struct Proposal {
    prompt: String,
    operation: SchoolAction,
    all_evidence: Option<String>,
    reviewed: Option<ReviewedBusiness>,
}

impl BridgeAiTurn {
    pub(super) fn business_task(
        &self,
        prompt: &str,
        gate: &Actions,
    ) -> Result<Option<BridgeAiBusiness>, BridgeAiError> {
        let (operation, all_evidence, reviewed) = match gate.proposal() {
            Some(Task::Business {
                operation,
                all_evidence,
            }) => (*operation, all_evidence.clone(), None),
            Some(Task::Boya { .. }) => {
                let Some(plan) = gate.take_boya() else {
                    return Ok(None);
                };
                (SchoolAction::BykcSelect, None, Some(plan))
            }
            _ => return Err(AiError::InvalidResponse.into()),
        };
        self.propose_business(prompt, operation, all_evidence, reviewed)
            .map(Some)
    }

    fn propose_business(
        &self,
        prompt: &str,
        operation: SchoolAction,
        all_evidence: Option<String>,
        reviewed: Option<ReviewedBusiness>,
    ) -> Result<BridgeAiBusiness, BridgeAiError> {
        let mut slot = self.business.lock().map_err(|_| AiError::Cancelled)?;
        if slot.is_some() {
            return Err(AiError::Cancelled.into());
        }
        *slot = Some(Proposal {
            prompt: prompt.to_owned(),
            operation,
            all_evidence,
            reviewed,
        });
        Ok(operation.into())
    }
}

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

/// 模型给出的查询范围，不能替代本机候选核实和本人确认。
pub struct BridgeAiBusinessDecision {
    pub plan: BridgeAiBusinessPlan,
    pub fields: Option<Vec<String>>,
    pub allow_choice: bool,
    pub preferred: Vec<String>,
    pub latest: Option<bool>,
}

impl From<&ubaa_ai::task::local::Business> for BridgeAiBusinessDecision {
    fn from(value: &ubaa_ai::task::local::Business) -> Self {
        Self {
            plan: BridgeAiBusinessPlan {
                operation: value.operation.into(),
                terms: value.terms.clone(),
                exclude: value.exclude.clone(),
                day: value.day.map(|day| day.to_string()),
                period: value.period.clone(),
                folder: value.folder.clone(),
                destination: value.destination.clone(),
                new_name: value.new_name.clone(),
            },
            fields: value.fields.clone(),
            allow_choice: value.suggest
                || value
                    .fields
                    .as_ref()
                    .is_some_and(|fields| fields.iter().any(|f| f == "batchAll")),
            preferred: value.preferred.clone(),
            latest: value.latest,
        }
    }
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
        let Some(proposal) = self.business.lock().map_err(|_| AiError::Cancelled)?.take() else {
            return Ok(None);
        };
        if proposal.prompt != prompt || proposed != BridgeAiBusiness::from(proposal.operation) {
            return Ok(None);
        }
        let decision = if let Some(verified) = proposal.reviewed {
            self.guard.check().map_err(|_| AiError::Cancelled)?;
            if *self.cancelled.borrow() {
                return Err(AiError::Cancelled.into());
            }
            verified
        } else {
            let Some(verified) = self
                .while_active(
                    self.assistant
                        .review_business(&prompt, proposal.all_evidence.as_deref()),
                )
                .await?
            else {
                return Ok(None);
            };
            verified
        };
        if decision.plan.operation != proposal.operation {
            return Ok(None);
        }
        let plan = decision.plan;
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
        self.legacy()?;
        let plan = self
            .while_active(self.assistant.business_plan(&prompt))
            .await?;
        self.propose_business(&prompt, plan.operation, plan.all_evidence, None)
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
            SchoolAction::SpocAttachmentDownload => BridgeAiBusiness::SpocAttachmentDownload,
            SchoolAction::SpocSubmissionDownload => BridgeAiBusiness::SpocSubmissionDownload,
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

#[cfg(test)]
mod tests {
    use super::*;
    #[tokio::test]
    async fn 换原话或换操作后不能重放同一提议() {
        let scope = super::super::BridgeSharedAccount::capture(
            std::env::temp_dir().to_string_lossy().into_owned(),
            1,
            false,
        )
        .unwrap();
        for change_prompt in [true, false] {
            let turn = BridgeAiTurn::open(
                &scope,
                "https://example.invalid".into(),
                "示例".into(),
                "demo".into(),
                None,
            )
            .unwrap();
            let prompt = "提交高数评教";
            turn.propose_business(prompt, SchoolAction::Evaluation, None, None)
                .unwrap();
            let (text, op) = if change_prompt {
                ("提交全部评教", BridgeAiBusiness::Evaluation)
            } else {
                (prompt, BridgeAiBusiness::LoanRenew)
            };
            assert!(
                turn.verify_business(text.into(), op)
                    .await
                    .unwrap()
                    .is_none()
            );
            assert!(
                turn.verify_business(prompt.into(), BridgeAiBusiness::Evaluation)
                    .await
                    .unwrap()
                    .is_none()
            );
        }
    }
}
