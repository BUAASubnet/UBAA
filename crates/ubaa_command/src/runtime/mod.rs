//! 公共命令运行时：解析、计划、执行与最终交付。
mod attempt;
mod control;
mod output;
mod plan;
mod school;
pub use attempt::{
    AttemptOutcome, PreparedCommand, ResultHandle, execute_attempt, execute_auth_attempt,
    preflight_failure, prepare_input,
};
pub use control::{CommandControl, StopReason};
pub use output::{OutputChunk, OutputReader, OutputWriter, bounded_output};
pub use plan::{
    CommandClass, CommandPlan, CommandRequirements, ParseFailure, RecoveryTarget, parse,
};
pub use school::execute_school_command;
use std::io::Write;

/// 两条标准流完成刷新后才交付退出码。
pub fn finish_output<O: Write, E: Write>(code: i32, stdout: &mut O, stderr: &mut E) -> i32 {
    let out = stdout.flush();
    let err = stderr.flush();
    if out.is_err() || err.is_err() {
        7
    } else {
        code
    }
}
