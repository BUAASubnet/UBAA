use super::super::lock_unpoisoned;
use super::{CommandBackend, core, routed_bridge_error};
use futures_util::FutureExt;

pub(super) async fn execute(
    backend: &mut CommandBackend<'_>,
    args: &ubaa_command::BhpanArgs,
    input: &ubaa_command::bhpan::BhpanPreparedInput,
) -> core::RoutedResult<ubaa_command::bhpan::BhpanOutput> {
    let client = backend
        .client
        .current_client()
        .map_err(routed_bridge_error)?;
    let resolution = client.resolve_bhpan_route()?.resolution;
    if let Some(command) = backend.command {
        command.control.check().map_err(|_| core::RoutedError {
            error: super::internal_error("命令已停止"),
            resolution: Some(resolution),
        })?;
    }
    let controlled;
    let input = if args.command.is_transfer() {
        let transfer = core::bhpan::BhpanTransfer::new();
        if let Some(command) = backend.command {
            *lock_unpoisoned(&command.transfer) = Some(transfer.clone());
        }
        controlled = input.with_transfer(transfer);
        &controlled
    } else {
        input
    };
    std::panic::AssertUnwindSafe(ubaa_command::bhpan::execute_bhpan(&client, args, input))
        .catch_unwind()
        .await
        .unwrap_or_else(|_| {
            Err(core::RoutedError {
                error: super::internal_error("云盘操作未取得可确认结果"),
                resolution: Some(resolution),
            })
        })
}
