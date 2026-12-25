use super::{BridgeReadMeta, BridgeReadMode};
use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{CgyyReservationPreflight, LibraryLoan};
use crate::api::write::BridgeCgyySubmitReservationRequest;

impl BridgeClient {
    /// # Errors
    /// 借阅身份、资格或当前路线无效。
    pub async fn preflight_library_loan_renew(
        &self,
        loan_id: String,
    ) -> Result<(LibraryLoan, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .online(client.preflight_library_loan_renew(&loan_id))
            .await
    }

    /// # Errors
    /// 表单不完整、时段或资格已变化，或当前路线不可用。
    pub async fn preflight_cgyy_reservation(
        &self,
        request: BridgeCgyySubmitReservationRequest,
    ) -> Result<(CgyyReservationPreflight, BridgeReadMeta), BridgeError> {
        let request = request.into();
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .online(client.preflight_cgyy_reservation(&request))
            .await
    }
}
