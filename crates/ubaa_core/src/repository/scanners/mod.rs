//! Rust 端自驱后台扫描器（SPOC / Judge / Evaluation / 20 周课表导入），
//! 内置 800ms 节流合并推送与已有缓存时的静默全量收集 + 原子替换。

pub(crate) mod evaluation;
pub(crate) mod judge;
pub(crate) mod schedule_import;
pub(crate) mod spoc;

mod session;
pub use session::import_error;
