//! 图书馆 handler。

use crate::command::io::schema::CliFeature;
use ubaa_core::facade::{LibBookCancelRequest, LibBookReserveRequest};
use ubaa_core::facade::{RoutedError, RoutedResult};

use crate::command::args::{LibBookArgs, LibBookCommand};
use crate::command::execute::routed_readonly;
use crate::command::io::input::invalid_input;
use crate::command::io::schema::CommandOutput;
use ubaa_core::facade::UbaaClient;

pub(in crate::command::execute) async fn run_routed_libbook(
    arguments: LibBookArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        LibBookCommand::Libraries { day } => {
            routed_readonly(client.libbook_libraries(&day).await, CliFeature::LibBook)
        }
        LibBookCommand::Areas {
            premises_id,
            storey_id,
            day,
        } => routed_readonly(
            client
                .libbook_areas(&premises_id, storey_id.as_deref(), &day)
                .await,
            CliFeature::LibBook,
        ),
        LibBookCommand::AreaDetail { area_id } => routed_readonly(
            client.libbook_area_detail(&area_id).await,
            CliFeature::LibBook,
        ),
        LibBookCommand::Seats {
            area_id,
            day,
            start_time,
            end_time,
        } => routed_readonly(
            client
                .libbook_seats(&area_id, &day, &start_time, &end_time)
                .await,
            CliFeature::LibBook,
        ),
        LibBookCommand::Bookings { page, limit } => routed_readonly(
            client.libbook_bookings(page, limit).await,
            CliFeature::LibBook,
        ),
        LibBookCommand::Reserve {
            area_id,
            seat_id,
            day,
            segment,
            start_time,
            end_time,
            confirm_write,
        } => {
            if !confirm_write {
                return Err(RoutedError {
                    error: invalid_input("预约是写操作，必须显式指定 --confirm-write"),
                    resolution: None,
                });
            }
            let request = LibBookReserveRequest {
                area_id,
                seat_id,
                day,
                segment,
                start_time,
                end_time,
            };
            routed_readonly(client.libbook_reserve(request).await, CliFeature::LibBook)
        }
        LibBookCommand::Cancel {
            booking_id,
            page,
            limit,
            confirm_write,
        } => {
            if !confirm_write {
                return Err(RoutedError {
                    error: invalid_input("取消预约是写操作，必须显式指定 --confirm-write"),
                    resolution: None,
                });
            }
            let result = client
                .libbook_cancel_booking(LibBookCancelRequest {
                    booking_id,
                    page,
                    limit,
                })
                .await;
            routed_readonly(result, CliFeature::LibBook)
        }
    }
}
