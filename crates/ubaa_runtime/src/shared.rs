use std::path::Path;
use ubaa_core::facade::{
    AuthStatus, ConnectionMode, ReadonlyFeature, RoutedError, RoutedResult, SharedAccountGuard,
    UbaaClient, UbaaError,
};

/// 只接受宿主在材料事务内核实的版本和会话保留许可，不自行读取或提升权限。
/// # Errors
/// 目录非法或版本无效时返回本机冲突。
pub fn capture_account(
    directory: &Path,
    generation: u64,
    retain_session: bool,
) -> Result<SharedAccountGuard, UbaaError> {
    Ok(SharedAccountGuard::new(directory, generation)?.with_session_retention(retain_session))
}

/// 绑定前核对捕获的代次，不能用较新的本机身份接管旧请求。
/// # Errors
/// 材料事务未完成或账号已变更时拒绝绑定。
pub fn bind_account(
    client: &UbaaClient,
    guard: &SharedAccountGuard,
    username: Option<String>,
) -> Result<(), UbaaError> {
    client.activate_shared_account(guard, username)
}

/// # Errors
/// 撤销版本已过期或清理本机会话失败时返回错误。
pub async fn logout_revoked(
    client: &UbaaClient,
    guard: &SharedAccountGuard,
) -> Result<(), UbaaError> {
    struct Restore<'a> {
        client: &'a UbaaClient,
        previous: Option<SharedAccountGuard>,
    }
    impl Drop for Restore<'_> {
        fn drop(&mut self) {
            self.client.bind_shared_account(self.previous.take());
        }
    }
    let _restore = guard.with_current(|| {
        let previous = client.shared_account_guard();
        client.bind_shared_account(Some(guard.clone()));
        Restore { client, previous }
    })?;
    client.logout().await
}

/// 检查操作开始时保存的守卫。未登录的显式认证没有旧账号。
/// # Errors
/// 原账号已撤销时不得交付该操作的结果。
pub fn check_delivery(scope: Option<&SharedAccountGuard>) -> Result<(), UbaaError> {
    scope.map_or(Ok(()), SharedAccountGuard::check)
}

fn can_restore(scope: Option<&SharedAccountGuard>) -> bool {
    scope.is_some_and(|guard| guard.retains_session() && guard.check().is_ok())
}

/// 宿主取钥前核实持久许可。Core 的一次性请求通道负责消费或拒绝同一编号。
#[must_use]
pub fn permit_credential(client: &UbaaClient, id: u64) -> bool {
    if !client.pending_l0b_requests().contains(&id) {
        return false;
    }
    if can_restore(client.shared_account_guard().as_ref()) {
        return true;
    }
    let _ = client.decline_l0b_credential(id);
    false
}

/// 只有明确可重复的读取才指定认证目标。路线始终由 Core 解析。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum RecoveryTarget {
    Bhpan,
    User,
    Portal,
    Network,
    Finance,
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
        } else if error.error.permits_primary_reauth() {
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
pub async fn read<T>(
    client: &UbaaClient,
    target: Option<RecoveryTarget>,
    mut attempt: impl ReadAttempt<T>,
) -> RoutedResult<T> {
    let scope = client.shared_account_guard();
    let mut result = attempt.run().await;
    if let Some(target) = target
        && let Some(reason) = result.as_ref().err().and_then(ReadFailure::classify)
        && can_restore(scope.as_ref())
        && client.l0_cooldown_reason().is_none()
    {
        let recovered = match reason {
            ReadFailure::SharedStateChanged => Box::pin(client.auth_status()).await.is_ok(),
            ReadFailure::AuthExpired(_) => Box::pin(recover_target(client, target)).await.is_ok(),
        };
        if recovered && check_delivery(scope.as_ref()).is_ok() {
            result = attempt.run().await;
        }
    }
    check_delivery(scope.as_ref()).map_err(|error| RoutedError {
        error,
        resolution: match &result {
            Ok(value) => Some(value.resolution),
            Err(failure) => failure.resolution,
        },
    })?;
    result
}

async fn recover_target(client: &UbaaClient, target: RecoveryTarget) -> RoutedResult<AuthStatus> {
    let feature = match target {
        RecoveryTarget::Bhpan => return client.recover_bhpan_session().await,
        RecoveryTarget::User => return client.recover_user_session().await,
        RecoveryTarget::Portal => ReadonlyFeature::Portal,
        RecoveryTarget::Network => ReadonlyFeature::Network,
        RecoveryTarget::Finance => ReadonlyFeature::Finance,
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
    };
    client.recover_required_session(feature).await
}
