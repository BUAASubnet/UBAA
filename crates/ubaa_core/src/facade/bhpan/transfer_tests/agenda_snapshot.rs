use super::*;
use crate::{
    agenda::AgendaStore,
    agenda::sync::publication::Publication,
    facade::{AccountFence, AgendaSyncAction, AgendaSyncService, AgendaSyncStatus},
};
fn t(value: &str) -> crate::domain::agenda::AgendaTime {
    crate::domain::agenda::AgendaTime::new(value.parse().unwrap())
}
fn event() -> crate::domain::agenda::AgendaItem {
    use crate::domain::agenda::*;
    AgendaItem::new(
        AgendaContent {
            kind: AgendaKind::Event,
            title: "合成日程".into(),
            location: None,
            notes: None,
            color: None,
            start: Some(t("2026-11-05T09:00:00+08:00")),
            end: Some(t("2026-11-05T10:00:00+08:00")),
            all_day: false,
            due: None,
            course_key: None,
            course_name: None,
        },
        t("2026-11-05T00:00:00+08:00"),
    )
}
fn store(f: &mut Fixture) -> AgendaStore {
    let guard = AccountFence::new(1);
    let store =
        AgendaStore::open_shared(&f.root, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", guard.clone())
            .unwrap();
    f.client.bind_account_fence(Some(guard));
    // 共享账号绑定会撤销旧云盘资格，在新的账号代次中恢复夹具的已登录状态。
    let mut bhpan = f.client.lock_bhpan();
    bhpan.binding = Some(f.client.bhpan_binding());
    bhpan.token = Some(SecretValue::new("personal-fixture"));
    store
}
fn entry(id: &str, name: &str, size: i64) -> serde_json::Value {
    let rev = if id.ends_with("created") || id.contains("own-") {
        "upload-revision"
    } else {
        "r"
    };
    json!({"id":id,"name":name,"size":size,"rev":rev,"created_at":"2026-11-05T01:00:00Z","modified_at":"2026-11-05T01:00:00Z"})
}
fn attr(f: &Fixture, rev: &str) {
    f.transport.add(HttpMethod::Post,"/api/efast/v1/dir/attribute",Some(json!({"docid":"gns://fixture/target"})),
    &serde_json::to_vec(&json!({"id":"gns://fixture/target","rev":rev,"name":"agenda_snapshots","modified":1,"modified_at":"2026-11-05T01:00:00Z"})).unwrap());
}
fn locate(f: &Fixture, files: &[serde_json::Value], dirs: &[serde_json::Value]) {
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/owned-doc-lib",
        None,
        r#"[{"id":"gns://fixture/root","name":"个人"}]"#.as_bytes(),
    );
    locate_from_root(f, files, dirs);
}
fn locate_from_root(f: &Fixture, files: &[serde_json::Value], dirs: &[serde_json::Value]) {
    for (path, items) in [
        (
            "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Froot/sub_objects?limit=1000",
            vec![entry("gns://fixture/ubaa", "UBAA", -1)],
        ),
        (
            "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Fubaa/sub_objects?limit=1000",
            vec![entry("gns://fixture/target", "agenda_snapshots", -1)],
        ),
    ] {
        f.transport.add(
            HttpMethod::Get,
            path,
            None,
            &serde_json::to_vec(&json!({"dirs":items,"files":[],"next_marker":""})).unwrap(),
        );
    }
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Ftarget/sub_objects?limit=1000",
        None,
        &serde_json::to_vec(&json!({"dirs":dirs,"files":files,"next_marker":""})).unwrap(),
    );
}
#[tokio::test]
async fn 内存拉取快照并在重开后按目录与设备游标跳过下载() {
    let mut f = Fixture::new();
    let store = store(&mut f);
    std::fs::create_dir(f.root.join("source")).unwrap();
    let source =
        AgendaStore::open(&f.root.join("source"), "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb").unwrap();
    let mut item = event();
    source.create(item.clone()).unwrap();
    let snapshot = source.sync_snapshot().unwrap();
    let identity = Publication {
        publisher: snapshot.document().items[0].device_id,
        sequence: 2,
    };
    let name = identity.file_name();
    let body = identity.encode(snapshot.document()).unwrap();
    let length = body.len();
    locate(
        &f,
        &[
            entry(
                "gns://fixture/older",
                &Publication {
                    sequence: 1,
                    ..identity
                }
                .file_name(),
                100,
            ),
            entry(
                "gns://fixture/created",
                &name,
                i64::try_from(length).unwrap(),
            ),
        ],
        &[],
    );
    f.transport.add(HttpMethod::Post,"/api/efast/v1/file/osdownload",Some(json!({"docid":"gns://fixture/created","rev":"upload-revision","authtype":"QUERY_STRING"})),&serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","name":name,"size":length,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap());
    f.transport.push_object(ObjectStep {
        status: 200,
        etag: None,
        length: None,
        bytes: body,
    });
    let scratch = f.root.join("scratch");
    let mut service = AgendaSyncService::new(store.clone(), scratch.clone());
    let report = service
        .run(
            &f.client,
            AgendaSyncAction::Pull,
            t("2026-11-05T03:00:00+08:00"),
        )
        .await
        .unwrap();
    assert_eq!(report.status, AgendaSyncStatus::UpToDate);
    assert_eq!(report.pending_count, 0);
    item.locally_modified = false;
    assert_eq!(store.get(item.id).unwrap(), Some(item));
    assert!(!scratch.exists());
    assert_eq!(
        report.last_synced_at,
        Some(t("2026-11-05T03:00:00+08:00").datetime.timestamp_millis())
    );
    drop(service);
    check_reopened(&f, &name, length, report.last_synced_at).await;
    drop((source, store));
    f.finish();
}

async fn check_reopened(f: &Fixture, name: &str, length: usize, last_synced_at: Option<i64>) {
    let reopened = AgendaStore::open_shared(
        &f.root,
        "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa",
        f.client.account_fence().unwrap(),
    )
    .unwrap();
    let mut service = AgendaSyncService::new(reopened, f.root.join("scratch"));
    assert_eq!(service.last_synced_at().unwrap(), last_synced_at);
    attr(f, "r");
    let mut phases = service.subscribe_phase();
    let mut events = service.subscribe_events();
    let report = service
        .run(
            &f.client,
            AgendaSyncAction::Pull,
            t("2026-11-05T03:01:00+08:00"),
        )
        .await
        .unwrap();
    assert_eq!(report.changed_count, 0);
    assert!(phases.has_changed().unwrap());
    assert_eq!(
        *phases.borrow_and_update(),
        crate::facade::AgendaSyncPhase::Idle
    );
    assert!(matches!(
        events.try_recv(),
        Ok(crate::sync::SyncEvent::Phase {
            phase: crate::sync::SyncPhase::Connecting,
            ..
        })
    ));
    attr(f, "next");
    script_target_sub_objects(
        f,
        &[entry(
            "gns://fixture/created",
            name,
            i64::try_from(length).unwrap(),
        )],
    );
    let report = service
        .run(
            &f.client,
            AgendaSyncAction::Pull,
            t("2026-11-05T03:02:00+08:00"),
        )
        .await
        .unwrap();
    assert_eq!(report.pending_count, 0);
    assert_eq!(f.transport.object_calls.load(Ordering::SeqCst), 1);
}

#[cfg(target_os = "macos")]
#[test]
fn 系统禁止硬链接时仍可拉取云端日程() {
    let output = std::process::Command::new("/usr/bin/sandbox-exec")
        .args(["-p", "(version 1)(allow default)(deny file-link)"])
        .arg(std::env::current_exe().unwrap())
        .arg(format!(
            "{}::内存拉取快照并在重开后按目录与设备游标跳过下载",
            module_path!().strip_prefix("ubaa_core::").unwrap()
        ))
        .args(["--exact", "--nocapture"])
        .output()
        .unwrap();
    assert!(
        output.status.success(),
        "禁止硬链接后的同步失败：\n{}\n{}",
        String::from_utf8_lossy(&output.stdout),
        String::from_utf8_lossy(&output.stderr)
    );
}

#[tokio::test]
async fn 快照发布只新建独立文件并在最终登记后读取当前版本正文确认() {
    let mut f = Fixture::new();
    let store = store(&mut f);
    store.create(event()).unwrap();
    let sent = store.sync_snapshot().unwrap();
    let identity = Publication {
        publisher: sent.document().items[0].device_id,
        sequence: 1,
    };
    let name = identity.file_name();
    let body = identity.encode(sent.document()).unwrap();
    let length = body.len() as u64;
    locate(&f, &[], &[]);
    f.transport.add(HttpMethod::Post,"/api/efast/v1/file/osbeginupload",Some(json!({"docid":"gns://fixture/target","length":length,"name":name,"ondup":1})),&serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","authrequest":["PUT",OBJECT,"Authorization: object-only"]})).unwrap());
    f.transport.push_object(ObjectStep::ok(length));
    f.end(b"{}");
    attr(&f, "published");
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Ftarget/sub_objects?limit=1000",
        None,
        &serde_json::to_vec(&json!({
            "dirs": [],
            "files": [entry(
                "gns://fixture/created",
                &name,
                i64::try_from(length).unwrap(),
            )],
            "next_marker": ""
        }))
        .unwrap(),
    );
    f.transport.add(HttpMethod::Post,"/api/efast/v1/file/osdownload",Some(json!({"docid":"gns://fixture/created","rev":"upload-revision","authtype":"QUERY_STRING"})),&serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","name":name,"size":length,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap());
    f.transport.push_object(ObjectStep {
        status: 200,
        etag: None,
        length: None,
        bytes: body,
    });
    let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
    let report = service
        .run(
            &f.client,
            AgendaSyncAction::Push,
            t("2026-11-05T03:00:00+08:00"),
        )
        .await
        .unwrap();
    assert_eq!(report.status, AgendaSyncStatus::UpToDate);
    assert_eq!(report.pending_count, 0);
    assert!(!store.sync_enabled().unwrap());
    drop(service);
    drop(store);
    f.finish();
}
#[tokio::test]
async fn 同步目录中的子目录或非法快照名计入杂项并保留本机数据() {
    for folder in [true, false] {
        let mut f = Fixture::new();
        let store = store(&mut f);
        let item = event();
        store.create(item.clone()).unwrap();
        let invalid = entry(
            "gns://fixture/unexpected",
            "unexpected",
            if folder { -1 } else { 5 },
        );
        locate(
            &f,
            &if folder {
                vec![]
            } else {
                vec![invalid.clone()]
            },
            &if folder { vec![invalid] } else { vec![] },
        );
        let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
        let report = service
            .run(
                &f.client,
                AgendaSyncAction::Pull,
                t("2026-11-05T03:00:00+08:00"),
            )
            .await;
        let report = report.unwrap();
        assert_eq!(report.status, AgendaSyncStatus::Pending);
        assert_eq!(report.stray_count, 1);
        assert_eq!(store.get(item.id).unwrap(), Some(item));
        assert_eq!(store.unsynced_count().unwrap(), 1);
        drop(service);
        drop(store);
        f.finish();
    }
}

#[tokio::test]
async fn 确认创建两级目录后直接复用句柄不再重复从根查找() {
    let mut f = Fixture::new();
    let store = store(&mut f);
    store.create(event()).unwrap();
    let sent = store.sync_snapshot().unwrap();
    let identity = Publication {
        publisher: sent.document().items[0].device_id,
        sequence: 1,
    };
    let name = identity.file_name();
    let body = identity.encode(sent.document()).unwrap();
    let length = body.len() as u64;
    script_create(&f, false);
    attr(&f, "created");
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Ftarget/sub_objects?limit=1000",
        None,
        br#"{"dirs":[],"files":[],"next_marker":""}"#,
    );
    f.transport.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osbeginupload",
        Some(json!({"docid":"gns://fixture/target","length":length,"name":name,"ondup":1})),
        &serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","authrequest":["PUT",OBJECT,"Authorization: object-only"]})).unwrap(),
    );
    f.transport.push_object(ObjectStep::ok(length));
    f.end(b"{}");
    attr(&f, "published");
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Ftarget/sub_objects?limit=1000",
        None,
        &serde_json::to_vec(&json!({
            "dirs": [],
            "files": [entry("gns://fixture/created", &name, i64::try_from(length).unwrap())],
            "next_marker": ""
        }))
        .unwrap(),
    );
    f.transport.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osdownload",
        Some(json!({"docid":"gns://fixture/created","rev":"upload-revision","authtype":"QUERY_STRING"})),
        &serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","name":name,"size":length,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap(),
    );
    f.transport.push_object(ObjectStep {
        status: 200,
        etag: None,
        length: None,
        bytes: body,
    });
    let scope = f.client.agenda_sync_scope().unwrap();
    let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
    let report = service
        .run_confirmed(&f.client, &scope, t("2026-11-05T03:00:00+08:00"))
        .await
        .unwrap();
    assert_eq!(report.status, AgendaSyncStatus::UpToDate);
    assert_eq!(report.pending_count, 0);
    assert!(store.sync_enabled().unwrap());
    assert_eq!(service.phase(), crate::facade::AgendaSyncPhase::Idle);
    drop((service, store));
    f.finish();
}

