use super::*;
use crate::facade::{
    AccountFence, CloudSyncError, FolderCursor, KvSyncDocument,
    SyncDomain::{self, Preferences as PREF},
    SyncStatus, UserDb,
};
use uuid::Uuid;
const ALIAS: &str = "0123456789abcdef0123456789abcdef";

fn setup(f: &Fixture) -> UserDb {
    let guard = AccountFence::new(1);
    let s = UserDb::open_shared(
        &f.root,
        ALIAS,
        &crate::crypto::AccountKey::from_bytes([4; 32]),
        guard.clone(),
    )
    .unwrap();
    f.client.bind_account_fence(Some(guard));
    let mut bhpan = f.client.lock_bhpan();
    bhpan.binding = Some(f.client.bhpan_binding());
    bhpan.token = Some(SecretValue::new("personal-fixture"));
    s.set_master_enabled(true).unwrap();
    s
}
fn base(f: &Fixture) {
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/owned-doc-lib",
        None,
        br#"[{"id":"root","name":"root"}]"#,
    );
    convert(f);
}
fn convert(f: &Fixture) {
    f.post(
        "/api/efast/v1/file/convertpath",
        json!({"docid":"root"}),
        &json!({"namepath":"root"}),
    );
}
fn path(f: &Fixture, agenda: bool) {
    let (path, name) = if agenda {
        ("agenda_snapshots", "agenda_snapshots")
    } else {
        ("sync/state", "state")
    };
    f.post(
        "/api/efast/v1/file/getinfobypath",
        json!({"namepath":format!("root/UBAA/{path}")}),
        &json!({"name":name,"docid":"folder","size":-1,"rev":"d","modified":1,"client_mtime":1}),
    );
}
fn list(f: &Fixture, files: &[Value]) {
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/folder/sub_objects?limit=1000",
        None,
        &serde_json::to_vec(&json!({"files":files,"dirs":[],"next_marker":""})).unwrap(),
    );
}
fn file(name: &str, size: usize) -> Value {
    let id = if name.starts_with("pref_") {
        "file"
    } else {
        name
    };
    json!({"id":id,"name":name,"size":size,"rev":"r","created_at":"2026-11-05T01:00:00Z","modified_at":"2026-11-05T01:00:00Z"})
}
fn attr(f: &Fixture, rev: &str) {
    f.post("/api/efast/v1/dir/attribute",json!({"docid":"folder"}),&json!({"id":"folder","name":"state","rev":rev,"modified":1,"modified_at":"2026-11-05T01:00:00Z"}));
}
#[tokio::test]
async fn 首次探测共用个人根且只列举一次() {
    let f = Fixture::new();
    base(&f);
    path(&f, true);
    path(&f, false);
    let id = Uuid::new_v4().simple();
    list(
        &f,
        &[
            file(&format!("pref_{id}.json.gz"), 1),
            file(&format!("key_{id}.json"), 2),
            file("unknown", 2),
        ],
    );
    let result = f.client.detect_cloud_sync_presence().await.unwrap();
    assert!(result.has_agenda && result.has_preferences && result.has_encrypted_vault);
    assert_eq!(
        result.available_domains,
        [SyncDomain::Agenda, PREF, SyncDomain::SecretsVault]
    );
    f.finish();
}
#[tokio::test]
async fn 只下载变化版本并跳过未变化目录() {
    let f = Fixture::new();
    let store = setup(&f);
    let other = UserDb::open(
        &f.root,
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        &crate::crypto::AccountKey::from_bytes([4; 32]),
    )
    .unwrap();
    other.set_kv(PREF, "accent", Some("1".into()), 5).unwrap();
    let p = other.prepare_kv_publish(PREF, 6).unwrap().unwrap();
    let id = p.document.publisher;
    let files = [
        file(&KvSyncDocument::filename(id), p.bytes.len()),
        file("unexpected", 1),
        file(&format!("priv_{}.enc", id.simple()), 1),
    ];
    base(&f);
    path(&f, false);
    list(&f, &files);
    f.memory_get(p.bytes.len(), p.bytes);
    let report = f.client.pull_preferences(&store, 7).await.unwrap();
    assert_eq!(report.stray_count, 1);
    assert_eq!(store.list_kv(PREF).unwrap().len(), 1);
    attr(&f, "d");
    assert_eq!(
        f.client
            .pull_preferences(&store, 8)
            .await
            .unwrap()
            .last_synced_at,
        Some(8)
    );
    attr(&f, "e");
    list(&f, &files);
    f.client.pull_preferences(&store, 9).await.unwrap();
    f.finish();
}
#[tokio::test]
async fn 首次覆盖后使用条件写入且冲突不重试() {
    let f = Fixture::new();
    let store = setup(&f);
    store
        .merge_remote_kv_documents(
            PREF,
            vec![],
            FolderCursor {
                docid: "folder".into(),
                dir_rev: "d".into(),
            },
            0,
            1,
        )
        .unwrap();
    for cas in [false, true] {
        store.set_kv(PREF, "accent", Some("1".into()), 5).unwrap();
        let p = store.prepare_kv_publish(PREF, 6).unwrap().unwrap();
        store.clear_pending(PREF).unwrap();
        attr(&f, "d");
        let len = p.bytes.len();
        if cas {
            f.post(
                BEGIN,
                json!({"docid":"file","name":"","length":len,"ondup":1,"editedrev":"r"}),
                &json!({"code":403_002_203}),
            );
            f.transport.status(403);
            base(&f);
            path(&f, false);
            list(
                &f,
                &[file(&KvSyncDocument::filename(p.document.publisher), len)],
            );
            assert_eq!(
                f.client.push_preferences(&store, false, 9).await,
                Err(CloudSyncError::Conflict)
            );
            assert_eq!(
                store.domain_summary(PREF).unwrap().status,
                SyncStatus::Pending
            );
        } else {
            f.post(BEGIN,json!({"docid":"folder","name":KvSyncDocument::filename(p.document.publisher),"length":len,"ondup":3}),
            &json!({"docid":"file","rev":"r","authrequest":["PUT",OBJECT,"Authorization: object-only"]}));
            f.transport.push_object(ObjectStep::ok(len as u64));
            f.post(
                "/api/efast/v1/file/osendupload",
                json!({"docid":"file","rev":"r"}),
                &json!({}),
            );
            assert_eq!(
                f.client
                    .push_preferences(&store, false, 7)
                    .await
                    .unwrap()
                    .pending_count,
                0
            );
        }
    }
    f.finish();
}
#[tokio::test]
async fn 重开后通过版本或摘要核对回执不重传() {
    for expected in [false, true] {
        let f = Fixture::new();
        let s = setup(&f);
        s.set_kv(PREF, "accent", None, 3).unwrap();
        let p = s.prepare_kv_publish(PREF, 4).unwrap().unwrap();
        if expected {
            s.expect_revision(PREF, p.attempt, "file", "r").unwrap();
        }
        drop(s);
        let s = UserDb::open_shared(
            &f.root,
            ALIAS,
            &crate::crypto::AccountKey::from_bytes([4; 32]),
            f.client.account_fence().unwrap(),
        )
        .unwrap();
        base(&f);
        path(&f, false);
        list(
            &f,
            &[file(
                &KvSyncDocument::filename(p.document.publisher),
                p.bytes.len(),
            )],
        );
        if !expected {
            f.memory_get(p.bytes.len(), p.bytes);
        }
        assert_eq!(
            f.client
                .push_preferences(&s, false, 6)
                .await
                .unwrap()
                .pending_count,
            0
        );
        f.finish();
    }
}
#[test]
fn 希冀关联按作业双向同步() {
    let f = Fixture::new();
    let _events = f.bind_cache_for_write_event();
    f.client.set_judge_link("term", "a", false).unwrap();
    let s = setup(&f);
    let key = "judge_override.term.a";
    assert!(s.get_kv(PREF, key).unwrap().unwrap().version.updated_at > 0);
    f.client.set_judge_link("term", "b", false).unwrap();
    s.set_kv(PREF, key, None, 6).unwrap();
    assert_eq!(f.client.read_judge_overrides("term").unwrap(), ["b"]);
    f.client.set_judge_link("term", "b", true).unwrap();
    assert_eq!(
        s.get_kv(PREF, "judge_override.term.b")
            .unwrap()
            .unwrap()
            .value_json
            .as_deref(),
        Some("true")
    );
    f.finish();
}

