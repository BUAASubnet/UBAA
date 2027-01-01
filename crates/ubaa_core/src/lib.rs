//! UBAA 客户端的平台无关核心。
//!
//! 上游协议细节刻意不属于面向宿主的 API。
//!
//! ```compile_fail
//! use ubaa_core::upstream::SSO_LOGIN_URL;
//! ```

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
pub mod notifications;
mod ports;
mod repository;
mod routing;
pub(crate) use internal::runtime;
pub mod session;
pub mod sync;
mod time;
mod transport;
mod upstream;

/// 当前 Core 包版本。
pub const VERSION: &str = env!("CARGO_PKG_VERSION");

pub use internal::{account, crypto};
