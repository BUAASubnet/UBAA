use super::*;

#[test]
fn 已退出账号原位继承且历史多账号只按认证身份匹配() {
    let first = "a".repeat(32);
    let second = "b".repeat(32);
    let mut legacy = serde_json::json!({"version":3,"generation":4,"activeId":null,"canRestore":false,"accounts":[{"id":first,"username":"fixture"}]});
    let state = AccountState::inherit(&legacy.to_string()).unwrap();
    assert_eq!(state.owner.unwrap().data_id, first);
    assert!(!state.can_restore);
    legacy["accounts"]
        .as_array_mut()
        .unwrap()
        .push(serde_json::json!({"id":second,"username":"other"}));
    let state = AccountState::inherit(&legacy.to_string()).unwrap();
    assert!(state.owner.is_none());
    assert_eq!(state.legacy_aliases["other"], second);
    legacy["activeId"] = serde_json::json!(first);
    assert_eq!(
        AccountState::inherit(&legacy.to_string())
            .unwrap()
            .owner
            .unwrap()
            .data_id,
        first
    );
    legacy["activeId"] = serde_json::json!("unknown");
    assert!(AccountState::inherit(&legacy.to_string()).is_err());
}
