use super::{
    CommandClass, CommandControl, PreparedCommand, ResultHandle, attempt, execute_attempt,
};
use crate::command::RoutedCliBackend;
use crate::command::io::schema::CommandOutput;
use ubaa_core::facade::{RoutedResult, UbaaClient};

struct CommandRead<'a, B> {
    prepared: &'a PreparedCommand,
    backend: &'a mut B,
}
impl<B: RoutedCliBackend + Send> ubaa_core::facade::ReadAttempt<CommandOutput>
    for CommandRead<'_, B>
{
    async fn run(&mut self) -> RoutedResult<CommandOutput> {
        attempt::run_prepared(self.prepared, self.backend).await
    }
}

/// 使用同一客户端、输入快照和期限执行学校命令，只返回最终交付结果。
/// 只读命令的认证恢复和跨进程状态检查共用一次补跑机会，写入在首次尝试后结束。
pub async fn execute_school_command<B: RoutedCliBackend + Send>(
    prepared: &PreparedCommand,
    backend: &mut B,
    client: &UbaaClient,
    control: &CommandControl,
) -> ResultHandle {
    let requirements = prepared.plan.requirements();
    if requirements.class != CommandClass::Readonly {
        return execute_attempt(prepared, backend, control)
            .await
            .into_result();
    }
    let read = ubaa_core::facade::read_with_recovery(
        client,
        requirements.recovery_target,
        CommandRead { prepared, backend },
    );
    attempt::outcome(prepared, control.run(Box::pin(read)).await).into_result()
}
