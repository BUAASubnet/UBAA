//! 本机复核只读原业务对象，不发放写入许可。
use super::{BridgeCgyyReservationTarget, methods::ensure_caller_pinned_route};
use crate::api::{
    campus::{BridgeLibraryLoan, BridgeLibraryLoans},
    client::{
        BridgeClient, BridgeConnectionMode, BridgeError, BridgeRouteDecision, catch_panic,
        map_route,
    },
    write::{BridgeCgyySubmitReservationRequest, validation},
};

#[derive(Debug)]
pub struct BridgeCallerPinnedLibraryLoans {
    pub data: BridgeLibraryLoans,
    pub pinned_route: BridgeConnectionMode,
}

pub struct BridgeLibraryLoanPreflight {
    pub data: BridgeLibraryLoan,
    pub route: BridgeRouteDecision,
}

pub struct BridgeCgyyReservationPreflight {
    pub venue_site_id: i32,
    pub reservation_date: String,
    pub targets: Vec<BridgeCgyyReservationTarget>,
    pub route: BridgeRouteDecision,
}

impl BridgeClient {
    /// # Errors
    /// 非直连、原会话已撤销、响应无效或返回路线不符。
    pub async fn library_loans_on_route(
        &self,
        route: BridgeConnectionMode,
    ) -> Result<BridgeCallerPinnedLibraryLoans, BridgeError> {
        let (data, pinned_route) = self
            .execute_caller_pinned_read(
                move |client| {
                    Box::pin(async move { client.library_loans_on_route(route.into()).await })
                },
                BridgeLibraryLoans::from,
            )
            .await?;
        ensure_caller_pinned_route(route, pinned_route)?;
        Ok(BridgeCallerPinnedLibraryLoans { data, pinned_route })
    }

    /// # Errors
    /// 借阅身份、资格或当前路线无效。
    pub async fn preflight_library_loan_renew(
        &self,
        loan_id: String,
    ) -> Result<BridgeLibraryLoanPreflight, BridgeError> {
        let client = self.current_client()?;
        catch_panic(async move {
            let result = client
                .preflight_library_loan_renew(&loan_id)
                .await
                .map_err(BridgeError::from_routed)?;
            Ok(BridgeLibraryLoanPreflight {
                data: result.data.into(),
                route: map_route(result.resolution),
            })
        })
        .await
    }

    /// # Errors
    /// 表单不完整、时段或资格已变化，或当前路线不可用。
    pub async fn preflight_cgyy_reservation(
        &self,
        request: BridgeCgyySubmitReservationRequest,
    ) -> Result<BridgeCgyyReservationPreflight, BridgeError> {
        let request = validation::validate_cgyy_submit(&request)?;
        let client = self.current_client()?;
        catch_panic(async move {
            let result = client
                .preflight_cgyy_reservation(&request)
                .await
                .map_err(BridgeError::from_routed)?;
            Ok(BridgeCgyyReservationPreflight {
                venue_site_id: result.data.venue_site_id,
                reservation_date: result.data.reservation_date,
                targets: result.data.targets.into_iter().map(Into::into).collect(),
                route: map_route(result.resolution),
            })
        })
        .await
    }
}