#[tokio::test]
async fn 同步关闭或切换账号时不访问云盘() {
    let f = Fixture::new();
    let s = setup(&f);
    s.set_domain_enabled(PREF, false).unwrap();
    assert_eq!(
        f.client.pull_preferences(&s, 2).await,
        Err(CloudSyncError::Disabled)
    );
    s.set_domain_enabled(PREF, true).unwrap();
    s.disable_sync().unwrap();
    assert_eq!(
        f.client.push_preferences(&s, true, 3).await,
        Err(CloudSyncError::Disabled)
    );
    s.set_master_enabled(true).unwrap();
    f.client.bind_account_fence(Some(AccountFence::new(2)));
    assert_eq!(
        f.client.push_preferences(&s, false, 4).await,
        Err(CloudSyncError::Local(crate::cache::CacheError::Superseded))
    );
    f.finish();
}

#[tokio::test]
async fn 意外版本保留待核对记录直到显式覆盖且每次只下载一次() {
    let f = Fixture::new();
    let s = setup(&f);
    s.set_kv(PREF, "accent", Some("2".into()), 5).unwrap();
    let p = s.prepare_kv_publish(PREF, 6).unwrap().unwrap();
    let name = KvSyncDocument::filename(p.document.publisher);
    let mut different = p.document.clone();
    let entry = different.entries.get_mut("accent").unwrap();
    entry.updated_at = 1;
    entry.value = Some(1.into());
    let bytes = different.encode().unwrap();
    for force in [false, true] {
        if force {
            convert(&f);
        } else {
            base(&f);
        }
        path(&f, false);
        list(&f, &[file(&name, bytes.len())]);
        f.memory_get(bytes.len(), bytes.clone());
        if !force {
            assert_eq!(
                f.client.push_preferences(&s, false, 7).await,
                Err(CloudSyncError::Conflict)
            );
            assert_eq!(
                s.domain_summary(PREF).unwrap().status,
                SyncStatus::OutcomeUnknown
            );
            continue;
        }
        f.post(BEGIN,json!({"docid":"folder","name":name,"length":p.bytes.len(),"ondup":3}),
            &json!({"docid":"file","rev":"new","authrequest":["PUT",OBJECT,"Authorization: object-only"]}));
        f.transport
            .push_object(ObjectStep::ok(p.bytes.len() as u64));
        f.post(
            "/api/efast/v1/file/osendupload",
            json!({"docid":"file","rev":"new"}),
            &json!({}),
        );
        assert_eq!(
            f.client
                .push_preferences(&s, true, 8)
                .await
                .unwrap()
                .pending_count,
            0
        );
    }
    f.finish();
}

mod encrypted;
