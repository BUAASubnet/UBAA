use super::{
    CommandClass, CommandControl, PreparedCommand, ResultHandle, attempt, execute_attempt,
};
use std::sync::Mutex;
use ubaa_core::facade::{UbaaClient, bhpan::BhpanTransfer, read_with_recovery};

/// 使用同一客户端、输入快照和期限执行学校命令，只返回最终交付结果。
/// 只读命令的认证恢复和跨进程状态检查共用一次补跑机会，写入在首次尝试后结束。
pub async fn execute_school_command(
    prepared: &PreparedCommand,
    client: &UbaaClient,
    control: &CommandControl,
    transfer: &Mutex<Option<BhpanTransfer>>,
) -> ResultHandle {
    let requirements = prepared.plan.requirements();
    if requirements.class != CommandClass::Readonly {
        return execute_attempt(prepared, client, control, transfer)
            .await
            .into_result();
    }
    let read = read_with_recovery(client, requirements.recovery_target, || {
        attempt::run_prepared(prepared, client, control, transfer)
    });
    attempt::outcome(prepared, control.run(Box::pin(read)).await).into_result()
}
