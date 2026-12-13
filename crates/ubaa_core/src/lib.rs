//! UBAA 客户端的平台无关核心。
//!
//! 上游协议细节刻意不属于面向宿主的 API。
//!
//! ```compile_fail
//! use ubaa_core::upstream::SSO_LOGIN_URL;
//! ```

#[cfg(all(feature = "ux-sim", not(debug_assertions)))]
compile_error!("模拟校园仅可用于调试构建");

mod agenda;
mod app_service;
mod auth;
mod cache;
mod config;
mod connection;
pub(crate) mod connection_codec;
mod domain;
pub mod error;
mod events;
pub mod facade;
mod features;
mod internal;
mod logging;
mod ports;
mod repository;
mod routing;
pub(crate) use internal::runtime;
mod session;
mod time;
mod transport;
mod upstream;

/// 当前 Core 包版本。
pub const VERSION: &str = env!("CARGO_PKG_VERSION");
#[cfg(test)]
mod test_timeout;
#[cfg(test)]
#[path = "../../ubaa_test_support/src/test_tmp.rs"]
pub(crate) mod test_tmp;
