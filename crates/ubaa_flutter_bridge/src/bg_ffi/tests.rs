use super::*;
use std::ffi::{CStr, CString};
use ubaa_core::account::{AccountId, AccountPaths};
#[test]
fn 后台接口投递确认释放与撤销() {
    let dir = ubaa_test_support::test_temp_dir("bg_ffi").unwrap();
    let id = "0123456789abcdef0123456789abcdef";
    let paths = AccountPaths::new(&dir, AccountId::parse(id).unwrap());
    paths.ensure_account_dir().unwrap();
    std::fs::write(paths.notification_grant_file(), b"sealed").unwrap();
    let config = CString::new(dir.to_str().unwrap()).unwrap();
    let grant = serde_json::to_vec(&serde_json::json!({
        "version":1,"account_id":id,"grant_generation":7,
        "notifications_db_key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
        "hide_details_on_lock_screen":false,"dnd_enabled":false,
        "dormitory":{"enabled":true,"bound_at_epoch_ms":1,"low_threshold_kwh":3.0,
        "bindings":[{"source":"shsd","kind":"lighting","address":"room","id":7}]}
    }))
    .unwrap();
    let run = |bytes: &[u8], digest: *const c_char| unsafe {
        let ptr = ubaa_bg_run_poll(
            config.as_ptr(),
            bytes.as_ptr(),
            bytes.len(),
            digest,
            1_800_000_000_000,
            1000,
            false,
        );
        assert!(!ptr.is_null());
        let value: serde_json::Value =
            serde_json::from_slice(CStr::from_ptr(ptr).to_bytes()).unwrap();
        ubaa_bg_free_string(ptr);
        value
    };
    let digest = c"c9d0036bed6744bcdf692fc980d8717d7e5f5a4f4e8266b4a84982602fb1cd09";
    let stale = c"0000000000000000000000000000000000000000000000000000000000000000";
    let uppercase = c"C9D0036BED6744BCDF692FC980D8717D7E5F5A4F4E8266B4A84982602FB1CD09";
    assert_eq!(run(b"{}", std::ptr::null())["status"], "error");
    for bad in [uppercase, c"short", c"\xff"] {
        assert_eq!(run(&grant, bad.as_ptr())["status"], "error");
    }
    let mut oversized = grant.clone();
    oversized.resize(1024 * 1024 + 65, b' ');
    assert_eq!(run(&oversized, digest.as_ptr())["status"], "error");
    assert_eq!(run(&grant, stale.as_ptr())["status"], "revoked");
    assert!(!paths.notifications_db().exists());
    let result = run(&grant, digest.as_ptr());
    assert_eq!(result["status"], "ok");
    let item = &result["deliveries"][0];
    assert_eq!(item["channel"], "campus_updates");
    assert_eq!(item["hideDetailsOnLockScreen"], false);
    for key in [
        "title",
        "body",
        "redactedTitle",
        "redactedBody",
        "deepLink",
        "id",
    ] {
        assert!(item[key].is_string(), "{key}");
    }
    assert_eq!(
        result["deliveries"][0]["deepLink"],
        format!(
            "ubaa://open?target=utility&utility=dormitory&owner={id}&generation=7&forceRefresh=true"
        )
    );
    let ids = CString::new(serde_json::json!([result["deliveries"][0]["id"]]).to_string()).unwrap();
    unsafe {
        let ack = |expected| {
            ubaa_bg_ack_deliveries(
                config.as_ptr(),
                grant.as_ptr(),
                grant.len(),
                expected,
                ids.as_ptr(),
            )
        };
        assert!(!ack(stale.as_ptr()));
        assert!(!ack(uppercase.as_ptr()));
        assert_eq!(run(&grant, c"".as_ptr()), result);
        assert!(ack(digest.as_ptr()));
        assert!(ack(std::ptr::null()));
        assert!(ack(c"".as_ptr()));
        assert_eq!(
            run(&grant, std::ptr::null())["deliveries"],
            serde_json::json!([])
        );
        let account = CString::new(id).unwrap();
        assert!(ubaa_bg_revoke_account(config.as_ptr(), account.as_ptr()));
        ubaa_bg_free_string(std::ptr::null_mut());
    }
    assert_eq!(run(&grant, std::ptr::null())["status"], "revoked");
    assert!(!paths.notifications_db().exists());
}