fn script_download(f: &Fixture, docid: &str, rev: &str, name: &str, bytes: Vec<u8>) {
    let size = bytes.len() as u64;
    f.transport.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osdownload",
        Some(json!({"docid": docid, "rev": rev, "authtype": "QUERY_STRING"})),
        &serde_json::to_vec(&json!({
            "docid": docid,
            "rev": rev,
            "name": name,
            "size": size,
            "authrequest": ["GET", OBJECT, "Authorization: object-only"]
        }))
        .unwrap(),
    );
    f.transport.push_object(ObjectStep {
        status: 200,
        etag: None,
        length: None,
        bytes,
    });
}

fn script_upload(f: &Fixture, docid: &str, name: &str, len: u64, end_body: &[u8]) {
    f.transport.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osbeginupload",
        Some(json!({"docid": "gns://fixture/target", "length": len, "name": name, "ondup": 1})),
        &serde_json::to_vec(&json!({
            "docid": docid,
            "rev": "upload-revision",
            "authrequest": ["PUT", OBJECT, "Authorization: object-only"]
        }))
        .unwrap(),
    );
    f.transport.push_object(ObjectStep::ok(len));
    f.transport.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osendupload",
        Some(json!({"docid": docid, "rev": "upload-revision"})),
        end_body,
    );
}

