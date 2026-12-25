//! 桌面命令入口。输入准备完成后才把一次执行交给账号服务。
mod app_service;
pub mod command;
mod dispatch;
mod input;
pub mod mcp;
mod output;
mod runtime;
pub mod session;
mod terminal;
pub mod vault;

pub use runtime::{Delivery, Outcome, Request, Streams, run_with};
#[cfg(test)]
mod tests;

pub use app_service::run_desktop;
