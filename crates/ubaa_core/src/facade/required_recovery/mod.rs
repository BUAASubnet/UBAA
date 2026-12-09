//! 在所需路线恢复期间安装控制范围，并负责中断收尾（全部 `&self`）。
mod batch;
pub(super) use batch::ReadRecoveryBatch;

use super::auth::RequiredLoginKind;
use super::{
    AuthStatus, CallerPinned, ConnectionMode, LoginInput, ReadonlyFeature, RequiredRecoveryControl,
    RequiredRecoveryOperation, RoutedResult, UbaaClient, UserProfile,
};
use crate::error::Result;

impl UbaaClient {
    /// 重新检测当前网络并核验所需连接；Auto 校外准备 `WebVPN` 会话。
    /// # Errors
    /// 缺少会话、认证或所有权失败保留实际需要的路线。
    pub async fn recover_connection_session(&self) -> RoutedResult<AuthStatus> {
        self.check_school_requests()
            .map_err(|error| super::RoutedError {
                error: error.for_facade(),
                resolution: None,
            })?;
        if !self.network.changing() {
            self.routing.invalidate_probe();
        }
        self.invalidate_read_recovery_batch();
        let resolved = self
            .resolve_operation(super::types::Operation::ConnectionRecovery)
            .await;
        self.recover_session_for_resolution(resolved).await
    }

    /// 在当前恢复控制范围内重新检测网络并核验所需连接。
    /// # Errors
    /// 取消、期限、会话或认证失败保留原分类。
    pub async fn recover_connection_session_controlled(
        &self,
        operation: RequiredRecoveryOperation,
    ) -> RoutedResult<AuthStatus> {
        self.recover_operation_session_controlled(
            super::types::Operation::ConnectionRecovery,
            operation,
        )
        .await
    }

    /// 校验云盘所需会话，先执行云盘专用路线能力判断。
    /// # Errors
    /// 未支持路线、认证、取消或期限错误保留实际路线。
    pub async fn recover_bhpan_session_controlled(
        &self,
        operation: RequiredRecoveryOperation,
    ) -> RoutedResult<AuthStatus> {
        self.recover_operation_session_controlled(super::types::Operation::Bhpan, operation)
            .await
    }

    /// 在云盘专用路线能力通过后读取学校身份。
    /// # Errors
    /// 未支持路线或认证失败时保留原错误。
    pub async fn recover_bhpan_session(&self) -> RoutedResult<AuthStatus> {
        let resolved = self.resolve_operation(super::types::Operation::Bhpan).await;
        self.recover_session_for_resolution(resolved).await
    }

    /// 在单次控制范围内校验任务所需路线。
    /// # Errors
    /// 原校验错误、取消及期限到达均返回带已知路线的安全错误。
    pub async fn recover_required_session_controlled(
        &self,
        feature: ReadonlyFeature,
        operation: RequiredRecoveryOperation,
    ) -> RoutedResult<AuthStatus> {
        self.recover_operation_session_controlled(
            super::types::Operation::Feature(feature),
            operation,
        )
        .await
    }

    /// 按用户资料操作解析路线，在相同控制范围内校验会话。
    /// # Errors
    /// 保留用户路线解析、认证、取消与期限错误。
    pub async fn recover_user_session_controlled(
        &self,
        operation: RequiredRecoveryOperation,
    ) -> RoutedResult<AuthStatus> {
        self.recover_operation_session_controlled(super::types::Operation::User, operation)
            .await
    }

    /// 校验用户资料所需路线，不提交密码。
    /// # Errors
    /// 路线不可用或会话过期时保留原错误。
    pub async fn recover_user_session(&self) -> RoutedResult<AuthStatus> {
        let resolved = self
            .resolve_recovery_operation(super::types::Operation::User)
            .await;
        self.recover_session_for_resolution(resolved).await
    }

    async fn recover_operation_session_controlled(
        &self,
        target: super::types::Operation,
        operation: RequiredRecoveryOperation,
    ) -> RoutedResult<AuthStatus> {
        self.check_school_requests()
            .map_err(|error| super::RoutedError {
                error: error.for_facade(),
                resolution: None,
            })?;
        let control = operation.control;
        control.check().map_err(|error| super::RoutedError {
            error,
            resolution: None,
        })?;
        if matches!(target, super::types::Operation::ConnectionRecovery) {
            if !self.network.changing() {
                self.routing.invalidate_probe();
            }
            self.invalidate_read_recovery_batch();
        }
        let resolved = self.resolve_recovery_operation(target).await;
        let known_resolution = match &resolved {
            Ok(resolution) => Some(*resolution),
            Err(error) => error.resolution,
        };
        control.check().map_err(|error| super::RoutedError {
            error,
            resolution: known_resolution,
        })?;
        let Some(resolution) = known_resolution else {
            return Err(resolved.expect_err("缺少解析路线时必须保留原错误"));
        };
        let mut scope = InstalledRecovery::new(self, resolution.mode, control.clone());
        let result = tokio::select! {
            biased;
            error = control.interrupted() => Err(super::RoutedError { error, resolution: Some(resolution) }),
            result = scope.client.recover_session_for_resolution_with_control(resolved, Some(&control)) => result,
        };
        let result = control
            .check()
            .map_err(|error| super::RoutedError {
                error,
                resolution: Some(resolution),
            })
            .and(result);
        scope.completed = control.interruption_reason().is_none();
        result
    }

    /// 在单次控制范围内只登录明确指定的路线。
    /// # Errors
    /// 图像验证码统一拒绝最多自动尝试三次；其它认证错误不重放凭据或注销共享会话。
    pub async fn login_required_route_controlled(
        &self,
        route: ConnectionMode,
        input: LoginInput,
        operation: RequiredRecoveryOperation,
    ) -> Result<CallerPinned<UserProfile>> {
        let control = operation.control;
        control.check()?;
        let mut scope = InstalledRecovery::new(self, route, control.clone());
        let result = tokio::select! {
            biased;
            error = control.interrupted() => Err(error),
            result = scope.client.login_required_route_with_kind_and_control(
                route,
                input,
                RequiredLoginKind::BoundRecovery,
                Some(&control),
            ) => result,
        };
        let result = control.check().and(result);
        scope.completed = control.interruption_reason().is_none();
        result
    }
}

struct InstalledRecovery<'a> {
    client: &'a UbaaClient,
    route: ConnectionMode,
    completed: bool,
}

impl<'a> InstalledRecovery<'a> {
    fn new(
        client: &'a UbaaClient,
        route: ConnectionMode,
        _control: RequiredRecoveryControl,
    ) -> Self {
        Self {
            client,
            route,
            completed: false,
        }
    }
}

impl Drop for InstalledRecovery<'_> {
    fn drop(&mut self) {
        if !self.completed {
            if let Err(error) = self.client.guard_latest_session_ownership() {
                tracing::debug!(code = ?error.code, kind = ?error.kind, "恢复中断收尾的会话所有权检查失败");
            }
            *self
                .client
                .verified_login
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
            *self
                .client
                .verified_login_generations
                .write()
                .unwrap_or_else(std::sync::PoisonError::into_inner) = None;
            if let Ok(mut workflow) = self
                .client
                .auth_tree
                .l1_gate(self.route)
                .workflow
                .try_lock()
            {
                workflow.clear();
            }
            self.client.state_for(self.route).feature_state.clear();
        }
    }
}

#[cfg(all(test, feature = "test-contract"))]
mod tests;
