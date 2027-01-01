use super::{
    AccountFence, AuthStatus, ConnectionMode, LoginOutcome, LoginReadiness, ReadonlyFeature,
    RouteLoginResult, RouteLoginState, RoutedError, RoutedResult, UbaaClient,
};

/// 只有明确可重复的读取才指定认证目标。路线始终由 Core 解析。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum RecoveryTarget {
    Bhpan,
    User,
    Portal,
    Network,
    Finance,
    Dormitory,
    HealthCloud,
    Ihome,
    Schedule,
    Exam,
    Grades,
    Classroom,
    Spoc,
    SpocClassroom,
    Judge,
    Signin,
    LibBook,
    Library,
    Bykc,
    Cgyy,
    Ygdk,
    Evaluation,
    Repair,
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum ReadFailure {
    AuthExpired(ConnectionMode),
    SharedStateChanged,
}
impl ReadFailure {
    /// 无路线的认证错误、网络异常及业务错误均不触发补跑。
    #[must_use]
    pub fn classify(error: &RoutedError) -> Option<Self> {
        if error.error.is_session_conflict() || error.error.is_shared_account_conflict() {
            Some(Self::SharedStateChanged)
        } else if !error.error.is_primary_reauth_exhausted() && error.error.permits_primary_reauth()
        {
            error.resolution.map(|r| Self::AuthExpired(r.mode))
        } else {
            None
        }
    }
}

/// 一次完整读取。命令再次执行时借用同一个后端，GUI 则直接使用原客户端。
pub trait ReadAttempt<T>: Send {
    fn run(&mut self) -> impl Future<Output = RoutedResult<T>> + Send;
}

impl<T, F, Fut> ReadAttempt<T> for F
where
    F: FnMut() -> Fut + Send,
    Fut: Future<Output = RoutedResult<T>> + Send,
{
    fn run(&mut self) -> impl Future<Output = RoutedResult<T>> + Send {
        self()
    }
}

/// 固定原账号，认证过期与同号会话变化共享一次完整补跑机会。
/// 未指定目标时只做交付检查，不重放下载、挑战或指定路线的操作。
/// # Errors
/// 恢复失败保留首个业务错误。账号撤销时丢弃结果，保留已知路线。
pub async fn read_with_recovery<T>(
    client: &UbaaClient,
    target: Option<RecoveryTarget>,
    mut attempt: impl ReadAttempt<T>,
) -> RoutedResult<T> {
    let scope = client.account_fence();
    let mut result = attempt.run().await;
    if let Some(target) = target
        && let Some(reason) = result.as_ref().err().and_then(ReadFailure::classify)
        && scope.as_ref().is_some_and(AccountFence::can_restore)
        && client.l0_cooldown_reason().is_none()
    {
        let recovered = match reason {
            ReadFailure::SharedStateChanged => {
                Box::pin(client.auth_status()).await.ok().map(|_| false)
            }
            ReadFailure::AuthExpired(_) => Box::pin(recover_target(client, target))
                .await
                .ok()
                .map(|r| r.resolution.auth_recovered),
        };
        if let Some(refreshed) = recovered
            && AccountFence::check_delivery(scope.as_ref()).is_ok()
        {
            let previous = result.err().and_then(|failure| failure.resolution);
            result = attempt.run().await;
            let resolution = match &mut result {
                Ok(value) => Some(&mut value.resolution),
                Err(failure) => failure.resolution.as_mut(),
            };
            if let Some(route) = resolution {
                route.auth_recovered |= refreshed || previous.is_some_and(|r| r.auth_recovered);
                route.switched_fallback |= previous.is_some_and(|r| r.switched_fallback);
            }
        }
    }
    AccountFence::check_delivery(scope.as_ref()).map_err(|error| RoutedError {
        error,
        resolution: match &result {
            Ok(value) => Some(value.resolution),
            Err(failure) => failure.resolution,
        },
    })?;
    result
}

async fn recover_target(client: &UbaaClient, target: RecoveryTarget) -> RoutedResult<AuthStatus> {
    let resolved = resolve_read_target(client, target).await;
    client.recover_session_for_resolution(resolved).await
}

impl UbaaClient {
    /// 仅核验目标路线的现有会话，不登录、不触发业务请求。缺少会话或明确过期时返回 `None`。
    /// 结果与单路补验一致，未检查的另一路没有错误信息，也不声明就绪。
    ///
    /// # Errors
    /// 选路、身份、会话所有权或网络异常时保留原始错误，不能据此提交密码。
    pub async fn auth_status_for_read(
        &self,
        target: RecoveryTarget,
    ) -> crate::error::Result<Option<LoginOutcome>> {
        let required = resolve_read_target(self, target)
            .await
            .map_err(|e| e.error)?
            .mode;
        let checked = self.auth_status_route(required).await;
        self.guard_latest_session_ownership()?;
        let status = match checked {
            Ok(status) => status,
            Err(error) if error.permits_primary_reauth() => return Ok(None),
            Err(error) => return Err(error),
        };
        Ok(Some(LoginOutcome {
            readiness: LoginReadiness::Partial,
            routes: [ConnectionMode::Direct, ConnectionMode::WebVpn].map(|route| {
                RouteLoginResult {
                    route,
                    state: if route == required {
                        RouteLoginState::Ready
                    } else {
                        RouteLoginState::Failed
                    },
                    error: None,
                }
            }),
            profile: Some(status.user),
        }))
    }
}

// 交互补验和自动恢复必须使用同一业务目标与选路方式。
pub(super) async fn resolve_read_target(
    client: &UbaaClient,
    target: RecoveryTarget,
) -> std::result::Result<super::RouteResolution, RoutedError> {
    use super::types::Operation;
    let feature = match target {
        RecoveryTarget::Bhpan => {
            return client
                .resolve_operation(Operation::Bhpan)
                .await
                .map(|s| s.resolution);
        }
        RecoveryTarget::User => return client.resolve_recovery_operation(Operation::User).await,
        RecoveryTarget::Portal => ReadonlyFeature::Portal,
        RecoveryTarget::Network => ReadonlyFeature::Network,
        RecoveryTarget::Finance => ReadonlyFeature::Finance,
        RecoveryTarget::Dormitory => ReadonlyFeature::Dormitory,
        RecoveryTarget::HealthCloud => ReadonlyFeature::HealthCloud,
        RecoveryTarget::Ihome => ReadonlyFeature::Ihome,
        RecoveryTarget::Schedule => ReadonlyFeature::Schedule,
        RecoveryTarget::Exam => ReadonlyFeature::Exam,
        RecoveryTarget::Grades => ReadonlyFeature::Grades,
        RecoveryTarget::Classroom => ReadonlyFeature::Classroom,
        RecoveryTarget::SpocClassroom => ReadonlyFeature::SpocClassroom,
        RecoveryTarget::Spoc => ReadonlyFeature::Spoc,
        RecoveryTarget::Judge => ReadonlyFeature::Judge,
        RecoveryTarget::Signin => ReadonlyFeature::Signin,
        RecoveryTarget::Library => ReadonlyFeature::Library,
        RecoveryTarget::LibBook => ReadonlyFeature::LibBook,
        RecoveryTarget::Bykc => ReadonlyFeature::Bykc,
        RecoveryTarget::Cgyy => ReadonlyFeature::Cgyy,
        RecoveryTarget::Ygdk => ReadonlyFeature::Ygdk,
        RecoveryTarget::Evaluation => ReadonlyFeature::Evaluation,
        RecoveryTarget::Repair => ReadonlyFeature::Repair,
    };
    client
        .resolve_recovery_operation(Operation::Feature(feature))
        .await
}
