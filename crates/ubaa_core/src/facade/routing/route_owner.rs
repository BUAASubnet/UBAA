//! 在实际业务路线核对当前账号，认证成功的结果随该路线的会话代次失效。
use super::{ConnectionMode, Result, UbaaClient, UbaaError};
use crate::error::AuthReason;
use crate::runtime::session_state::RouteSessionState;

impl UbaaClient {
    pub(in crate::facade) fn hydrate_verified_route(&self, state: &RouteSessionState) {
        if let Some(account) = state.account_name()
            && self
                .shared_account_guard()
                .as_ref()
                .is_none_or(crate::facade::SharedAccountGuard::retains_session)
        {
            state.hydrate_business_sessions(&account);
        }
    }

    pub(in crate::facade) fn expected_route_owner(&self) -> Option<String> {
        self.shared_account_guard()
            .and_then(|guard| guard.account_identity().map(str::to_owned))
            .or_else(|| {
                self.repository
                    .expected_identity()
                    .map(|name| name.to_string())
            })
            .or_else(|| self.known_account_username())
    }

    pub(in crate::facade) async fn read_on_verified_route<T>(
        &self,
        route: ConnectionMode,
        read: impl std::future::Future<Output = Result<T>>,
    ) -> Result<T> {
        Box::pin(self.ensure_route_owner(route)).await?;
        let state = self.state_for(route);
        let generation = state.authentication_generation();
        let data = read.await?;
        if state.authentication_generation() != generation {
            return Err(UbaaError::replaced_session());
        }
        Ok(data)
    }

    pub(in crate::facade) async fn ensure_route_owner(&self, route: ConnectionMode) -> Result<()> {
        let Some(expected) = self.expected_route_owner() else {
            return Ok(());
        };
        let state = self.state_for(route);
        if state.verified_owner_matches(&expected) == Some(true) {
            return Ok(());
        }
        let gate = self.auth_tree.l1_gate(route);
        let mut workflow = gate.workflow.lock().await;
        let mut rt = self.runtime_for(route);
        match state.verified_owner_matches(&expected) {
            Some(true) => return Ok(()),
            Some(false) => (),
            None => {
                crate::features::user::auth_status_for(
                    &mut rt,
                    &mut || workflow.clear(),
                    Some(&expected),
                )
                .await?;
                rt.check_authentication_scope()?;
                self.hydrate_verified_route(state);
                return Ok(());
            }
        }
        rt.clear_with(|| workflow.clear())?;
        Err(
            UbaaError::authentication_required("执行路线的 SSO 身份与当前账号不一致")
                .with_auth_reason(AuthReason::IdentityMismatch),
        )
    }
}