fn script_target_sub_objects(f: &Fixture, files: &[serde_json::Value]) {
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Ftarget/sub_objects?limit=1000",
        None,
        &serde_json::to_vec(&json!({"dirs": [], "files": files, "next_marker": ""})).unwrap(),
    );
}

#[tokio::test]
async fn 上传后核对不重复请求未变化的其它设备元数据与正文() {
    let mut f = Fixture::new();
    let store = store(&mut f);
    std::fs::create_dir(f.root.join("peer")).unwrap();
    let peer_store =
        AgendaStore::open(&f.root.join("peer"), "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb").unwrap();
    peer_store.create(event()).unwrap();
    let peer_snapshot = peer_store.sync_snapshot().unwrap();
    let peer_id = Publication {
        publisher: peer_snapshot.document().items[0].device_id,
        sequence: 1,
    };
    let peer_name = peer_id.file_name();
    let peer_body = peer_id.encode(peer_snapshot.document()).unwrap();
    let peer_len = peer_body.len() as u64;

    store.create(event()).unwrap();
    let own_snapshot = store.sync_snapshot().unwrap();
    let own_id = Publication {
        publisher: own_snapshot.document().items[0].device_id,
        sequence: 1,
    };
    let own_name = own_id.file_name();
    // 合并 peer_item 之后再上传时，上传文档包含 peer_item + own_item。
    let merged_doc = peer_snapshot
        .document()
        .clone()
        .merge(own_snapshot.document())
        .unwrap();
    let own_body = own_id.encode(&merged_doc).unwrap();
    let own_len = own_body.len() as u64;

    let peer_entry = entry(
        "gns://fixture/peer",
        &peer_name,
        i64::try_from(peer_len).unwrap(),
    );
    locate(&f, std::slice::from_ref(&peer_entry), &[]);
    script_download(&f, "gns://fixture/peer", "r", &peer_name, peer_body);
    script_upload(&f, "gns://fixture/created", &own_name, own_len, b"{}");
    attr(&f, "published");
    // 读回阶段：只列举一次目标目录，peer 不重拉 metadata 也不重下载。
    script_target_sub_objects(
        &f,
        &[
            peer_entry,
            entry(
                "gns://fixture/created",
                &own_name,
                i64::try_from(own_len).unwrap(),
            ),
        ],
    );
    script_download(
        &f,
        "gns://fixture/created",
        "upload-revision",
        &own_name,
        own_body,
    );
    let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
    let report = service
        .run(
            &f.client,
            AgendaSyncAction::Push,
            t("2026-11-05T03:00:00+08:00"),
        )
        .await
        .unwrap();
    assert_eq!(report.status, AgendaSyncStatus::UpToDate);
    assert_eq!(report.pending_count, 0);
    drop((service, peer_store, store));
    f.finish();
}

