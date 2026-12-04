use super::super::lock_unpoisoned;
use super::{CommandBackend, core, disposed_error, routed_bridge_error};
use futures_util::FutureExt;
use std::sync::{Arc, atomic::Ordering};

pub(super) async fn execute(
    backend: &mut CommandBackend<'_>,
    args: &ubaa_command::BhpanArgs,
    input: &ubaa_command::bhpan::BhpanPreparedInput,
) -> core::RoutedResult<ubaa_command::bhpan::BhpanOutput> {
    let mut guard = backend
        .client
        .inner
        .lane(crate::api::read_pool::PrimaryLane::Bhpan)
        .await
        .map_err(routed_bridge_error)?;
    if backend.client.is_disposed.load(Ordering::SeqCst) {
        return Err(routed_bridge_error(disposed_error()));
    }
    let client = guard
        .as_mut()
        .ok_or_else(|| routed_bridge_error(disposed_error()))?;
    let resolution = client.resolve_bhpan_route()?.resolution;
    let observation = Arc::new(client.observe_write_boundary());
    if let Some(command) = backend.command {
        command.control.check().map_err(|_| core::RoutedError {
            error: super::internal_error("命令已停止"),
            resolution: Some(resolution),
        })?;
        *lock_unpoisoned(&command.sent) = Some((observation.clone(), resolution));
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
    std::panic::AssertUnwindSafe(ubaa_command::bhpan::execute_bhpan(client, args, input))
        .catch_unwind()
        .await
        .unwrap_or_else(|_| {
            Err(core::RoutedError {
                error: core::UbaaError::new(
                    if observation.may_have_been_sent() {
                        core::ErrorCode::OutcomeUnknown
                    } else {
                        core::ErrorCode::InternalError
                    },
                    core::ErrorKind::Internal,
                    false,
                    "云盘操作未取得可确认结果，请先只读核对",
                ),
                resolution: Some(resolution),
            })
        })
}
