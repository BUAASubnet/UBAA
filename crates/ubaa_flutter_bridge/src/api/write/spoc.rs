//! SPOC 作业直接提交（无两阶段写意图）。

use crate::api::{
    bhpan::BridgeBhpanTransfer,
    client::{BridgeClient, BridgeError, catch_panic},
    read::spoc_files::BridgeSpocSubmitAction,
};
use ubaa_core::facade as core;

#[derive(Clone, Debug)]
pub struct BridgeSpocSubmitSummary {
    pub title: String,
    pub course_name: String,
    pub file_name: String,
    pub byte_len: u64,
    pub due_time: Option<String>,
    pub past_due: Option<bool>,
    pub late_submission_deadline: Option<String>,
    pub submission_count: Option<u32>,
}

#[derive(Clone, Debug)]
pub struct BridgeSpocSubmitReceipt {
    pub submitted_at: Option<String>,
    pub file_name: String,
    pub file_id: String,
}

impl BridgeClient {
    /// 直接提交 SPOC 作业附件。
    ///
    /// # Errors
    /// 文件无效、传输被取消、未认证或提交失败时返回安全错误。
    pub async fn spoc_submit_assignment(
        &self,
        action: BridgeSpocSubmitAction,
        path: String,
        name: String,
        transfer: &BridgeBhpanTransfer,
    ) -> Result<BridgeSpocSubmitReceipt, BridgeError> {
        let _transfer_guard = self.register_bhpan_transfer(transfer.control.clone())?;
        let client = self.current_client()?;
        catch_panic(async move {
            let target = core::SpocSubmitAction {
                assignment_id: action.assignment_id,
                course_id: action.course_id,
                allowed_extensions: action.allowed_extensions,
                max_submissions: action.max_submissions,
                due_time: action.due_time,
                late_submission_deadline: action.late_submission_deadline,
            };
            let receipt = client
                .spoc_submit_assignment(
                    target,
                    std::path::PathBuf::from(path),
                    name,
                    transfer.control.clone(),
                )
                .await
                .map_err(BridgeError::from_routed)?;
            Ok(BridgeSpocSubmitReceipt {
                submitted_at: receipt.data.submitted_at,
                file_name: receipt.data.file_name,
                file_id: receipt.data.file_id,
            })
        })
        .await
    }
}