#[tokio::test]
async fn 确认上传后只将超出保留上限的本设备旧快照移入回收站且清理失败不影响同步() {
    let mut f = Fixture::new();
    let store = store(&mut f);
    let peer_pub = Publication {
        publisher: uuid::Uuid::from_u128(u128::MAX),
        sequence: 1,
    };
    let peer_name = peer_pub.file_name();
    let peer_body = peer_pub
        .encode(&crate::agenda::sync::AgendaSyncDocument::default())
        .unwrap();
    let peer_len = peer_body.len() as u64;
    let peer_entry = entry(
        "gns://fixture/peer-1",
        &peer_name,
        i64::try_from(peer_len).unwrap(),
    );
    let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
    let mut uploaded_entries: Vec<(u64, serde_json::Value, Vec<u8>)> = Vec::new();
    for seq in 1..=5u64 {
        store.create(event()).unwrap();
        let snap = store.sync_snapshot().unwrap();
        let own_pub = Publication {
            publisher: snap.document().items[0].device_id,
            sequence: seq,
        };
        let seq_name = own_pub.file_name();
        let seq_body = own_pub.encode(snap.document()).unwrap();
        let seq_len = seq_body.len() as u64;
        let docid = format!("gns://fixture/own-{seq}");

        let mut before_files: Vec<_> = uploaded_entries
            .iter()
            .map(|(_, entry, _)| entry.clone())
            .collect();
        before_files.push(peer_entry.clone());
        if seq == 1 {
            locate(&f, &before_files, &[]);
            script_download(
                &f,
                "gns://fixture/peer-1",
                "r",
                &peer_name,
                peer_body.clone(),
            );
        } else {
            attr(&f, "changed");
            script_target_sub_objects(&f, &before_files);
        }
        script_upload(&f, &docid, &seq_name, seq_len, b"{}");

        uploaded_entries.push((
            seq,
            entry(&docid, &seq_name, i64::try_from(seq_len).unwrap()),
            seq_body.clone(),
        ));
        let mut after_files: Vec<_> = uploaded_entries
            .iter()
            .map(|(_, entry, _)| entry.clone())
            .collect();
        after_files.push(peer_entry.clone());
        attr(&f, "published");
        script_target_sub_objects(&f, &after_files);
        script_download(&f, &docid, "upload-revision", &seq_name, seq_body);
        script_retention_cleanup(&f, seq);

        let report = service
            .run(
                &f.client,
                AgendaSyncAction::Push,
                t("2026-11-05T03:00:00+08:00"),
            )
            .await
            .unwrap();
        assert_eq!(report.status, AgendaSyncStatus::UpToDate);
        assert_eq!(report.pending_count, 0);
    }
    drop((service, store));
    f.finish();
}

