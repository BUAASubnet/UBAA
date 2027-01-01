use super::*;
use crate::sync::{
    SyncDomain::{PrivatePreferences as PRIVATE, SecretsVault as SECRETS},
    crypto::{
        KeyEnvelope, KeyPurpose, create_vault, decrypt_payload, encrypt_payload, unlock_vault,
    },
};
use std::collections::BTreeMap;

fn fixture() -> Fixture {
    let mut transport = Transport::default();
    transport.skip_upload_body = true;
    Fixture::with_transport(transport)
}
fn upload(f: &Fixture) {
    f.transport.add(HttpMethod::Post,BEGIN,None,&serde_json::to_vec(&json!({"docid":"file","rev":"r","authrequest":["PUT",OBJECT,"Authorization: object-only"]})).unwrap());
    f.transport.push_object(ObjectStep::ok(0));
    f.post(
        "/api/efast/v1/file/osendupload",
        json!({"docid":"file","rev":"r"}),
        &json!({}),
    );
}
fn uploaded(f: &Fixture) -> (Value, Vec<u8>) {
    let calls = f.transport.calls.lock().unwrap();
    let begin = calls.iter().rev().find(|r| r.url.ends_with(BEGIN)).unwrap();
    let bytes = calls
        .iter()
        .rev()
        .find(|r| r.method == HttpMethod::Put)
        .unwrap()
        .body
        .clone();
    let body: Value = serde_json::from_slice(&begin.body).unwrap();
    assert_eq!(body["length"], bytes.len());
    (body, bytes)
}
fn listed(name: &str, bytes: &[u8]) -> Value {
    let mut value = file(name, bytes.len());
    value["id"] = json!("file");
    value
}
#[tokio::test]
async fn 密钥逐版新建并拒绝重复初始化() {
    let f = fixture();
    let s = setup(&f);
    base(&f);
    path(&f, false);
    list(&f, &[]);
    upload(&f);
    let key = f.client.init_sync_vault(&s, "甲", 1).await.unwrap();
    let (body, bytes) = uploaded(&f);
    let (vault, id, n) = s.vault_identity().unwrap();
    let name = format!("key_{}_{n:020}.json", vault.simple());
    assert_eq!(body["name"], name);
    assert_eq!(body["ondup"], 1);
    let files = [listed(&name, &bytes)];
    convert(&f);
    path(&f, false);
    list(&f, &files);
    assert!(matches!(
        f.client.init_sync_vault(&s, "甲", 2).await,
        Err(CloudSyncError::VaultAlreadyExists)
    ));
    convert(&f);
    path(&f, false);
    list(&f, &files);
    f.memory_get(bytes.len(), bytes);
    upload(&f);
    assert_eq!(
        f.client
            .change_sync_passphrase(&s, &key, "乙")
            .await
            .unwrap(),
        2
    );
    let (body, bytes) = uploaded(&f);
    assert_eq!(
        body["name"],
        format!("key_{}_{:020}.json", vault.simple(), 2)
    );
    assert_eq!(body["ondup"], 1);
    let envelope: KeyEnvelope = serde_json::from_slice(&bytes).unwrap();
    assert!(
        unlock_vault(&envelope, "乙")
            .unwrap()
            .as_bytes()
            .eq(key.as_bytes())
    );
    assert_eq!(s.vault_identity(), Some((vault, id, 2)));
    f.finish();
}

