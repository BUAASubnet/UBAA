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
    /// 查询财务系统收入记录。
    Incomes,
}

#[derive(Clone, Debug, Args)]
pub struct DormitoryArgs {
    #[command(subcommand)]
    pub command: DormitoryCommand,
}

#[derive(Clone, Debug, Subcommand)]
pub enum DormitoryCommand {
    /// 查询宿舍位置与电表（剩余电量、预估电费）。
    Show,
}