fn script_retention_cleanup(f: &Fixture, seq: u64) {
    if seq == 4 {
        // 保留 4, 3, 2；尝试清理 1，故意让它失败以保留到 seq 5 验证。
        f.transport.add(
            HttpMethod::Post,
            "/api/efast/v1/file/delete",
            Some(json!({"docid": "gns://fixture/own-1"})),
            b"{}",
        );
        f.transport.status(500);
    } else if seq == 5 {
        // 保留 5, 4, 3；清理 2 成功，1 失败，仍保留整个同步为 UpToDate。
        f.transport.add(
            HttpMethod::Post,
            "/api/efast/v1/file/delete",
            Some(json!({"docid": "gns://fixture/own-2"})),
            b"{}",
        );
        f.transport.add(
            HttpMethod::Post,
            "/api/efast/v1/file/delete",
            Some(json!({"docid": "gns://fixture/own-1"})),
            b"{}",
        );
        f.transport.status(500);
    }
}

fn script_create(f: &Fixture, uncertain: bool) {
    // 初始探测：个人根存在，缺少 UBAA 与 agenda_snapshots。
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/owned-doc-lib",
        None,
        r#"[{"id":"gns://fixture/root","name":"个人"}]"#.as_bytes(),
    );
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Froot/sub_objects?limit=1000",
        None,
        br#"{"dirs":[],"files":[],"next_marker":""}"#,
    );
    f.transport.add(
        HttpMethod::Post,
        "/api/efast/v1/dir/create",
        Some(json!({"docid":"gns://fixture/root","name":"UBAA","ondup":1})),
        br#"{"docid":"gns://fixture/ubaa"}"#,
    );
    if uncertain {
        f.transport.status(500);
        f.transport.add(HttpMethod::Get,
            "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Froot/sub_objects?limit=1000",None,
            &serde_json::to_vec(&json!({"dirs":[entry("gns://fixture/ubaa","UBAA",-1)],"files":[],"next_marker":""})).unwrap());
    }
    f.transport.add(
        HttpMethod::Post,
        "/api/efast/v1/dir/create",
        Some(json!({"docid":"gns://fixture/ubaa","name":"agenda_snapshots","ondup":1})),
        br#"{"docid":"gns://fixture/target"}"#,
    );
}

