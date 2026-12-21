//! 研讨室预约 handler。

use crate::command::io::schema::CliFeature;
use ubaa_core::facade::{CgyyCancelOrderRequest, RoutedError, RoutedResult};

use crate::command::args::{CgyyArgs, CgyyCommand};
use crate::command::execute::routed_readonly;
use crate::command::io::input::{invalid_input, read_cgyy_request_stdin};
use crate::command::io::schema::CommandOutput;
use ubaa_core::facade::UbaaClient;

pub(in crate::command::execute) async fn run_routed_cgyy(
    arguments: CgyyArgs,
    client: &UbaaClient,
    input: &mut impl std::io::BufRead,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        CgyyCommand::Sites => routed_readonly(client.cgyy_sites().await, CliFeature::Cgyy),
        CgyyCommand::Purposes => {
            routed_readonly(client.cgyy_purpose_types().await, CliFeature::Cgyy)
        }
        CgyyCommand::Day { site_id, date } => {
            routed_readonly(client.cgyy_day_info(site_id, &date).await, CliFeature::Cgyy)
        }
        CgyyCommand::Orders { page, size } => {
            routed_readonly(client.cgyy_orders(page, size).await, CliFeature::Cgyy)
        }
        CgyyCommand::Detail { id } => {
            routed_readonly(client.cgyy_order_detail(id).await, CliFeature::Cgyy)
        }
        CgyyCommand::LockCode => routed_readonly(client.cgyy_lock_code().await, CliFeature::Cgyy),
        CgyyCommand::Cancel { id, confirm_write } => {
            if !confirm_write {
                return Err(RoutedError {
                    error: invalid_input("取消预约是写操作，必须显式指定 --confirm-write"),
                    resolution: None,
                });
            }
            let result = client
                .cgyy_cancel_order(CgyyCancelOrderRequest { order_id: id })
                .await;
            routed_readonly(result, CliFeature::Cgyy)
        }
        CgyyCommand::Submit {
            request_stdin,
            confirm_write,
        } => {
            if !confirm_write {
                return Err(RoutedError {
                    error: invalid_input("预约是写操作，必须显式指定 --confirm-write"),
                    resolution: None,
                });
            }
            if !request_stdin {
                return Err(RoutedError {
                    error: invalid_input("预约请求含敏感字段，必须显式指定 --request-stdin"),
                    resolution: None,
                });
            }
            let request = read_cgyy_request_stdin(input).map_err(|error| RoutedError {
                error,
                resolution: None,
            })?;
            let result = client.cgyy_submit_reservation(request).await;
            routed_readonly(result, CliFeature::Cgyy)
        }
    }
}
