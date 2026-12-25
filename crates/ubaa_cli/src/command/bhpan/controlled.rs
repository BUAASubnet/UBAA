use crate::command::io::input::internal_error;
use futures_util::FutureExt;
use ubaa_core::facade as core;

pub(crate) async fn execute(
    client: &core::UbaaClient,
    control: &crate::command::CommandControl,
    slot: &std::sync::Mutex<Option<core::bhpan::BhpanTransfer>>,
    args: &crate::command::BhpanArgs,
    input: &crate::command::bhpan::BhpanPreparedInput,
) -> core::RoutedResult<crate::command::bhpan::BhpanOutput> {
    let resolution = client.resolve_bhpan_route()?.resolution;
    control.check().map_err(|_| core::RoutedError {
        error: internal_error("命令已停止"),
        resolution: Some(resolution),
    })?;
    let controlled;
    let input = if args.command.is_transfer() {
        let transfer = core::bhpan::BhpanTransfer::new();
        *slot
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner) = Some(transfer.clone());
        controlled = input.with_transfer(transfer);
        &controlled
    } else {
        input
    };
    std::panic::AssertUnwindSafe(crate::command::bhpan::execute_bhpan(client, args, input))
        .catch_unwind()
        .await
        .unwrap_or_else(|_| {
            Err(core::RoutedError {
                error: internal_error("云盘操作未取得可确认结果"),
                resolution: Some(resolution),
            })
        })
}
