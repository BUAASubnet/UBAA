//! CLI 命令树与领域参数。

use std::path::PathBuf;

use crate::io::schema::CliFeature;
use clap::{Parser, Subcommand};
use ubaa_core::facade::ConnectionMode;

mod bhpan;
pub use bhpan::*;
mod agenda;
pub use agenda::{
    AgendaArgs, AgendaCommand, AgendaCompletion, AgendaCompletionOverride, AgendaOverlayCommand,
    AgendaScope,
};
mod academic;
mod campus;
pub use campus::{
    FinanceArgs, FinanceCommand, NetworkArgs, NetworkCommand, PortalArgs, PortalCommand,
};
mod assignments;
mod auth;
mod bykc;
mod cgyy;
mod evaluation;
pub(crate) mod ihome;
mod libbook;
pub use ihome::{IhomeArgs, IhomeCommand};
mod ygdk;

pub use academic::{
    ClassroomArgs, ClassroomCommand, ExamArgs, ExamCommand, GradesArgs, GradesCommand,
    ScheduleArgs, ScheduleCommand,
};
pub use assignments::{
    JudgeArgs, JudgeAssignmentCommand, JudgeCommand, SigninArgs, SigninCommand, SpocArgs,
    SpocAssignmentCommand, SpocCommand,
};
pub use auth::{AuthArgs, AuthCommand, CliConnectionMode, LoginArgs, UserArgs, UserCommand};
pub use bykc::{BykcArgs, BykcCommand};
pub use cgyy::{CgyyArgs, CgyyCommand};
pub use evaluation::{EvaluationArgs, EvaluationCommand};

pub use libbook::{LibBookArgs, LibBookCommand};
pub use ygdk::{YgdkArgs, YgdkCommand};

/// UBAA 命令行接口。
#[derive(Clone, Debug, Parser)]
#[command(name = "ubaa-cli", version, about = "北航统一认证命令行客户端")]
pub struct Cli {
    /// 在标准输出中生成带版本号的 JSON 信封。
    #[arg(long, global = true)]
    pub json: bool,

    /// 将会话状态存储在此目录中。
    #[arg(long, global = true, value_name = "DIR")]
    pub config_dir: Option<PathBuf>,

    /// 禁用终端颜色。
    #[arg(long, global = true)]
    pub no_color: bool,

    /// 要执行的命令。
    #[command(subcommand)]
    pub command: Command,
}

/// 顶层命令组。
#[derive(Clone, Debug, Subcommand)]
pub enum Command {
    /// 云盘目录、管理、分享、个人秒传及下载准备。
    Bhpan(BhpanArgs),
    /// 本机日程操作，不隐式认证或刷新学校来源。
    Agenda(AgendaArgs),
    /// 门户身份及校园账户只读查询。
    Portal(PortalArgs),
    /// 网费流量只读查询。
    Network(NetworkArgs),
    /// 学生财务收入查询。
    Finance(FinanceArgs),
    /// iHome 校园服务只读查询。
    Ihome(IhomeArgs),
    /// 认证并管理持久化会话。
    Auth(AuthArgs),
    /// 查询已认证的用户中心资料。
    User(UserArgs),
    /// 课表只读操作。
    Schedule(ScheduleArgs),
    /// 考试只读操作。
    Exam(ExamArgs),
    /// 成绩只读操作。
    Grades(GradesArgs),
    /// 空闲教室只读操作。
    Classroom(ClassroomArgs),
    /// SPOC 只读操作。
    Spoc(SpocArgs),
    /// 希冀作业只读操作。
    Judge(JudgeArgs),
    /// 课堂签到只读操作。
    Signin(SigninArgs),
    /// 图书馆座位只读操作。
    Libbook(LibBookArgs),
    /// 阳光打卡只读操作。
    Ygdk(YgdkArgs),
    /// 博雅课程只读操作。
    Bykc(BykcArgs),
    /// 研讨室预约只读操作。
    Cgyy(CgyyArgs),
    /// 教学评教查询与 typed 批量提交操作。
    Evaluation(EvaluationArgs),
}

impl Cli {
    /// 当前命令是否为认证登录命令。
    #[must_use]
    pub const fn is_login(&self) -> bool {
        matches!(
            self.command,
            Command::Auth(AuthArgs {
                command: AuthCommand::Login(_)
            })
        )
    }

    /// 当前命令为认证登录命令时，返回显式登录模式。
    #[must_use]
    pub fn login_mode(&self) -> Option<ConnectionMode> {
        match &self.command {
            Command::Auth(AuthArgs {
                command: AuthCommand::Login(arguments),
            }) => arguments.mode.map(Into::into),
            _ => None,
        }
    }

    /// 构造客户端前，当前命令是否要求已有会话。
    #[must_use]
    pub const fn requires_session(&self) -> bool {
        matches!(
            self.command,
            Command::Auth(AuthArgs {
                command: AuthCommand::Status
            }) | Command::User(UserArgs {
                command: UserCommand::Show
            }) | Command::Schedule(_)
                | Command::Exam(_)
                | Command::Grades(_)
                | Command::Classroom(_)
                | Command::Spoc(_)
                | Command::Judge(_)
                | Command::Signin(_)
                | Command::Libbook(_)
                | Command::Bykc(_)
                | Command::Cgyy(_)
                | Command::Ihome(_)
                | Command::Ygdk(_)
                | Command::Evaluation(_)
                | Command::Portal(_)
                | Command::Finance(_)
                | Command::Network(_)
                | Command::Bhpan(_)
        )
    }

