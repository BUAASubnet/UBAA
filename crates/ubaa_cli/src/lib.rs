//! 桌面命令入口。输入准备完成后才把一次执行交给账号服务。
mod app_service;
pub mod command;
mod input;
pub mod mcp;
pub mod ops;
mod output;
mod runtime;
pub use ubaa_runtime::{session, vault};
mod terminal;

pub use runtime::{Streams, run_desktop, run_with};
#[cfg(test)]
mod tests;