#[tokio::test]
async fn 私密偏好加密发布并在重置后保留普通偏好状态() {
    let f = fixture();
    let s = setup(&f);
    let (e, key) = create_vault("甲").unwrap();
    s.bind_vault(&e).unwrap();
    s.set_kv(PRIVATE, "mail_aliases", Some("[]".into()), 4)
        .unwrap();
    s.set_kv(PREF, "accent", None, 5).unwrap();
    let _ = s.prepare_kv_publish(PREF, 6).unwrap();
    base(&f);
    path(&f, false);
    list(&f, &[]);
    upload(&f);
    let result = f
        .client
        .sync_private_preferences(&s, &key, true, false, 7)
        .await
        .unwrap();
    assert_eq!(result.pending_count, 0);
    let (body, bytes) = uploaded(&f);
    let device = s.device_id().unwrap();
    let name = format!("priv_{}.enc", device.simple());
    assert_eq!(body["name"], name);
    assert_eq!(body["ondup"], 3);
    let raw = decrypt_payload(
        &key,
        KeyPurpose::Data,
        e.vault_id,
        PRIVATE.slug(),
        device,
        &name,
        &bytes,
        4096,
    )
    .unwrap();
    let doc: KvSyncDocument = serde_json::from_slice(&raw).unwrap();
    assert_eq!(doc.entries["mail_aliases"].value, Some(json!([])));
    attr(&f, "d");
    f.client
        .sync_private_preferences(&s, &key, false, false, 8)
        .await
        .unwrap();
    convert(&f);
    path(&f, false);
    list(&f, &[]);
    upload(&f);
    let _new = f.client.reset_sync_vault(&s, "乙", 9).await.unwrap();
    assert_ne!(s.vault_identity().unwrap().0, e.vault_id);
    assert!(s.remote_cursors(PRIVATE).unwrap().is_empty());
    assert!(s.folder_cursor(PRIVATE).unwrap().is_none());
    assert_eq!(s.domain_summary(PRIVATE).unwrap().pending_count, 1);
    assert!(s.pending(PREF).unwrap().is_some());
    assert!(matches!(
        f.client
            .sync_private_preferences(&s, &key, true, false, 10)
            .await,
        Err(CloudSyncError::Crypto)
    ));
    f.finish();
}

#[tokio::test]
async fn 秘密合并后等待宿主确认且数据库只含标记() {
    let f = fixture();
    let s = setup(&f);
    let (e, key) = create_vault("甲").unwrap();
    s.bind_vault(&e).unwrap();
    let device = Uuid::new_v4();
    let name = format!("sec_{}.enc", device.simple());
    let api = format!("ai_api_key.{}", Uuid::new_v4());
    s.record_secret_changed(&api, true, 2).unwrap();
    let sample = "synthetic-secret-only-in-memory";
    let raw = serde_json::to_vec(
        &json!({"schema":1,"domain":SECRETS.slug(),"publisher":device,"entries":{
            "mail_password":{"updated_at":5,"device_id":device,"sequence":1,"value":sample},
            (api.clone()):{"updated_at":6,"device_id":device,"sequence":2,"value":null}
        }}),
    )
    .unwrap();
    let bytes = encrypt_payload(
        &key,
        KeyPurpose::Secrets,
        e.vault_id,
        e.key_id,
        SECRETS.slug(),
        device,
        &name,
        &raw,
    )
    .unwrap();
    base(&f);
    path(&f, false);
    list(&f, &[listed(&name, &bytes)]);
    f.memory_get(bytes.len(), bytes);
    upload(&f);
    let result = f
        .client
        .sync_secrets_vault(
            &s,
            &key,
            BTreeMap::from([(api.clone(), SecretValue::new("synthetic-old"))]),
            true,
            false,
            7,
        )
        .await
        .unwrap();
    assert_eq!(
        result.secrets_to_store["mail_password"],
        SecretValue::new(sample)
    );
    assert_eq!(result.keys_to_delete.as_slice(), std::slice::from_ref(&api));
    assert!(s.remote_cursors(SECRETS).unwrap().is_empty());
    assert!(s.folder_cursor(SECRETS).unwrap().is_none());
    assert!(s.get_kv(SECRETS, "mail_password").unwrap().is_none());
    let (body, bytes) = uploaded(&f);
    assert_eq!(body["ondup"], 3);
    let plain = decrypt_payload(
        &key,
        KeyPurpose::Secrets,
        e.vault_id,
        SECRETS.slug(),
        s.device_id().unwrap(),
        body["name"].as_str().unwrap(),
        &bytes,
        4096,
    )
    .unwrap();
    let doc: Value = serde_json::from_slice(&plain).unwrap();
    assert!(
        doc["entries"]["mail_password"]["value"]
            .as_str()
            .is_some_and(|s| s.eq(sample))
    );
    assert!(doc["entries"][&api]["value"].is_null());
    s.confirm_secrets_applied(result.apply_token.unwrap())
        .unwrap();
    assert_eq!(
        s.get_kv(SECRETS, "mail_password")
            .unwrap()
            .unwrap()
            .value_json
            .as_deref(),
        Some("present")
    );
    assert!(
        s.get_kv(SECRETS, &api)
            .unwrap()
            .unwrap()
            .value_json
            .is_none()
    );
    assert_eq!(s.remote_cursors(SECRETS).unwrap().len(), 2);
    for file in std::fs::read_dir(f.root.join("sync")).unwrap() {
        let data = std::fs::read(file.unwrap().path()).unwrap();
        assert!(!data.windows(sample.len()).any(|v| v == sample.as_bytes()));
    }
    f.finish();
}