    /// 当前命令是否为退出命令。
    #[must_use]
    pub const fn is_logout(&self) -> bool {
        matches!(
            self.command,
            Command::Auth(AuthArgs {
                command: AuthCommand::Logout
            })
        )
    }

    /// 当前命令是否为普通的聚合认证状态命令。
    #[must_use]
    pub const fn is_auth_status(&self) -> bool {
        matches!(
            self.command,
            Command::Auth(AuthArgs {
                command: AuthCommand::Status
            })
        )
    }

    /// 返回与当前命令关联的稳定 JSON 功能标识。
    #[must_use]
    pub const fn feature(&self) -> CliFeature {
        command_feature(&self.command)
    }
}

pub(crate) const fn command_feature(command: &Command) -> CliFeature {
    match command {
        Command::Agenda(_) => CliFeature::Agenda,
        Command::Bhpan(_) => CliFeature::Bhpan,
        Command::Portal(_) => CliFeature::Portal,
        Command::Network(_) => CliFeature::Network,
        Command::Finance(_) => CliFeature::Finance,
        Command::Auth(_) => CliFeature::Auth,
        Command::User(_) => CliFeature::User,
        Command::Schedule(_) => CliFeature::Schedule,
        Command::Exam(_) => CliFeature::Exam,
        Command::Grades(_) => CliFeature::Grades,
        Command::Classroom(_) => CliFeature::Classroom,
        Command::Spoc(_) => CliFeature::Spoc,
        Command::Judge(_) => CliFeature::Judge,
        Command::Signin(_) => CliFeature::Signin,
        Command::Libbook(_) => CliFeature::LibBook,
        Command::Bykc(_) => CliFeature::Bykc,
        Command::Cgyy(_) => CliFeature::Cgyy,
        Command::Ihome(_) => CliFeature::Ihome,
        Command::Ygdk(_) => CliFeature::Ygdk,
        Command::Evaluation(_) => CliFeature::Evaluation,
    }
}

#[cfg(test)]
mod business_pagination_contract {
    use super::*;

    #[test]
    fn 只读列表首号页宽及次页遵守各自合同() {
        let fixture: serde_json::Value = serde_json::from_str(include_str!(concat!(
            env!("CARGO_MANIFEST_DIR"),
            "/../../fixtures/business_contracts/boundaries.json"
        )))
        .unwrap();
        for row in fixture["paging"].as_array().unwrap() {
            let name = row[0].as_str().unwrap();
            let first = i32::try_from(row[1].as_i64().unwrap()).unwrap();
            let width = i32::try_from(row[2].as_i64().unwrap()).unwrap();
            let op = match name {
                "cgyy" => "orders",
                "libbook" => "bookings",
                "ygdk" => "records",
                "bykc" => "courses",
                "ihome" => "list",
                _ => panic!("夹具缺少对应的分页命令"),
            };
            let next = (first + 1).to_string();
            let base = ["ubaa-cli", name, op];
            for (argv, page) in [
                (base.to_vec(), first),
                ([base.as_slice(), &["--page", &next]].concat(), first + 1),
            ] {
                let parsed = Cli::try_parse_from(argv).unwrap();
                let actual = match name {
                    "cgyy" => {
                        let Command::Cgyy(CgyyArgs {
                            command: CgyyCommand::Orders { page, size },
                        }) = parsed.command
                        else {
                            panic!("应解析为研讨室订单");
                        };
                        (page, size)
                    }
                    "libbook" => {
                        let Command::Libbook(LibBookArgs {
                            command: LibBookCommand::Bookings { page, limit },
                        }) = parsed.command
                        else {
                            panic!("应解析为图书馆预约记录");
                        };
                        (page, limit)
                    }
                    "ygdk" => {
                        let Command::Ygdk(YgdkArgs {
                            command: YgdkCommand::Records { page, size },
                        }) = parsed.command
                        else {
                            panic!("应解析为阳光打卡记录");
                        };
                        (page, size)
                    }
                    "bykc" => {
                        let Command::Bykc(BykcArgs {
                            command: BykcCommand::Courses { page, size, .. },
                        }) = parsed.command
                        else {
                            panic!("应解析为博雅课程列表");
                        };
                        (page, size)
                    }
                    "ihome" => {
                        let Command::Ihome(IhomeArgs {
                            command: IhomeCommand::List { page, limit, .. },
                        }) = parsed.command
                        else {
                            panic!("应解析为 iHome 诉求列表");
                        };
                        (page, limit)
                    }
                    _ => unreachable!("夹具中的列表命令已核对"),
                };
                assert_eq!(actual, (page, width), "{name}");
            }
        }
        let default = ubaa_core::facade::IhomeQuery::default();
        assert_eq!((default.page, default.limit), (1, 15));
    }

    #[test]
    fn 云盘分享默认次数和到期参数沿用wire哨兵() {
        let parsed = Cli::try_parse_from([
            "ubaa-cli",
            "bhpan",
            "share",
            "create",
            "/合成路径",
            "--title",
            "合成分享",
            "--expires-at",
            "1970-01-01T08:00:00+08:00",
            "--allow",
            "display",
        ])
        .unwrap();
        let Command::Bhpan(BhpanArgs {
            command:
                BhpanCommand::Share {
                    command: BhpanShareCommand::Create { settings, .. },
                },
            ..
        }) = parsed.command
        else {
            panic!("必须是云盘分享命令");
        };
        assert_eq!(settings.limited_times, -1);
        assert_eq!(settings.expires_at, "1970-01-01T08:00:00+08:00");
    }
}
