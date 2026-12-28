//! 从操作目录生成命令树，参数名称与 JSON 字段一一对应。
mod fields;
pub mod io;
mod runtime;
pub(crate) use io::exit_code::exit_code;
pub use io::schema::{CLI_JSON_SCHEMA_VERSION, cli_json_schema};
pub use runtime::{CommandControl, StopReason};
pub(crate) use runtime::{OutputReader, OutputWriter, bounded_output};

use crate::ops::{self, OpSpec};
use clap::{Arg, ArgAction, Command};
use std::path::PathBuf;

fn group(name: &'static str, path: &[&str]) -> Command {
    let cmd = Command::new(name)
        .subcommand_required(true)
        .arg_required_else_help(true);
    match (path, name) {
        ([], "dormitory") => cmd.visible_alias("dorm"),
        (["dormitory"], "electricity") => cmd.visible_alias("elec"),
        (["finance"], "reimbursements") => cmd.visible_alias("reimburse"),
        (["schedule"], "week") => cmd.visible_alias("current"),
        _ => cmd,
    }
}

fn insert(mut cmd: Command, spec: &OpSpec, depth: usize) -> Command {
    let Some(&name) = spec.cli_path.get(depth) else {
        return fields::arguments(
            cmd.subcommand_required(false)
                .arg_required_else_help(false)
                .about(spec.summary),
            spec,
        );
    };
    if cmd.find_subcommand(name).is_none() {
        cmd = cmd.subcommand(group(name, &spec.cli_path[..depth]));
    }
    cmd.mut_subcommand(name, |sub| insert(sub, spec, depth + 1))
}

#[must_use]
pub fn cli() -> Command {
    let root = Command::new("ubaa-cli")
        .version(env!("CARGO_PKG_VERSION"))
        .about("UBAA 校园服务命令行")
        .disable_help_subcommand(true)
        .subcommand_required(true)
        .arg(
            Arg::new("json")
                .long("json")
                .global(true)
                .action(ArgAction::SetTrue)
                .help("以 JSON 输出操作结果"),
        )
        .arg(
            Arg::new("config-dir")
                .long("config-dir")
                .global(true)
                .value_name("DIR")
                .value_parser(clap::value_parser!(PathBuf))
                .help("资料目录的绝对路径"),
        )
        .subcommand(
            Command::new("schema")
                .about("输出完整契约或指定操作的架构")
                .arg(Arg::new("OP_ID").help("操作 ID 或 MCP 工具名")),
        )
        .subcommand(
            Command::new("mcp")
                .about("MCP 服务")
                .subcommand_required(true)
                .arg_required_else_help(true)
                .subcommand(Command::new("serve").about("通过标准输入输出运行 MCP 服务")),
        );
    ops::catalog()
        .iter()
        .fold(root, |cmd, spec| insert(cmd, spec, 0))
}
