use super::*;
use crate::{
    agenda::AgendaStore,
    agenda::sync::publication::Publication,
    facade::{AgendaSyncAction, AgendaSyncService, AgendaSyncStatus, SharedAccountGuard},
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
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(f.root.join(name), value).unwrap();
    }
    let guard = SharedAccountGuard::new(&f.root, 1).unwrap();
    let store =
        AgendaStore::open_shared(&f.root, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", guard.clone())
            .unwrap();
    f.client.bind_shared_account(Some(guard));
    store
}
fn entry(id: &str, name: &str, size: i64) -> serde_json::Value {
    json!({"id":id,"name":name,"size":size,"rev":"r","created_at":"2026-11-05T01:00:00Z","modified_at":"2026-11-05T01:00:00Z"})
}
fn locate(f: &Fixture, files: &[serde_json::Value], dirs: &[serde_json::Value]) {
    f.transport.script.add(
        HttpMethod::Get,
        "/api/efast/v1/owned-doc-lib",
        None,
        r#"[{"id":"gns://fixture/root","name":"个人"}]"#.as_bytes(),
    );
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
        f.transport.script.add(
            HttpMethod::Get,
            path,
            None,
            &serde_json::to_vec(&json!({"dirs":items,"files":[],"next_marker":""})).unwrap(),
        );
    }
    f.transport.script.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Ftarget/sub_objects?limit=1000",
        None,
        &serde_json::to_vec(&json!({"dirs":dirs,"files":files,"next_marker":""})).unwrap(),
    );
}
#[tokio::test]
async fn 拉取已有快照合并日程并清理临时正文() {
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
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/file/metadata",
        Some(json!({"docid":"gns://fixture/created"})),
        &serde_json::to_vec(
            &json!({"docid":"gns://fixture/created","rev":"snapshot-r","name":name,"size":length}),
        )
        .unwrap(),
    );
    f.transport.script.add(HttpMethod::Post,"/api/efast/v1/file/osdownload",Some(json!({"docid":"gns://fixture/created","rev":"snapshot-r","authtype":"QUERY_STRING"})),&serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"snapshot-r","name":name,"size":length,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap());
    f.transport.objects.lock().unwrap().push_back(ObjectStep {
        status: 200,
        etag: None,
        length: None,
        bytes: body,
    });
    let scratch = f.root.join("scratch");
    let mut service = AgendaSyncService::new(store.clone(), scratch.clone());
    let report = service
        .run(
            &mut f.client,
            AgendaSyncAction::Pull,
            t("2026-11-05T03:00:00+08:00"),
        )
        .await
        .unwrap();
    assert_eq!(report.status, AgendaSyncStatus::UpToDate);
    assert_eq!(report.pending_count, 0);
    item.locally_modified = false;
    assert_eq!(store.get(item.id).unwrap(), Some(item));
    assert_eq!(std::fs::read_dir(scratch).unwrap().count(), 0);
    assert_eq!(f.transport.object_calls.load(Ordering::SeqCst), 1);
    drop((service, source, store));
    f.finish();
}

