//! 门户资料、账户指标和网费流量命令。
use clap::{Args, Subcommand};

#[derive(Clone, Debug, Args)]
pub struct PortalArgs {
    #[command(subcommand)]
    pub command: PortalCommand,
}

#[derive(Clone, Debug, Subcommand)]
pub enum PortalCommand {
    /// 查询门户身份与学院。
    Profile,
    /// 查询余额、邮件和图书数量、云盘剩余空间。
    Metrics,
}

#[derive(Clone, Debug, Args)]
pub struct NetworkArgs {
    #[command(subcommand)]
    pub command: NetworkCommand,
}

#[derive(Clone, Debug, Subcommand)]
pub enum NetworkCommand {
    /// 查询已用流量、免费和计费剩余流量。
    Usage,
}

#[derive(Clone, Debug, Args)]
pub struct FinanceArgs {
    #[command(subcommand)]
    pub command: FinanceCommand,
}

#[derive(Clone, Debug, Subcommand)]
pub enum FinanceCommand {
    /// 查询学生收入记录。
    Incomes,
    /// 查询报销款记录。
    #[command(visible_alias = "reimburse")]
    Reimbursements,
}

#[derive(Clone, Debug, Args)]
pub struct DormitoryArgs {
    #[command(subcommand)]
    pub command: DormitoryCommand,
}

#[derive(Clone, Debug, Subcommand)]
pub enum DormitoryCommand {
    /// 查询宿舍位置
    Info,
    /// 查询宿舍空调与照明电表（剩余电量、预估电费、单价）。
    #[command(visible_alias = "elec")]
    Electricity,
}

#[cfg(test)]
mod tests {
    use super::{DormitoryCommand, FinanceCommand};
    use crate::command::{Cli, CliFeature, Command};
    use clap::Parser;

    #[test]
    fn 财务命令与别名解析到同一功能域() {
        for action in ["incomes", "reimbursements", "reimburse"] {
            let cli = Cli::try_parse_from(["ubaa-cli", "finance", action]).unwrap();
            assert_eq!(cli.feature(), CliFeature::Finance);
            let Command::Finance(args) = cli.command else {
                panic!()
            };
            match action {
                "incomes" => assert!(matches!(args.command, FinanceCommand::Incomes)),
                _ => assert!(matches!(args.command, FinanceCommand::Reimbursements)),
            }
        }
    }

    #[test]
    fn 宿舍位置与电表命令及别名解析到同一功能域() {
        for (group, action) in [
            ("dormitory", "info"),
            ("dorm", "info"),
            ("dormitory", "electricity"),
            ("dorm", "electricity"),
            ("dorm", "elec"),
        ] {
            let cli = Cli::try_parse_from(["ubaa-cli", group, action]).unwrap();
            assert_eq!(cli.feature(), CliFeature::Dormitory);
            let Command::Dormitory(args) = cli.command else {
                panic!()
            };
            match action {
                "info" => assert!(matches!(args.command, DormitoryCommand::Info)),
                _ => assert!(matches!(args.command, DormitoryCommand::Electricity)),
            }
        }
    }
}
