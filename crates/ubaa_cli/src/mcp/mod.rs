//! MCP 独占标准流，工具目录与执行入口由 ops 提供。
mod server;
pub(crate) use server::desktop;
pub use server::serve;