#[cfg(target_os = "macos")]
#[test]
fn 系统禁止硬链接时仍可拉取云端日程() {
    let output = std::process::Command::new("/usr/bin/sandbox-exec")
        .args(["-p", "(version 1)(allow default)(deny file-link)"])
        .arg(std::env::current_exe().unwrap())
        .arg(format!(
            "{}::拉取已有快照合并日程并清理临时正文",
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
    f.transport.script.add(HttpMethod::Post,"/api/efast/v1/file/osbeginupload",Some(json!({"docid":"gns://fixture/target","length":length,"name":name,"ondup":1})),&serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","authrequest":["PUT",OBJECT,"Authorization: object-only"]})).unwrap());
    f.transport
        .objects
        .lock()
        .unwrap()
        .push_back(ObjectStep::ok(length));
    f.end(b"{}");
    f.transport.script.add(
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
    f.transport.script.add(HttpMethod::Post,"/api/efast/v1/file/metadata",Some(json!({"docid":"gns://fixture/created"})),&serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","name":name,"size":length})).unwrap());
    f.transport.script.add(HttpMethod::Post,"/api/efast/v1/file/osdownload",Some(json!({"docid":"gns://fixture/created","rev":"upload-revision","authtype":"QUERY_STRING"})),&serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","name":name,"size":length,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap());
    f.transport.objects.lock().unwrap().push_back(ObjectStep {
        status: 200,
        etag: None,
        length: None,
        bytes: body,
    });
    let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
    let report = service
        .run(
            &mut f.client,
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
async fn 同步目录中的子目录或非法快照名使整轮失败并保留本机数据() {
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
                &mut f.client,
                AgendaSyncAction::Pull,
                t("2026-11-05T03:00:00+08:00"),
            )
            .await;
        assert!(report.is_err() || report.unwrap().status == AgendaSyncStatus::Failed);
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
    // 初始探测：个人根存在，缺少 UBAA 与 agenda_snapshots。
    f.transport.script.add(
        HttpMethod::Get,
        "/api/efast/v1/owned-doc-lib",
        None,
        r#"[{"id":"gns://fixture/root","name":"个人"}]"#.as_bytes(),
    );
    f.transport.script.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Froot/sub_objects?limit=1000",
        None,
        br#"{"dirs":[],"files":[],"next_marker":""}"#,
    );
    // 连续创建两级目录后直接列举新建的 agenda_snapshots，不重查个人根和根目录。
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/dir/create",
        Some(json!({"docid":"gns://fixture/root","name":"UBAA","ondup":1})),
        br#"{"docid":"gns://fixture/ubaa"}"#,
    );
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/dir/create",
        Some(json!({"docid":"gns://fixture/ubaa","name":"agenda_snapshots","ondup":1})),
        br#"{"docid":"gns://fixture/target"}"#,
    );
    f.transport.script.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Ftarget/sub_objects?limit=1000",
        None,
        br#"{"dirs":[],"files":[],"next_marker":""}"#,
    );
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osbeginupload",
        Some(json!({"docid":"gns://fixture/target","length":length,"name":name,"ondup":1})),
        &serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","authrequest":["PUT",OBJECT,"Authorization: object-only"]})).unwrap(),
    );
    f.transport
        .objects
        .lock()
        .unwrap()
        .push_back(ObjectStep::ok(length));
    f.end(b"{}");
    f.transport.script.add(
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
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/file/metadata",
        Some(json!({"docid":"gns://fixture/created"})),
        &serde_json::to_vec(
            &json!({"docid":"gns://fixture/created","rev":"upload-revision","name":name,"size":length}),
        )
        .unwrap(),
    );
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osdownload",
        Some(json!({"docid":"gns://fixture/created","rev":"upload-revision","authtype":"QUERY_STRING"})),
        &serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","name":name,"size":length,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap(),
    );
    f.transport.objects.lock().unwrap().push_back(ObjectStep {
        status: 200,
        etag: None,
        length: None,
        bytes: body,
    });
    let scope = f.client.agenda_sync_scope().unwrap();
    let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
    let report = service
        .run_confirmed(&mut f.client, &scope, t("2026-11-05T03:00:00+08:00"))
        .await
        .unwrap();
    assert_eq!(report.status, AgendaSyncStatus::UpToDate);
    assert_eq!(report.pending_count, 0);
    assert!(store.sync_enabled().unwrap());
    assert_eq!(service.phase(), crate::facade::AgendaSyncPhase::Idle);
    drop((service, store));
    f.finish();
}

#[tokio::test]
async fn 上传后核对不重复请求未变化的其它设备元数据与正文() {
    let mut f = Fixture::new();
    let store = store(&mut f);
    std::fs::create_dir(f.root.join("peer")).unwrap();
    let peer_store =
        AgendaStore::open(&f.root.join("peer"), "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb").unwrap();
    let peer_item = event();
    peer_store.create(peer_item.clone()).unwrap();
    let peer_snapshot = peer_store.sync_snapshot().unwrap();
    let peer_id = Publication {
        publisher: peer_snapshot.document().items[0].device_id,
        sequence: 1,
    };
    let peer_name = peer_id.file_name();
    let peer_body = peer_id.encode(peer_snapshot.document()).unwrap();
    let peer_len = peer_body.len() as u64;

    let own_item = event();
    store.create(own_item.clone()).unwrap();
    let own_snapshot = store.sync_snapshot().unwrap();
    let own_id = Publication {
        publisher: own_snapshot.document().items[0].device_id,
        sequence: 1,
    };
    let own_name = own_id.file_name();
    // 合并 peer_item 之后再上传时，上传文档包含 peer_item + own_item。
    let mut merged_doc = peer_snapshot.document().clone();
    merged_doc = merged_doc.merge(own_snapshot.document()).unwrap();
    let own_body = own_id.encode(&merged_doc).unwrap();
    let own_len = own_body.len() as u64;

    locate(
        &f,
        &[entry("gns://fixture/peer", &peer_name, i64::try_from(peer_len).unwrap())],
        &[],
    );
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/file/metadata",
        Some(json!({"docid":"gns://fixture/peer"})),
        &serde_json::to_vec(&json!({"docid":"gns://fixture/peer","rev":"peer-r1","name":peer_name,"size":peer_len})).unwrap(),
    );
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osdownload",
        Some(json!({"docid":"gns://fixture/peer","rev":"peer-r1","authtype":"QUERY_STRING"})),
        &serde_json::to_vec(&json!({"docid":"gns://fixture/peer","rev":"peer-r1","name":peer_name,"size":peer_len,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap(),
    );
    f.transport.objects.lock().unwrap().push_back(ObjectStep {
        status: 200,
        etag: None,
        length: None,
        bytes: peer_body,
    });
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osbeginupload",
        Some(json!({"docid":"gns://fixture/target","length":own_len,"name":own_name,"ondup":1})),
        &serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","authrequest":["PUT",OBJECT,"Authorization: object-only"]})).unwrap(),
    );
    f.transport
        .objects
        .lock()
        .unwrap()
        .push_back(ObjectStep::ok(own_len));
    f.end(b"{}");
    // 读回阶段：只列举一次目标目录，peer 不重拉 metadata 也不重下载。
    f.transport.script.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Ftarget/sub_objects?limit=1000",
        None,
        &serde_json::to_vec(&json!({
            "dirs": [],
            "files": [
                entry("gns://fixture/peer", &peer_name, i64::try_from(peer_len).unwrap()),
                entry("gns://fixture/created", &own_name, i64::try_from(own_len).unwrap())
            ],
            "next_marker": ""
        }))
        .unwrap(),
    );
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/file/metadata",
        Some(json!({"docid":"gns://fixture/created"})),
        &serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","name":own_name,"size":own_len})).unwrap(),
    );
    f.transport.script.add(
        HttpMethod::Post,
        "/api/efast/v1/file/osdownload",
        Some(json!({"docid":"gns://fixture/created","rev":"upload-revision","authtype":"QUERY_STRING"})),
        &serde_json::to_vec(&json!({"docid":"gns://fixture/created","rev":"upload-revision","name":own_name,"size":own_len,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap(),
    );
    f.transport.objects.lock().unwrap().push_back(ObjectStep {
        status: 200,
        etag: None,
        length: None,
        bytes: own_body,
    });
    let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
    let report = service
        .run(&mut f.client, AgendaSyncAction::Push, t("2026-11-05T03:00:00+08:00"))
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
    let mut service = AgendaSyncService::new(store.clone(), f.root.join("scratch"));
    let mut uploaded_entries: Vec<(u64, serde_json::Value, Vec<u8>)> = Vec::new();
    for seq in 1..=5u64 {
        let item = event();
        store.create(item).unwrap();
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
        before_files.push(entry("gns://fixture/peer-1", &peer_name, i64::try_from(peer_len).unwrap()));
        locate(&f, &before_files, &[]);
        // locate() 按 publisher 降序调用 file/metadata：peer_pub (u128::MAX) 在前，own_pub 在后。
        f.transport.script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/metadata",
            Some(json!({"docid":"gns://fixture/peer-1"})),
            &serde_json::to_vec(&json!({"docid":"gns://fixture/peer-1","rev":"peer-r1","name":peer_name,"size":peer_len})).unwrap(),
        );
        if let Some((prev_seq, _, _)) = uploaded_entries.last() {
            let prev_docid = format!("gns://fixture/own-{prev_seq}");
            let prev_pub = Publication {
                publisher: own_pub.publisher,
                sequence: *prev_seq,
            };
            let prev_name = prev_pub.file_name();
            let prev_len = uploaded_entries.last().unwrap().2.len() as u64;
            let prev_rev = format!("own-r{prev_seq}");
            f.transport.script.add(
                HttpMethod::Post,
                "/api/efast/v1/file/metadata",
                Some(json!({"docid":prev_docid})),
                &serde_json::to_vec(&json!({"docid":prev_docid,"rev":prev_rev,"name":prev_name,"size":prev_len})).unwrap(),
            );
        }
        // read_all() 按 publisher 升序下载：own_pub 在前，peer_pub 在后。
        if let Some((prev_seq, _, prev_body)) = uploaded_entries.last() {
            let prev_docid = format!("gns://fixture/own-{prev_seq}");
            let prev_pub = Publication {
                publisher: own_pub.publisher,
                sequence: *prev_seq,
            };
            let prev_name = prev_pub.file_name();
            let prev_len = prev_body.len() as u64;
            let prev_rev = format!("own-r{prev_seq}");
            f.transport.script.add(
                HttpMethod::Post,
                "/api/efast/v1/file/osdownload",
                Some(json!({"docid":prev_docid,"rev":prev_rev,"authtype":"QUERY_STRING"})),
                &serde_json::to_vec(&json!({"docid":prev_docid,"rev":prev_rev,"name":prev_name,"size":prev_len,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap(),
            );
            f.transport.objects.lock().unwrap().push_back(ObjectStep {
                status: 200,
                etag: None,
                length: None,
                bytes: prev_body.clone(),
            });
        }
        f.transport.script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/osdownload",
            Some(json!({"docid":"gns://fixture/peer-1","rev":"peer-r1","authtype":"QUERY_STRING"})),
            &serde_json::to_vec(&json!({"docid":"gns://fixture/peer-1","rev":"peer-r1","name":peer_name,"size":peer_len,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap(),
        );
        f.transport.objects.lock().unwrap().push_back(ObjectStep {
            status: 200,
            etag: None,
            length: None,
            bytes: peer_body.clone(),
        });
        f.transport.script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/osbeginupload",
            Some(json!({"docid":"gns://fixture/target","length":seq_len,"name":seq_name,"ondup":1})),
            &serde_json::to_vec(&json!({"docid":docid,"rev":"upload-revision","authrequest":["PUT",OBJECT,"Authorization: object-only"]})).unwrap(),
        );
        f.transport
            .objects
            .lock()
            .unwrap()
            .push_back(ObjectStep::ok(seq_len));
        f.transport.script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/osendupload",
            Some(json!({"docid":docid,"rev":"upload-revision"})),
            b"{}",
        );

        let new_entry = entry(&docid, &seq_name, i64::try_from(seq_len).unwrap());
        uploaded_entries.push((seq, new_entry, seq_body.clone()));
        let mut after_files: Vec<_> = uploaded_entries
            .iter()
            .map(|(_, entry, _)| entry.clone())
            .collect();
        after_files.push(entry("gns://fixture/peer-1", &peer_name, i64::try_from(peer_len).unwrap()));
        f.transport.script.add(
            HttpMethod::Get,
            "/api/efast/v1/folders/gns%3A%2F%2Ffixture%2Ftarget/sub_objects?limit=1000",
            None,
            &serde_json::to_vec(&json!({"dirs":[],"files":after_files,"next_marker":""})).unwrap(),
        );
        f.transport.script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/metadata",
            Some(json!({"docid":docid})),
            &serde_json::to_vec(&json!({"docid":docid,"rev":"upload-revision","name":seq_name,"size":seq_len})).unwrap(),
        );
        f.transport.script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/osdownload",
            Some(json!({"docid":docid,"rev":"upload-revision","authtype":"QUERY_STRING"})),
            &serde_json::to_vec(&json!({"docid":docid,"rev":"upload-revision","name":seq_name,"size":seq_len,"authrequest":["GET",OBJECT,"Authorization: object-only"]})).unwrap(),
        );
        f.transport.objects.lock().unwrap().push_back(ObjectStep {
            status: 200,
            etag: None,
            length: None,
            bytes: seq_body,
        });
        if seq == 4 {
            // 保留 4, 3, 2；尝试清理 1，故意让它失败以保留到 seq 5 验证。
            f.transport.script.add(
                HttpMethod::Post,
                "/api/efast/v1/file/delete",
                Some(json!({"docid":"gns://fixture/own-1"})),
                b"{}",
            );
            f.transport.script.status(500);
        } else if seq == 5 {
            // 保留 5, 4, 3；清理 2 成功，1 失败，仍保留整个同步为 UpToDate。
            f.transport.script.add(
                HttpMethod::Post,
                "/api/efast/v1/file/delete",
                Some(json!({"docid":"gns://fixture/own-2"})),
                b"{}",
            );
            f.transport.script.add(
                HttpMethod::Post,
                "/api/efast/v1/file/delete",
                Some(json!({"docid":"gns://fixture/own-1"})),
                b"{}",
            );
            f.transport.script.status(500);
        }

        let report = service
            .run(&mut f.client, AgendaSyncAction::Push, t("2026-11-05T03:00:00+08:00"))
            .await
            .unwrap();
        assert_eq!(report.status, AgendaSyncStatus::UpToDate);
        assert_eq!(report.pending_count, 0);
    }
    drop((service, store));
    f.finish();
}
