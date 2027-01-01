//! iOS、鸿蒙与 Android 共用同一份授权和投递格式。跨进程错误不携带输入内容。
use std::{
    ffi::{CStr, CString, c_char},
    panic::catch_unwind,
    path::Path,
};
use ubaa_core::{
    account::AccountId,
    notifications::{self, BackgroundPollRunner, NotificationGrant},
};

#[cfg(test)]
mod tests;

pub(super) const ERROR: &str = r#"{"status":"error","deliveries":[]}"#;

pub(super) fn run(
    dir: &str,
    bytes: &[u8],
    expected_grant_sha256_hex: &str,
    now: i64,
    budget: u64,
    allow_ocr: bool,
) -> Option<String> {
    let expected = notifications::parse_grant_sha256_hex(expected_grant_sha256_hex).ok()?;
    let grant: NotificationGrant = serde_json::from_slice(bytes).ok()?;
    let runtime = tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .ok()?;
    let result = runtime.block_on(
        BackgroundPollRunner::new(Path::new(dir))
            .run_poll(&grant, expected, now, budget, allow_ocr),
    );
    runtime.shutdown_background();
    serde_json::to_string(&result.ok()?).ok()
}

pub(super) fn ack(dir: &str, bytes: &[u8], expected_grant_sha256_hex: &str, ids: &str) -> bool {
    let Ok(expected) = notifications::parse_grant_sha256_hex(expected_grant_sha256_hex) else {
        return false;
    };
    let Ok(grant) = serde_json::from_slice::<NotificationGrant>(bytes) else {
        return false;
    };
    let Ok(ids) = serde_json::from_str::<Vec<String>>(ids) else {
        return false;
    };
    notifications::ack_deliveries(Path::new(dir), &grant, expected, &ids).is_ok()
}

pub(super) fn revoke(dir: &str, account: &str) -> bool {
    AccountId::parse(account)
        .is_ok_and(|id| notifications::revoke_notification_storage(Path::new(dir), &id).is_ok())
}

// 宿主保证所有非空指针在本次调用期间可读，字符串以 NUL 结尾。
unsafe fn string<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    unsafe { CStr::from_ptr(ptr) }.to_str().ok()
}
unsafe fn optional_digest<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        Some("")
    } else {
        unsafe { string(ptr) }
    }
}
unsafe fn grant_bytes<'a>(ptr: *const u8, len: usize) -> Option<&'a [u8]> {
    if ptr.is_null() || len > notifications::MAX_GRANT_BYTES {
        return None;
    }
    Some(unsafe { std::slice::from_raw_parts(ptr, len) })
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ubaa_bg_run_poll(
    config_dir: *const c_char,
    grant_json: *const u8,
    grant_json_len: usize,
    expected_grant_sha256_hex: *const c_char,
    now_ms: i64,
    budget_ms: u64,
    allow_ocr: bool,
) -> *mut c_char {
    catch_unwind(|| {
        let dir = unsafe { string(config_dir) }?;
        let bytes = unsafe { grant_bytes(grant_json, grant_json_len) }?;
        let digest = unsafe { optional_digest(expected_grant_sha256_hex) }?;
        CString::new(run(dir, bytes, digest, now_ms, budget_ms, allow_ocr)?).ok()
    })
    .ok()
    .flatten()
    .unwrap_or_else(|| CString::new(ERROR).expect("固定 JSON 不含空字节"))
    .into_raw()
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ubaa_bg_ack_deliveries(
    config_dir: *const c_char,
    grant_json: *const u8,
    grant_json_len: usize,
    expected_grant_sha256_hex: *const c_char,
    ids_json: *const c_char,
) -> bool {
    catch_unwind(|| {
        let dir = unsafe { string(config_dir) }?;
        let bytes = unsafe { grant_bytes(grant_json, grant_json_len) }?;
        let digest = unsafe { optional_digest(expected_grant_sha256_hex) }?;
        Some(ack(dir, bytes, digest, unsafe { string(ids_json) }?))
    })
    .ok()
    .flatten()
    .unwrap_or(false)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ubaa_bg_revoke_account(
    config_dir: *const c_char,
    account_id: *const c_char,
) -> bool {
    catch_unwind(|| {
        Some(revoke(unsafe { string(config_dir) }?, unsafe {
            string(account_id)
        }?))
    })
    .ok()
    .flatten()
    .unwrap_or(false)
}

#[unsafe(no_mangle)]
pub unsafe extern "C" fn ubaa_bg_free_string(ptr: *mut c_char) {
    if !ptr.is_null() {
        // 宿主只传回本模块返回的指针，且每个指针只释放一次。
        let _ = catch_unwind(|| drop(unsafe { CString::from_raw(ptr) }));
    }
}
