mod auth;
mod auth_isolation;
mod contracts;
mod ibuaa_auth;
mod ibuaa_fixture;
mod identity_lifecycle;
mod interactive_auth;
#[allow(dead_code, reason = "不同测试入口只使用部分共享夹具")]
mod network_fixture;
mod session;
