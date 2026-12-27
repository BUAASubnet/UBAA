//! Core 聚合路由 dispatcher。

use crate::command::io::schema::CliFeature;
use ubaa_core::facade::RoutedError;

use crate::command::args::{Cli, Command, UserArgs, UserCommand};
use crate::command::io::human::redacted_profile;
use crate::command::io::input::invalid_input;
use crate::command::io::schema::CommandOutput;
use ubaa_core::facade::UbaaClient;

use super::features::academic::{
    run_routed_classroom, run_routed_exam, run_routed_grades, run_routed_schedule,
};
use super::features::assignments::{run_routed_judge, run_routed_signin, run_routed_spoc};
use super::features::bykc::run_routed_bykc;
use super::features::cgyy::run_routed_cgyy;
use super::features::evaluation::run_routed_evaluation;
use super::features::libbook::run_routed_libbook;
use super::features::ygdk::run_routed_ygdk;
use super::routed_map;

pub(crate) async fn execute_routed(
    cli: Cli,
    client: &UbaaClient,
    control: &crate::command::CommandControl,
    transfer: &std::sync::Mutex<Option<ubaa_core::facade::bhpan::BhpanTransfer>>,
    input: &mut impl std::io::BufRead,
    prepared_ygdk: Option<ubaa_core::facade::YgdkClockinSubmitRequest>,
    prepared_bhpan: Option<crate::command::bhpan::BhpanPreparedInput>,
) -> ubaa_core::facade::RoutedResult<CommandOutput> {
    match cli.command {
        Command::Mail(command) => {
            super::routed_readonly(Box::pin(command.read(client)).await, CliFeature::Mail)
        }
        Command::Bhpan(arguments) => {
            let input = prepared_bhpan.ok_or_else(|| RoutedError {
                error: crate::command::io::input::internal_error("缺少云盘输入快照"),
                resolution: None,
            })?;
            super::routed_readonly(
                crate::command::bhpan::controlled::execute(
                    client, control, transfer, &arguments, &input,
                )
                .await,
                CliFeature::Bhpan,
            )
        }
        Command::Portal(arguments) => {
            super::features::campus::routed_portal(arguments, client).await
        }
        Command::Finance(arguments) => {
            super::features::campus::routed_finance(arguments, client).await
        }
        Command::Dormitory(arguments) => {
            super::features::campus::routed_dormitory(arguments, client).await
        }
        Command::Network(arguments) => {
            super::features::campus::routed_network(arguments, client).await
        }
        Command::User(UserArgs {
            command: UserCommand::Show,
        }) => routed_map(client.get_user_info().await, |profile| {
            CommandOutput::Profile(redacted_profile(profile))
        }),
        Command::Schedule(arguments) => run_routed_schedule(arguments, client).await,
        Command::Exam(arguments) => run_routed_exam(arguments, client).await,
        Command::Grades(arguments) => run_routed_grades(arguments, client).await,
        Command::Classroom(arguments) => run_routed_classroom(arguments, client).await,
        Command::Spoc(arguments) => run_routed_spoc(arguments, client).await,
        Command::Judge(arguments) => run_routed_judge(arguments, client).await,
        Command::Signin(arguments) => run_routed_signin(arguments, client).await,
        Command::Libbook(arguments) => run_routed_libbook(arguments, client).await,
        Command::Bykc(arguments) => run_routed_bykc(arguments, client).await,
        Command::Cgyy(arguments) => run_routed_cgyy(arguments, client, input).await,
        Command::Ihome(arguments) => {
            super::features::ihome::run_routed_ihome(arguments, client).await
        }
        Command::Ygdk(arguments) => run_routed_ygdk(arguments, client, prepared_ygdk).await,
        Command::Evaluation(arguments) => run_routed_evaluation(arguments, client).await,
        Command::Schema | Command::Agenda(_) => Err(RoutedError {
            error: invalid_input("本机命令应使用独立执行入口"),
            resolution: None,
        }),
        Command::Auth(_) => Err(RoutedError {
            error: invalid_input("普通路由执行不接受认证命令"),
            resolution: None,
        }),
    }
}