#[tokio::test]
async fn 父目录回执不明后只读确认并在同轮创建子目录() {
    let mut f = Fixture::new();
    let store = store(&mut f);
    script_create(&f, true);
    attr(&f, "created");
    script_target_sub_objects(&f, &[]);
    let scope = f.client.agenda_sync_scope().unwrap();
    let mut service = AgendaSyncService::new(store, f.root.join("scratch"));
    let report = service
        .run_confirmed(&f.client, &scope, t("2026-11-05T03:00:00+08:00"))
        .await
        .unwrap();
    assert_eq!(report.status, AgendaSyncStatus::UpToDate);
    drop(service);
    f.finish();
}

#[tokio::test]
async fn 大快照按列表版本下载并清理临时正文() {
    let mut f = Fixture::new();
    let store = store(&mut f);
    let identity = Publication {
        publisher: uuid::Uuid::new_v4(),
        sequence: 1,
    };
    let name = identity.file_name();
    let mut body = identity
        .encode(&crate::agenda::sync::AgendaSyncDocument::default())
        .unwrap();
    body.resize(MAX_SYNC_MEMORY_BYTES + 1, b' ');
    locate(
        &f,
        &[entry(
            "gns://fixture/large",
            &name,
            i64::try_from(body.len()).unwrap(),
        )],
        &[],
    );
    script_download(&f, "gns://fixture/large", "r", &name, body);
    let scratch = f.root.join("scratch");
    let mut service = AgendaSyncService::new(store, scratch.clone());
    let report = service
        .run(
            &f.client,
            AgendaSyncAction::Pull,
            t("2026-11-05T03:00:00+08:00"),
        )
        .await
        .unwrap();
    assert_eq!(report.status, AgendaSyncStatus::UpToDate);
    assert_eq!(std::fs::read_dir(&scratch).unwrap().count(), 0);
    drop(service);
    f.finish();
}

#[tokio::test]
async fn 同名同大小快照版本改变后重新校验且损坏不推进游标() {
    let mut f = Fixture::new();
    let store = store(&mut f);
    let identity = Publication {
        publisher: uuid::Uuid::new_v4(),
        sequence: 1,
    };
    let name = identity.file_name();
    let body = identity
        .encode(&crate::agenda::sync::AgendaSyncDocument::default())
        .unwrap();
    let mut file = entry(
        "gns://fixture/file",
        &name,
        i64::try_from(body.len()).unwrap(),
    );
    locate(&f, std::slice::from_ref(&file), &[]);
    script_download(&f, "gns://fixture/file", "r", &name, body.clone());
    let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
    let first = t("2026-11-05T03:00:00+08:00");
    service
        .run(&f.client, AgendaSyncAction::Pull, first)
        .await
        .unwrap();
    file["rev"] = json!("changed");
    for corrupt in [true, false] {
        attr(&f, "next");
        script_target_sub_objects(&f, std::slice::from_ref(&file));
        script_download(
            &f,
            "gns://fixture/file",
            "changed",
            &name,
            if corrupt {
                vec![0; body.len()]
            } else {
                body.clone()
            },
        );
        let result = service
            .run(
                &f.client,
                AgendaSyncAction::Pull,
                t("2026-11-05T03:01:00+08:00"),
            )
            .await;
        if corrupt {
            assert!(result.is_err());
            assert_eq!(
                service.last_synced_at().unwrap(),
                Some(first.datetime.timestamp_millis())
            );
        } else {
            assert_eq!(result.unwrap().status, AgendaSyncStatus::UpToDate);
        }
    }
    drop((service, store));
    f.finish();
}
