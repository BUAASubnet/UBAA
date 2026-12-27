//! 校园账户命令分派。
use crate::command::args::{
    DormitoryArgs, DormitoryCommand, FinanceArgs, FinanceCommand, NetworkArgs, NetworkCommand,
    PortalArgs, PortalCommand,
};
use crate::command::execute::routed_readonly;
use crate::command::io::schema::{CliFeature, CommandOutput};
use ubaa_core::facade::RoutedResult;
use ubaa_core::facade::UbaaClient;

pub(in crate::command::execute) async fn routed_portal(
    arguments: PortalArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        PortalCommand::Profile => {
            routed_readonly(client.portal_profile().await, CliFeature::Portal)
        }
        PortalCommand::Metrics => {
            routed_readonly(client.campus_metrics().await, CliFeature::Portal)
        }
    }
}

pub(in crate::command::execute) async fn routed_network(
    arguments: NetworkArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        NetworkCommand::Usage => routed_readonly(client.network_usage().await, CliFeature::Network),
    }
}

pub(in crate::command::execute) async fn routed_finance(
    arguments: FinanceArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        FinanceCommand::Incomes => {
            routed_readonly(client.finance_incomes().await, CliFeature::Finance)
        }
        FinanceCommand::Reimbursements => routed_readonly(
            client.finance_private_reimbursements().await,
            CliFeature::Finance,
        ),
    }
}

pub(in crate::command::execute) async fn routed_dormitory(
    arguments: DormitoryArgs,
    client: &UbaaClient,
) -> RoutedResult<CommandOutput> {
    match arguments.command {
        DormitoryCommand::Info => {
            routed_readonly(client.dormitory_info().await, CliFeature::Dormitory)
        }
        DormitoryCommand::Electricity => {
            routed_readonly(client.dormitory_meters().await, CliFeature::Dormitory)
        }
    }
}
