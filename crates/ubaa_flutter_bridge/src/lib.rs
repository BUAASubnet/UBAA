#![recursion_limit = "256"]

pub mod api;
// C ABI 仅在入口读取宿主缓冲区，并配对释放返回的字符串。
#[allow(unsafe_code)]
mod bg_ffi;
mod bhpan_transfers;
mod hangzhou_challenge;
// JNI 导出符号需要unsafe属性，函数参数由JVM提供，业务层不接收原始指针。
#[cfg(target_os = "android")]
#[allow(unsafe_code)]
mod android_bg;
#[cfg(target_os = "android")]
#[allow(unsafe_code)]
mod android_tls;
// FRB 生成的 FFI 编解码不可避免地包含 unsafe 与机械类型转换；例外只作用于该生成模块。
#[allow(unsafe_code, clippy::all, clippy::pedantic)]
mod frb_generated;

#[cfg(test)]
pub(crate) const TEST_HANG_TIMEOUT: std::time::Duration = std::time::Duration::from_secs(30);