#[tokio::test]
async fn 分叉时先选择再解锁且只读取各库最高版本() {
    let f = fixture();
    let s = setup(&f);
    let (first, key) = create_vault("甲").unwrap();
    let next = crate::sync::crypto::rewrap_vault_passphrase(&first, &key, "乙").unwrap();
    let (second, _) = create_vault("丙").unwrap();
    let mut heads = [next, second];
    heads.sort_by_key(|e| e.vault_id);
    for choice in [None, Some(first.vault_id)] {
        if choice.is_none() {
            base(&f);
        } else {
            convert(&f);
        }
        path(&f, false);
        let mut files = Vec::new();
        for e in [&first, &heads[0], &heads[1]] {
            let mut item = listed(
                &format!("key_{}_{:020}.json", e.vault_id.simple(), e.version),
                &serde_json::to_vec(e).unwrap(),
            );
            item["id"] = item["name"].clone();
            files.push(item);
        }
        list(&f, &files);
        for e in &heads {
            let bytes = serde_json::to_vec(e).unwrap();
            f.post(GET,json!({"docid":format!("key_{}_{:020}.json",e.vault_id.simple(),e.version),"rev":"r","authtype":"QUERY_STRING"}),&json!({"rev":"r","size":bytes.len(),"authrequest":["GET",OBJECT]}));
            f.transport.push_object(ObjectStep {
                status: 200,
                etag: None,
                length: None,
                bytes,
            });
        }
        let result = f.client.unlock_sync_vault(&s, "乙", choice).await;
        if choice.is_none() {
            assert_eq!(
                result.unwrap_err(),
                CloudSyncError::VaultForked(heads.iter().map(|h| h.vault_id).collect())
            );
            assert!(s.vault_identity().is_none());
        } else {
            assert!(result.unwrap().as_bytes().eq(key.as_bytes()));
            assert_eq!(s.vault_identity(), Some((first.vault_id, first.key_id, 2)));
        }
    }
    f.finish();
}

