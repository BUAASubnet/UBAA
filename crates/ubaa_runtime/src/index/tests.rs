use super::Index;
use serde_json::json;
const ALIAS: &str = "0123456789abcdef0123456789abcdef";
fn saved(version: u8) -> serde_json::Value {
    let mut raw = json!({"version":version,"generation":8,"activeId":ALIAS,"canRestore":true,"accounts":[{"id":ALIAS,"username":"fixture-a"}]});
    if version >= 2 {
        raw["accounts"][0]["cacheKeyPending"] = json!(true);
    }
    if version == 3 {
        raw["continuity"] = json!(6);
    }
    raw
}
#[test]
fn 三个版本读入后只写新版且保留旧账号和连续代次() {
    for version in 1..=3 {
        let index = Index::decode(&saved(version).to_string()).unwrap();
        let encoded = serde_json::to_value(&index).unwrap();
        assert_eq!(encoded["version"], 3);
        assert_eq!(encoded["continuity"], if version == 3 { 6 } else { 8 });
        assert_eq!(encoded["accounts"][0]["cacheKeyPending"], version > 1);
        assert_eq!(index.active().unwrap().id, ALIAS);
    }
}
#[test]
fn 旧索引无活动账号时按登录名找回原数据归属() {
    let mut raw = saved(3);
    raw["canRestore"] = json!(false);
    raw.as_object_mut().unwrap().remove("activeId");
    let other = "fedcba9876543210fedcba9876543210";
    for (username, expected) in [("fixture-a", ALIAS), ("fixture-b", other)] {
        if username == "fixture-b" {
            raw["accounts"].as_array_mut().unwrap().push(json!({
                "id":other,"username":"fixture-b","cacheKeyPending":false
            }));
        }
        let mut index = Index::decode(&raw.to_string()).unwrap();
        assert!(index.active().is_none());
        assert!(!index.can_restore);
        index.retain(username).unwrap();
        assert_eq!(index.active().unwrap().id, expected);
        assert_eq!(
            index.accounts.len(),
            raw["accounts"].as_array().unwrap().len()
        );
    }
}
#[test]
fn 损坏和歧义索引不得签发恢复许可() {
    for (field, value) in [
        ("version", json!(4)),
        ("continuity", json!(9)),
        ("resetPending", json!(true)),
        ("generation", json!(-1)),
        ("activeId", json!(null)),
        ("accounts", json!([])),
    ] {
        let mut raw = saved(3);
        raw[field] = value;
        assert!(Index::decode(&raw.to_string()).is_err());
    }
    let mut raw = saved(3);
    let entry = raw["accounts"][0].clone();
    raw["accounts"].as_array_mut().unwrap().push(entry);
    assert!(Index::decode(&raw.to_string()).is_err());
    let mut raw = saved(2);
    raw["accounts"][0]
        .as_object_mut()
        .unwrap()
        .remove("cacheKeyPending");
    assert!(Index::decode(&raw.to_string()).is_err());
}
#[test]
fn 退出不删除账号且同号重登推进连续代次() {
    let mut index = Index::decode(&saved(3).to_string()).unwrap();
    index.revoke().unwrap();
    assert!(!index.can_restore);
    assert_eq!(index.generation, 9);
    assert_eq!(index.continuity, 9);
    assert_eq!(index.active().unwrap().id, ALIAS);
    index.retain("fixture-a").unwrap();
    assert_eq!(index.generation, 10);
    assert!(index.can_restore);
    assert_eq!(index.accounts.len(), 1);
    index.retain("fixture-b").unwrap();
    assert_eq!(index.accounts.len(), 2);
    assert_eq!(index.active().unwrap().id.len(), 32);
    assert!(index.active().unwrap().cache_key_pending);
}
#[test]
fn 对账索引按_utf16_单元限定长度() {
    let mut raw = serde_json::json!({"version":1,"generation":1,"canRestore":false,"accounts":[],"extra":"🧪"}).to_string();
    raw.push_str(&" ".repeat(65536 - raw.encode_utf16().count()));
    assert!(Index::decode(&raw).is_ok());
    raw.push(' ');
    assert!(Index::decode(&raw).is_err());
}
