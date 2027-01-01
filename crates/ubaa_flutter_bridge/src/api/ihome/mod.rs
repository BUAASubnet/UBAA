#![allow(clippy::missing_errors_doc)]
use crate::api::client::{BridgeClient, BridgeError};
use crate::api::mirrors::{
    ConnectionMode, IhomeAppeal, IhomeConfig, IhomeCreateAppealRequest, IhomeNotice, IhomePage,
    IhomePendingEvaluationDepartment, IhomeQuery, IhomeReaction, IhomeSubmitEvaluationRequest,
};
use crate::api::read::{BridgeReadMeta, BridgeReadMode};
use ubaa_core::facade::RecoveryTarget;

impl BridgeClient {
    pub async fn ihome_page(
        &self,
        query: IhomeQuery,
    ) -> Result<(IhomePage, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Ihome), || {
                client.ihome_page(query.clone())
            })
            .await
    }

    pub async fn ihome_detail(
        &self,
        id: i64,
        mine: bool,
    ) -> Result<(IhomeAppeal, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Ihome), || {
                client.ihome_detail(id, mine)
            })
            .await
    }

    pub async fn ihome_config(&self) -> Result<(IhomeConfig, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Ihome), || {
                client.ihome_config()
            })
            .await
    }

    pub async fn ihome_notices(&self) -> Result<(Vec<IhomeNotice>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Ihome), || {
                client.ihome_notices()
            })
            .await
    }

    pub async fn ihome_notice(
        &self,
        id: i64,
    ) -> Result<(IhomeNotice, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Ihome), || {
                client.ihome_notice(id)
            })
            .await
    }

    pub async fn ihome_create_appeal(
        &self,
        request: IhomeCreateAppealRequest,
        expected_route: ConnectionMode,
    ) -> Result<BridgeReadMeta, BridgeError> {
        let client = self.current_client()?;
        let ((), meta) = BridgeReadMode::Auto
            .online(client.ihome_create_appeal(request, expected_route))
            .await?;
        Ok(meta)
    }

    pub async fn ihome_wait_evaluation_department(
        &self,
        appeal_id: i64,
    ) -> Result<(Option<IhomePendingEvaluationDepartment>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .read(&client, Some(RecoveryTarget::Ihome), || {
                client.ihome_wait_evaluation_department(appeal_id)
            })
            .await
    }

    pub async fn ihome_submit_evaluation(
        &self,
        request: IhomeSubmitEvaluationRequest,
        expected_route: ConnectionMode,
    ) -> Result<(Option<IhomePendingEvaluationDepartment>, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .online(client.ihome_submit_evaluation(request, expected_route))
            .await
    }

    pub async fn ihome_accept_agreement(&self) -> Result<BridgeReadMeta, BridgeError> {
        let client = self.current_client()?;
        let ((), meta) = BridgeReadMode::Auto
            .online(client.ihome_accept_agreement())
            .await?;
        Ok(meta)
    }

    pub async fn ihome_set_reaction(
        &self,
        id: i64,
        reaction: IhomeReaction,
        enabled: bool,
        expected_route: ConnectionMode,
    ) -> Result<(IhomeAppeal, BridgeReadMeta), BridgeError> {
        let client = self.current_client()?;
        BridgeReadMode::Auto
            .online(client.ihome_set_reaction(id, reaction, enabled, expected_route))
            .await
    }
}

#[cfg(test)]
mod tests;
