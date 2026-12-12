use super::{
    AttemptOutcome, CommandControl, PreparedCommand, RecoveryTarget, ResultHandle, attempt,
    execute_attempt,
};
use crate::RoutedCliBackend;
use ubaa_core::facade::{AuthStatus, ReadonlyFeature, RoutedResult, UbaaClient};

/// 使用同一客户端、输入快照和期限执行学校命令，只返回最终交付结果。
/// 只读命令的认证恢复和跨进程状态检查共用一次补跑机会，写入在首次尝试后结束。
pub async fn execute_school_command<B: RoutedCliBackend + Send>(
    prepared: &PreparedCommand,
    backend: &mut B,
    client: &UbaaClient,
    control: &CommandControl,
) -> ResultHandle {
    let first = execute_attempt(prepared, backend, control).await;
    let recovered = match first {
        AttemptOutcome::Completed(result) => return result,
        AttemptOutcome::SharedStateChanged { .. } => Box::pin(control.run(client.auth_status()))
            .await
            .map(|status| status.is_ok()),
        AttemptOutcome::AuthExpired { target, .. } => {
            Box::pin(control.run(recover_target(client, target)))
                .await
                .map(|status| status.is_ok())
        }
    };
    match recovered {
        Ok(true) => execute_attempt(prepared, backend, control)
            .await
            .into_result(),
        Ok(false) => first.into_result(),
        Err(reason) => attempt::outcome(prepared, Err(reason)).into_result(),
    }
}

async fn recover_target(client: &UbaaClient, target: RecoveryTarget) -> RoutedResult<AuthStatus> {
    let feature = match target {
        RecoveryTarget::Bhpan => return client.recover_bhpan_session().await,
        RecoveryTarget::User => return client.recover_user_session().await,
        RecoveryTarget::Portal => ReadonlyFeature::Portal,
        RecoveryTarget::Network => ReadonlyFeature::Network,
        RecoveryTarget::Finance => ReadonlyFeature::Finance,
        RecoveryTarget::Ihome => ReadonlyFeature::Ihome,
        RecoveryTarget::Schedule => ReadonlyFeature::Schedule,
        RecoveryTarget::Exam => ReadonlyFeature::Exam,
        RecoveryTarget::Grades => ReadonlyFeature::Grades,
        RecoveryTarget::Classroom => ReadonlyFeature::Classroom,
        RecoveryTarget::Spoc => ReadonlyFeature::Spoc,
        RecoveryTarget::Judge => ReadonlyFeature::Judge,
        RecoveryTarget::Signin => ReadonlyFeature::Signin,
        RecoveryTarget::LibBook => ReadonlyFeature::LibBook,
        RecoveryTarget::Bykc => ReadonlyFeature::Bykc,
        RecoveryTarget::Cgyy => ReadonlyFeature::Cgyy,
        RecoveryTarget::Ygdk => ReadonlyFeature::Ygdk,
        RecoveryTarget::Evaluation => ReadonlyFeature::Evaluation,
    };
    client.recover_required_session(feature).await
}
