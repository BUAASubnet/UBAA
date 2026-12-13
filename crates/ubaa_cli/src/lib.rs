//! 桌面命令入口。输入准备完成后才把一次执行交给账号服务。
mod app_service;
mod dispatch;
mod input;
pub mod mcp;
mod output;
mod runtime;
mod terminal;

pub use runtime::{Delivery, Outcome, Request, Streams, run_with};
#[cfg(test)]
mod tests;

pub use dispatch::desktop;

pub use app_service::run_desktop;
#[cfg(feature = "ux-sim")]
#[doc(hidden)]
pub use app_service::run_with_session;