#[test]
fn 导入课表双向投影保留原始时间与观测记录() {
    use crate::{
        cache::{
            CacheObservation, CachePayload, CacheQuery, CacheScope, CacheWriteMode,
            CachedSemesterSchedule,
        },
        domain::{Term, Week, WeeklySchedule},
        sync::SyncDomain::ImportedSchedules as DOMAIN,
    };
    let f = fixture();
    let _events = f.bind_cache_for_write_event();
    let s = setup(&f);
    let scope = CacheScope {
        route: ConnectionMode::Direct,
        query: CacheQuery::ImportedSchedules,
    };
    let semester = CachedSemesterSchedule::new(
        "a".into(),
        vec![Term {
            item_code: "a".into(),
            ..Default::default()
        }],
        vec![Week {
            term: "a".into(),
            start_date: "2026-09-22".into(),
            end_date: "2026-09-28".into(),
            serial_number: 1,
            ..Default::default()
        }],
        [(1, WeeklySchedule::default())].into(),
        100,
    )
    .unwrap()
    .with_observations((90, 3), [(1, (95, 4))].into())
    .unwrap()
    .with_terms_observation((80, 2))
    .unwrap();
    f.client
        .repository
        .with_sqlite(|repo| {
            let fence = repo.begin_fence()?;
            let _ = repo.commit_with_fence(
                &fence,
                &scope,
                CachePayload::ImportedSchedules(vec![semester.clone()]),
                CacheObservation {
                    source_at: 100,
                    attempted_at: 100,
                },
                CacheWriteMode::ReplaceComplete,
            )?;
            Ok(())
        })
        .unwrap();
    f.client.sync_imported_schedules_with_cache(&s).unwrap();
    let entry = s.get_kv(DOMAIN, "schedule.a").unwrap().unwrap();
    assert_eq!(entry.version.updated_at, 100_000);
    assert_eq!(
        serde_json::from_str::<CachedSemesterSchedule>(&entry.value_json.unwrap()).unwrap(),
        semester
    );
    let mut newer = semester;
    newer.fetched_at = 110;
    s.set_kv(
        DOMAIN,
        "schedule.a",
        Some(serde_json::to_string(&newer).unwrap()),
        110_000,
    )
    .unwrap();
    f.client.sync_imported_schedules_with_cache(&s).unwrap();
    let record = f
        .client
        .repository
        .with_sqlite(|repo| repo.read(&scope, 120))
        .unwrap()
        .unwrap();
    let CachePayload::ImportedSchedules(values) = record.payload else {
        panic!()
    };
    assert_eq!(values, [newer]);
    f.finish();
}

#[tokio::test]
async fn 未确认的删除可再次拉取且本机后续修改使确认失效() {
    let f = fixture();
    let s = setup(&f);
    let (e, key) = create_vault("甲").unwrap();
    s.bind_vault(&e).unwrap();
    s.record_secret_changed("mail_password", true, 2).unwrap();
    let device = Uuid::new_v4();
    let name = format!("sec_{}.enc", device.simple());
    let raw = serde_json::to_vec(
        &json!({"schema":1,"domain":SECRETS.slug(),"publisher":device,"entries":{
            "mail_password":{"updated_at":5,"device_id":device,"sequence":1,"value":null}
        }}),
    )
    .unwrap();
    let bytes = encrypt_payload(
        &key,
        KeyPurpose::Secrets,
        e.vault_id,
        e.key_id,
        SECRETS.slug(),
        device,
        &name,
        &raw,
    )
    .unwrap();
    for applied in [false, true] {
        let mut local = BTreeMap::new();
        if applied {
            convert(&f);
        } else {
            base(&f);
            local.insert("mail_password".into(), SecretValue::new("synthetic-old"));
        }
        path(&f, false);
        list(&f, &[listed(&name, &bytes)]);
        f.memory_get(bytes.len(), bytes.clone());
        let result = f
            .client
            .sync_secrets_vault(&s, &key, local, false, false, 7)
            .await
            .unwrap();
        assert_eq!(result.keys_to_delete, ["mail_password"]);
        let token = result.apply_token.unwrap();
        if applied {
            s.record_secret_changed("mail_password", true, 9).unwrap();
            assert_eq!(
                s.confirm_secrets_applied(token),
                Err(crate::cache::CacheError::Superseded)
            );
        }
        assert!(s.remote_cursors(SECRETS).unwrap().is_empty());
    }
    f.finish();
}

#[tokio::test]
async fn 退出后不得再初始化保险库() {
    let f = fixture();
    let s = setup(&f);
    s.deactivate().unwrap();
    assert_eq!(
        f.client.init_sync_vault(&s, "甲", 1).await.unwrap_err(),
        CloudSyncError::Local(crate::cache::CacheError::Inactive)
    );
    f.finish();
}
