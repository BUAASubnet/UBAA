//! 在实际业务路线核对当前账号，认证成功的结果随该路线的会话代次失效。
use super::{ConnectionMode, Result, UbaaClient, UbaaError};
use crate::error::AuthReason;

impl UbaaClient {
    pub(in crate::facade) fn expected_route_owner(&self) -> Option<String> {
        let expected = self
            .shared_account_guard()
            .and_then(|guard| guard.account_identity().map(str::to_owned))
            .or_else(|| {
                self.repository
                    .expected_identity()
                    .map(|name| name.to_string())
            })
            .or_else(|| self.known_account_username())?;
        [&self.direct_state, &self.webvpn_state]
            .into_iter()
            .find(|state| state.verified_owner_matches(&expected) == Some(true))
            .and_then(|state| state.account_name())
            .or(Some(expected))
    }

    pub(in crate::facade) async fn read_on_verified_route_for<T>(
        &self,
        route: ConnectionMode,
        expected: Option<&str>,
        read: impl std::future::Future<Output = Result<T>>,
    ) -> Result<T> {
        Box::pin(self.ensure_route_owner(route)).await?;
        if let Some(expected) = expected {
            Box::pin(self.ensure_route_owner_for(route, expected)).await?;
        }
        let state = self.state_for(route);
        let revision = state.current_session_revision();
        let generation = state.authentication_generation();
        if let Some(expected) = expected
            && !state
                .account_name()
                .is_some_and(|owner| owner.eq_ignore_ascii_case(expected))
        {
            return Err(
                UbaaError::authentication_required("执行路线的学工号与缓存归属不一致")
                    .with_auth_reason(AuthReason::IdentityMismatch),
            );
        }
        let mut result = read.await;
        if let Err(error) = &mut result {
            error.record_invalid_session((revision, generation));
        } else if state.authentication_generation() != generation {
            return Err(UbaaError::replaced_session());
        }
        result
    }

    pub(in crate::facade) async fn ensure_route_owner(&self, route: ConnectionMode) -> Result<()> {
        let bound = self.expected_route_owner();
        if let Some(owner) = crate::facade::operation_control::command_route_owner() {
            self.ensure_route_owner_for(route, &owner).await?;
            if bound.as_ref().is_some_and(|expected| {
                self.state_for(route).verified_owner_matches(expected) != Some(true)
            }) {
                return Err(
                    UbaaError::authentication_required("执行路线与本机账号绑定不一致")
                        .with_auth_reason(AuthReason::IdentityMismatch),
                );
            }
            return Ok(());
        }
        if let Some(expected) = bound {
            self.ensure_route_owner_for(route, &expected).await?;
        }
        Ok(())
    }

    pub(in crate::facade) async fn ensure_route_owner_for(
        &self,
        route: ConnectionMode,
        expected: &str,
    ) -> Result<()> {
        let state = self.state_for(route);
        if state.verified_owner_matches(expected) == Some(true) {
            return Ok(());
        }
        let gate = self.auth_tree.l1_gate(route);
        let mut workflow = gate.workflow.lock().await;
        let mut rt = self.runtime_for(route);
        match state.verified_owner_matches(expected) {
            Some(true) => return Ok(()),
            Some(false) => (),
            None => {
                crate::features::user::auth_status_for(
                    &mut rt,
                    &mut || workflow.clear(),
                    Some(expected),
                )
                .await?;
                rt.check_authentication_scope()?;
                state.hydrate_verified_business_sessions();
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
