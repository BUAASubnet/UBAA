//! 仅重建当前已核实账号的 i 北航原生会话，不触碰已有 CAS 会话。

use std::sync::Arc;
use uuid::Uuid;

use crate::{
    domain::LoginInput,
    error::{AuthReason, Result, UbaaError},
    runtime::ClientRuntime,
};

use super::{Account, IbuaaCoordinator, NativeError, check_scope};

struct ReauthIdentity {
    revision: u64,
    existing_alias: Option<String>,
    previous_user_id: Option<u64>,
    previous_device_id: Option<Uuid>,
}

impl IbuaaCoordinator {
    /// 仅使用账号密码重建当前已核实账号的原生会话并刷新已绑定的 `TGT`。
    pub(crate) async fn reauthenticate_with_password(
        &self,
        runtime: &ClientRuntime,
        current_account: &str,
        input: &LoginInput,
    ) -> Result<()> {
        check_scope(runtime)?;
        let username = input.username.trim();
        if username.is_empty() || input.password.expose_secret().is_empty() {
            return Err(UbaaError::invalid_input("用户名和密码不能为空"));
        }
        let native = self.native.as_ref().ok_or_else(|| {
            UbaaError::authentication_required("扫码签到需要 i 北航原生会话，请重新登录后重试")
                .with_diagnostic("ibuaa_native", "native_session_unavailable")
        })?;
        let _establish = self.establish.lock().await;
        check_scope(runtime)?;

        let ReauthIdentity {
            revision,
            existing_alias,
            previous_user_id,
            previous_device_id,
        } = self.verify_reauth_identity(current_account, username)?;
        let device_id = self.resolve_device_id_for_login(previous_device_id);

        let session = login_native_for_reauth(native, runtime, input, device_id).await?;

        if previous_user_id.is_some_and(|id| id != session.ticket.device.user_id) {
            return Err(
                UbaaError::authentication_required("重认证账号与当前登录账号不匹配")
                    .with_auth_reason(AuthReason::IdentityMismatch),
            );
        }

        check_scope(runtime)?;
        crate::facade::AccountFence::check_delivery(runtime.account_fence.as_ref())?;

        let mut state = self.state.lock().expect("i 北航会话锁");
        if state.revision != revision {
            return Err(UbaaError::shared_account_conflict());
        }
        let alias = if username.eq_ignore_ascii_case(current_account) {
            existing_alias
        } else {
            Some(username.to_ascii_uppercase())
        };
        state.account = Some(Account {
            id: current_account.to_ascii_uppercase(),
            ticket: session.ticket.clone(),
            session: Some(Arc::new(session)),
            verified: true,
            alias,
        });
        self.save_bound(&mut state);
        Ok(())
    }

    fn verify_reauth_identity(
        &self,
        current_account: &str,
        username: &str,
    ) -> Result<ReauthIdentity> {
        let state = self.state.lock().expect("i 北航会话锁");
        let account_matches = username.eq_ignore_ascii_case(current_account)
            || state.account.as_ref().is_some_and(|account| {
                account.verified && account.matches(current_account) && account.matches(username)
            });
        if !account_matches {
            return Err(
                UbaaError::authentication_required("重认证账号与当前登录账号不匹配")
                    .with_auth_reason(AuthReason::IdentityMismatch),
            );
        }
        let owned = state
            .account
            .as_ref()
            .filter(|account| account.matches(current_account));
        let existing_alias = owned.and_then(|account| account.alias.clone());
        let previous_device = owned
            .map(|account| (account.ticket.device.user_id, account.ticket.device.id))
            .or_else(|| {
                self.store
                    .as_ref()
                    .zip(state.binding.as_ref())
                    .filter(|(_, binding)| binding.account.eq_ignore_ascii_case(current_account))
                    .and_then(|(store, binding)| store.load(binding).ok().flatten())
                    .map(|ticket| (ticket.device.user_id, ticket.device.id))
            });
        let (previous_user_id, previous_device_id) = match previous_device {
            Some((user_id, device_id)) => (Some(user_id), Some(device_id)),
            None => (None, None),
        };
        Ok(ReauthIdentity {
            revision: state.revision,
            existing_alias,
            previous_user_id,
            previous_device_id,
        })
    }
}

async fn login_native_for_reauth(
    native: &super::IbuaaNativeClient,
    runtime: &ClientRuntime,
    input: &LoginInput,
    device_id: Uuid,
) -> Result<super::IbuaaSession> {
    match native.login_with_password(runtime, input, device_id).await {
        Ok(session) => Ok(session),
        Err(
            NativeError::Stopped(error)
            | NativeError::Transport(error)
            | NativeError::Bridge(error),
        ) => Err(error),
        Err(NativeError::Rejected(_)) => Err(UbaaError::authentication_required(
            "i 北航原生重新认证未通过，请重新登录后再扫码",
        )
        .with_diagnostic("ibuaa_native", "native_reauth_rejected")),
        Err(
            error @ (NativeError::Invalid
            | NativeError::UnsupportedIntegrity
            | NativeError::TicketUnavailable),
        ) => Err(error.into_error()),
    }
}
