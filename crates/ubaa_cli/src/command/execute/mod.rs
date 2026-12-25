//! CLI dispatcher 与共享结果投影。

use crate::command::io::routed_data::CliRoutedData;
use ubaa_core::facade::{Routed, RoutedResult};

use crate::command::io::schema::{CliFeature, CommandOutput};

pub(crate) mod aggregate;
mod features;
pub(crate) mod routed;

pub(in crate::command::execute) fn routed_map<T>(
    result: RoutedResult<T>,
    map: impl FnOnce(T) -> CommandOutput,
) -> RoutedResult<CommandOutput> {
    result.map(|Routed { data, resolution }| Routed {
        data: map(data),
        resolution,
    })
}

pub(in crate::command::execute) fn routed_readonly<T: Into<CliRoutedData>>(
    result: RoutedResult<T>,
    feature: CliFeature,
) -> RoutedResult<CommandOutput> {
    routed_readonly_observed(
        result.map(|Routed { data, resolution }| Routed {
            data: (data, None),
            resolution,
        }),
        feature,
    )
}

pub(in crate::command::execute) fn routed_readonly_observed<T: Into<CliRoutedData>>(
    result: RoutedResult<(T, Option<Vec<String>>)>,
    feature: CliFeature,
) -> RoutedResult<CommandOutput> {
    result.map(
        |Routed {
             data: (data, incomplete),
             resolution,
         }| Routed {
            data: CommandOutput::Readonly {
                data: Box::new(data.into()),
                route: resolution.mode,
                feature,
                incomplete,
            },
            resolution,
        },
    )
}
