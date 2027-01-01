use super::*;
use crate::error::ErrorCode;
use crate::facade::{BhpanDupPolicy, BhpanWriteIntent};
use serde_json::Value;

const BEGIN: &str = "/api/efast/v1/file/osbeginupload";
const GET: &str = "/api/efast/v1/file/osdownload";

impl Fixture {
    fn post(&self, path: &'static str, body: Value, response: &Value) {
        self.transport.add(
            HttpMethod::Post,
            path,
            Some(body),
            &serde_json::to_vec(response).unwrap(),
        );
    }

    fn memory_get(&self, size: usize, bytes: Vec<u8>) {
        self.post(
            GET,
            json!({"docid":"file","rev":"r","authtype":"QUERY_STRING"}),
            &json!({"rev":"r","size":size,"authrequest":["GET",OBJECT]}),
        );
        self.transport.push_object(ObjectStep {
            status: 200,
            etag: None,
            length: None,
            bytes,
        });
    }
}

#[tokio::test]
async fn 内存上传覆盖与条件写入复用新版本并核对正文() {
    for cas in [false, true] {
        let f = Fixture::new();
        let events = f.bind_cache_for_write_event();
        let (id, name, policy, base, begin, end) = if cas {
            (
                "file",
                "",
                BhpanDupPolicy::Fail,
                Some("r"),
                json!({"docid":"file","name":"","length":3,"ondup":1,"editedrev":"r"}),
                json!({"docid":"file","rev":"u","editedrev":"r"}),
            )
        } else {
            (
                "parent",
                "sample",
                BhpanDupPolicy::Overwrite,
                None,
                json!({"docid":"parent","name":"sample","length":3,"ondup":3}),
                json!({"docid":"file","rev":"u"}),
            )
        };
        f.post(
            BEGIN,
            begin,
            &json!({
                "docid":"file","rev":"u","authrequest":["PUT",OBJECT,"Authorization: object-only"]
            }),
        );
        f.transport.push_object(ObjectStep::ok(3));
        f.post(
            "/api/efast/v1/file/osendupload",
            end,
            &json!({"name":"sample"}),
        );
        assert_eq!(
            f.client
                .bhpan_upload_bytes_sync(id, name, b"abc", policy, base)
                .await
                .unwrap(),
            ("file".into(), "u".into())
        );
        assert_eq!(
            f.transport
                .calls
                .lock()
                .unwrap()
                .iter()
                .find(|r| r.method == HttpMethod::Put)
                .unwrap()
                .body,
            b"abc"
        );
        f.assert_write_event(events.0, events.1);
        f.finish();
    }
}

#[tokio::test]
async fn 版本冲突和未登记对象分别返回业务错误且不重新登录() {
    let f = Fixture::new();
    for code in [json!(403_002_203), json!("403002203")] {
        f.post(
            BEGIN,
            json!({"docid":"file","name":"","length":1,"ondup":1,"editedrev":"old"}),
            &json!({"code":code}),
        );
        f.transport.status(403);
        let e = f
            .client
            .bhpan_upload_bytes_sync("file", "", b"x", BhpanDupPolicy::Fail, Some("old"))
            .await
            .unwrap_err();
        assert_eq!(e.code, ErrorCode::BusinessRejected);
        assert_eq!(e.diagnostic().upstream_code, Some(403_002_203));
        assert_eq!(
            e.diagnostic().reason.as_deref(),
            Some("bhpan_version_conflict")
        );
        assert!(!e.retryable);
    }
    for code in [json!("403002018"), json!(403_002_018)] {
        f.post(
            GET,
            json!({"docid":"file","rev":"r","authtype":"QUERY_STRING"}),
            &json!({"code":code}),
        );
        f.transport.status(403);
        let e = f
            .client
            .bhpan_download_bytes_sync("file", "r", 10)
            .await
            .unwrap_err();
        assert_eq!(e.code, ErrorCode::BusinessUnavailable);
        assert_eq!(e.diagnostic().upstream_code, Some(403_002_018));
        assert_eq!(
            e.diagnostic().reason.as_deref(),
            Some("bhpan_object_incomplete")
        );
    }
    f.finish();
}

#[tokio::test]
async fn 内存传输同时限制调用参数授权大小和实际字节数() {
    let f = Fixture::new();
    let c = &f.client;
    assert!(
        c.bhpan_upload_bytes_sync(
            "parent",
            "x",
            &vec![0; MAX_SYNC_MEMORY_BYTES + 1],
            BhpanDupPolicy::Fail,
            None
        )
        .await
        .is_err()
    );
    assert!(
        c.bhpan_upload_bytes_sync("file", "", b"x", BhpanDupPolicy::Overwrite, Some("old"))
            .await
            .is_err()
    );
    assert!(
        c.bhpan_download_bytes_sync("file", "r", MAX_SYNC_MEMORY_BYTES + 1)
            .await
            .is_err()
    );
    for (size, rev) in [(4, "r"), (2, "other")] {
        f.post(
            GET,
            json!({"docid":"file","rev":"r","authtype":"QUERY_STRING"}),
            &json!({"rev":rev,"size":size,"authrequest":["GET",OBJECT]}),
        );
        assert!(c.bhpan_download_bytes_sync("file", "r", 3).await.is_err());
    }
    for len in [2, 4] {
        f.memory_get(3, vec![0; len]);
        assert!(c.bhpan_download_bytes_sync("file", "r", 3).await.is_err());
    }
    f.memory_get(MAX_SYNC_MEMORY_BYTES, vec![42; MAX_SYNC_MEMORY_BYTES]);
    assert_eq!(
        c.bhpan_download_bytes_sync("file", "r", MAX_SYNC_MEMORY_BYTES)
            .await
            .unwrap(),
        vec![42; MAX_SYNC_MEMORY_BYTES]
    );
    f.finish();
}

#[tokio::test]
async fn 文件上传改名策略不走固定失败策略的秒传() {
    let f = Fixture::new();
    f.post(
        BEGIN,
        json!({"docid":"gns://fixture/target","name":"sample","length":3,"ondup":2}),
        &json!({
            "docid":"gns://fixture/created","rev":"upload-revision",
            "authrequest":["PUT",OBJECT,"Authorization: object-only"]
        }),
    );
    f.transport.push_object(ObjectStep::ok(3));
    f.end(b"{}");
    f.client
        .bhpan_upload_file_with_policy(
            &f.parent.handle,
            f.source(3),
            "sample",
            BhpanTransfer::new(),
            BhpanDupPolicy::Rename,
        )
        .await
        .unwrap();
    f.finish();
}

#[tokio::test]
async fn 目录版本路径配额和回收站统计来自对应接口() {
    let f = Fixture::new();
    let c = &f.client;
    let h = &f.parent.handle;
    let id = "gns://fixture/target";
    f.post(
        "/api/efast/v1/dir/attribute",
        json!({"docid":id}),
        &json!({
            "id":id,"rev":"a","name":"sample","modified":1_700_000_000_123_456_i64,
            "modified_at":"2023-11-14T22:13:20Z"
        }),
    );
    assert_eq!(c.bhpan_dir_attribute(h).await.unwrap().rev, "a");
    f.post(
        "/api/efast/v1/file/convertpath",
        json!({"docid":id}),
        &json!({"namepath":"root/sample"}),
    );
    assert_eq!(c.bhpan_convert_path(h).await.unwrap(), "root/sample");
    for size in [-1, 10] {
        f.post(
            "/api/efast/v1/file/getinfobypath",
            json!({"namepath":"root/sample"}),
            &json!({
                "docid":id,"rev":"a","name":"sample","modified":1_700_000_000_123_456_i64,
                "size":size,"client_mtime":1_700_000_000_123_456_i64
            }),
        );
        let info = c.bhpan_info_by_path("root/sample").await.unwrap();
        assert_eq!(info.size, size);
        assert_eq!(info.kind() == BhpanItemKind::Folder, size == -1);
    }
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/quota/user",
        None,
        br#"{"allocated":100,"used":11}"#,
    );
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/quota/doc-lib/gns%3A%2F%2Ffixture%2Ftarget",
        None,
        br#"{"allocated":80,"used":9}"#,
    );
    assert_eq!(c.bhpan_quota().await.unwrap().used, 11);
    assert_eq!(c.bhpan_doc_lib_quota(h).await.unwrap().allocated, 80);
    f.post(
        "/api/efast/v1/dir/size",
        json!({"docid":id,"onlyrecycle":false}),
        &json!({"dirnum":0,"filenum":1,"totalsize":9,"recyclesize":4}),
    );
    assert_eq!(c.bhpan_size(h).await.unwrap().recycle_bytes, Some(4));
    f.finish();
}

#[tokio::test]
async fn 回收站以目录和文件合计翻页并限制恢复策略() {
    let f = Fixture::new();
    let c = &f.client;
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/owned-doc-lib",
        None,
        br#"[{"id":"root","name":"root"}]"#,
    );
    f.post(
        "/api/efast/v1/recycle/getretentiondays",
        json!({"docid":"root"}),
        &json!({"admincontrol":true,"days":-1}),
    );
    let retention = c.bhpan_recycle_retention().await.unwrap();
    assert!(retention.admincontrol);
    assert_eq!(retention.days, -1);
    for start in [0, 2] {
        let files = if start == 0 {
            json!([{"docid":"f","name":"f","modified":1_000_000,"size":2}])
        } else {
            json!([])
        };
        f.post(
            "/api/efast/v1/recycle/list",
            json!({"docid":"root","start":start,"limit":2,"sort":"desc","by":"time"}),
            &json!({
                "dirs":[{"docid":"d","name":"d","modified":1_000_000,"size":-1}],
                "files":files,"servertime":42
            }),
        );
        let page = c.bhpan_recycle_list_page(start, 2).await.unwrap();
        assert_eq!(page.has_more, start == 0);
        assert_eq!(page.server_time, Some(42));
        if start == 0 {
            let item = page.items[1].handle.clone();
            assert!(
                c.bhpan_prepare_write(BhpanWriteIntent::RestoreWithPolicy {
                    item: item.clone(),
                    policy: BhpanDupPolicy::Overwrite
                })
                .await
                .is_err()
            );
            f.post(
                "/api/efast/v1/recycle/restore",
                json!({"docid":"f","ondup":2}),
                &json!({"docid":"restored"}),
            );
            let p = c
                .bhpan_prepare_write(BhpanWriteIntent::RestoreWithPolicy {
                    item,
                    policy: BhpanDupPolicy::Rename,
                })
                .await
                .unwrap();
            c.bhpan_commit_write(&p.handle).await.unwrap();
        }
    }
    f.finish();
}

#[tokio::test]
async fn 搜索命中可直接获取和恢复版本并按文件删除() {
    let f = Fixture::new();
    let c = &f.client;
    f.post(
        "/api/ecosearch/v1/file-search",
        json!({
            "keyword":"note","start":2,"range":["gns://fixture/target/*"],
            "dimension":["basename"],"type":"doc","rows":1,
            "quick_search":true,"model":"phrase","delimiter":""
        }),
        &json!({
            "files":[{
                "doc_id":"f","basename":"note","extension":".txt","parent_path":"root","size":3,
                "created_at":1_700_000_000_123_456_i64,"modified_at":1_700_000_001_999_999_i64,
                "doc_lib_type":"user_doc_lib"
            }],"hits":3,"next":false
        }),
    );
    let result = c
        .bhpan_search("note", &f.parent.handle, 2, 1)
        .await
        .unwrap();
    assert_eq!(result.hits, 3);
    assert_eq!(result.next, json!(false));
    let hit = &result.items[0];
    assert_eq!(hit.item.name, "note.txt");
    assert_eq!(hit.parent_path.as_deref(), Some("root"));
    assert_eq!(hit.item.created_at, Some(1_700_000_000));
    assert_eq!(hit.item.modified_at, Some(1_700_000_001));
    let h = &hit.item.handle;
    f.post(
        "/api/efast/v1/file/revisions",
        json!({"docid":"f"}),
        &json!([{
            "rev":"r","name":"note.txt","size":3,"modified":123,"client_mtime":121,"editor":"fixture"
        }]),
    );
    let rev = c.bhpan_file_revisions(h).await.unwrap().remove(0).rev;
    for (intent, path, body) in [
        (
            BhpanWriteIntent::RestoreRevision {
                item: h.clone(),
                rev,
            },
            "/api/efast/v1/file/restorerevision",
            json!({"docid":"f","rev":"r"}),
        ),
        (
            BhpanWriteIntent::Recycle { item: h.clone() },
            "/api/efast/v1/file/delete",
            json!({"docid":"f"}),
        ),
    ] {
        f.post(path, body, &json!({}));
        let p = c.bhpan_prepare_write(intent).await.unwrap();
        c.bhpan_commit_write(&p.handle).await.unwrap();
        assert!(c.bhpan_commit_write(&p.handle).await.is_err());
    }
    f.finish();
}

#[tokio::test]
async fn 分享历史逐链接保留访问次数创建时间和文档路径() {
    let f = Fixture::new();
    f.transport.add(
        HttpMethod::Get,
        "/api/doc-share/v1/docs-shared-with-anyone",
        None,
        br#"{"entries":[{"doc":{"id":"d","type":"folder","path":"root/sample"},
            "link_configs":[{"id":"fixture","title":"sample","allow":["display"],"expires_at":"",
            "password":"","limited_times":-1,"created_at":"2027-01-01T00:00:00Z","accessed_times":2}]}]}"#,
    );
    let s = f.client.bhpan_share_history().await.unwrap().remove(0);
    assert_eq!(s.path.as_deref(), Some("root/sample"));
    assert_eq!(s.accessed_times, Some(2));
    assert_eq!(s.created_at.as_deref(), Some("2027-01-01T00:00:00Z"));
    f.finish();
}

#[tokio::test]
async fn 完整目录的标识和版本可直接下载而无需元数据请求() {
    let f = Fixture::new();
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/folders/parent/sub_objects?limit=1000",
        None,
        br#"{"dirs":[],"files":[{"id":"file","name":"sample","size":3,"rev":"r",
        "created_at":"2026-11-05T01:00:00Z","modified_at":"2026-11-05T02:00:00Z"}],"next_marker":""}"#,
    );
    f.memory_get(3, b"abc".to_vec());
    let item = f
        .client
        .bhpan_list_complete_docid("parent")
        .await
        .unwrap()
        .remove(0);
    assert_eq!(item.bytes, Some(3));
    assert_eq!(
        f.client
            .bhpan_download_bytes_sync(&item.docid, &item.rev, 3)
            .await
            .unwrap(),
        b"abc"
    );
    f.finish();
}

#[tokio::test]
async fn 内存上传最终登记回执无效时不重试() {
    let f = Fixture::new();
    f.begin(3);
    f.transport.push_object(ObjectStep::ok(3));
    f.end(b"");
    let error = f
        .client
        .bhpan_upload_bytes_sync(
            "gns://fixture/target",
            "notes.txt",
            b"abc",
            BhpanDupPolicy::Fail,
            None,
        )
        .await
        .unwrap_err();
    assert_eq!(error.code, ErrorCode::OutcomeUnknown);
    assert!(!error.retryable);
    f.finish();
}

#[tokio::test]
async fn 同名改名后版本收据使用最终登记返回的名称() {
    let f = Fixture::new();
    f.post(
        BEGIN,
        json!({"docid":"gns://fixture/target","name":"sample","length":3,"ondup":2}),
        &json!({
            "docid":"gns://fixture/created","rev":"upload-revision",
            "authrequest":["PUT",OBJECT,"Authorization: object-only"]
        }),
    );
    f.transport.push_object(ObjectStep::ok(3));
    f.end(br#"{"name":"sample(1)"}"#);
    let prepared = f
        .client
        .bhpan_prepare_upload_with_policy(
            &f.parent.handle,
            f.source(3),
            "sample",
            BhpanTransfer::new(),
            BhpanDupPolicy::Rename,
        )
        .await
        .unwrap();
    let crate::facade::BhpanVersionUploadOutcome::Committed { version } = f
        .client
        .bhpan_commit_upload_version(&prepared.handle)
        .await
        .unwrap()
    else {
        panic!("应完成登记")
    };
    assert_eq!(version.name, "sample(1)");
    f.finish();
}

#[tokio::test]
async fn 状态更新基版冲突不自动覆盖且强制覆盖和不可变上传分开() {
    use crate::sync::remote::{SyncRemoteError, upload_immutable_object, upload_state_object};
    let f = Fixture::new();
    f.post(
        BEGIN,
        json!({"docid":"file","name":"","length":1,"ondup":1,"editedrev":"old"}),
        &json!({"code":403_002_203}),
    );
    f.transport.status(403);
    let cursor = Some(("file", "old"));
    assert_eq!(
        upload_state_object(&f.client, "folder", "state", b"x", cursor, false).await,
        Err(SyncRemoteError::VersionConflict)
    );
    for (name, policy) in [("state", 3), ("key_sample.json", 1)] {
        f.post(BEGIN,json!({"docid":"folder","name":name,"length":1,"ondup":policy}),&json!({"docid":"gns://fixture/created","rev":"upload-revision","authrequest":["PUT",OBJECT,"Authorization: object-only"]}));
        f.transport.push_object(ObjectStep::ok(1));
        f.end(b"{}");
        let result = if policy == 3 {
            upload_state_object(&f.client, "folder", name, b"x", cursor, true).await
        } else {
            upload_immutable_object(&f.client, "folder", name, b"x").await
        };
        assert_eq!(result.unwrap().1, "upload-revision");
    }
    f.finish();
}

#[tokio::test]
async fn 共享目录只返回指定前缀并按版本读取() {
    use crate::sync::{FolderCursor, remote::*};
    let f = Fixture::new();
    let cached = FolderCursor {
        docid: "folder".into(),
        dir_rev: "r".into(),
    };
    f.post("/api/efast/v1/dir/attribute",json!({"docid":"folder"}),&json!({"id":"folder","name":"state","rev":"r","modified":1,"modified_at":"2026-11-05T01:00:00Z"}));
    assert_eq!(
        locate_folder_fast(&f.client, STATE_PATH, Some(&cached))
            .await
            .unwrap(),
        FolderLocation::Unchanged
    );
    let id = uuid::Uuid::new_v4();
    let entry = |prefix: &str| json!({"id":prefix,"name":format!("{prefix}_{}.json.gz",id.simple()),"rev":"r","size":1,"created_at":"2026-11-05T01:00:00Z","modified_at":"2026-11-05T01:00:00Z"});
    f.transport.add(HttpMethod::Get,"/api/efast/v1/folders/folder/sub_objects?limit=1000",None,&serde_json::to_vec(&json!({"files":[entry("pref"),entry("aimem"),entry("prefx")],"dirs":[],"next_marker":""})).unwrap());
    let (objects, strays) = list_domain_objects(&f.client, "folder", "pref")
        .await
        .unwrap();
    assert_eq!(strays, 1);
    assert_eq!(objects.len(), 1);
    assert_eq!(objects[0].device_id, id);
    f.memory_get(1, b"x".to_vec());
    assert_eq!(
        download_object(&f.client, "file", "r", 1).await.unwrap(),
        b"x"
    );
    f.finish();
}

#[tokio::test]
async fn 缓存目录失效后使用个人根的完整名称路径定位() {
    use crate::sync::{
        FolderCursor,
        remote::{FolderLocation, STATE_PATH, locate_folder_fast},
    };
    let f = Fixture::new();
    let cached = FolderCursor {
        docid: "old".into(),
        dir_rev: "r".into(),
    };
    f.post(
        "/api/efast/v1/dir/attribute",
        json!({"docid":"old"}),
        &json!({}),
    );
    f.transport.status(404);
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/owned-doc-lib",
        None,
        br#"[{"id":"root","name":"root"}]"#,
    );
    f.post(
        "/api/efast/v1/file/convertpath",
        json!({"docid":"root"}),
        &json!({"namepath":"root"}),
    );
    f.post("/api/efast/v1/file/getinfobypath",json!({"namepath":"root/UBAA/sync/state"}),
        &json!({"name":"state","docid":"new","size":-1,"rev":"new-rev","modified":1,"client_mtime":1}));
    assert_eq!(
        locate_folder_fast(&f.client, STATE_PATH, Some(&cached))
            .await
            .unwrap(),
        FolderLocation::Found(FolderCursor {
            docid: "new".into(),
            dir_rev: "new-rev".into()
        })
    );
    f.finish();
}

#[tokio::test]
async fn 共享目录逐级创建并核对中间目录未知回执() {
    use crate::sync::remote::{STATE_PATH, ensure_folder_path};
    let f = Fixture::new();
    f.transport.add(
        HttpMethod::Get,
        "/api/efast/v1/owned-doc-lib",
        None,
        br#"[{"id":"root","name":"root"}]"#,
    );
    let list = "/api/efast/v1/folders/root/sub_objects?limit=1000";
    f.transport.add(
        HttpMethod::Get,
        list,
        None,
        br#"{"dirs":[],"files":[],"next_marker":""}"#,
    );
    let create = "/api/efast/v1/dir/create";
    f.post(
        create,
        json!({"docid":"root","name":"UBAA","ondup":1}),
        &json!({}),
    );
    f.transport.status(500);
    f.transport.add(HttpMethod::Get,list,None,br#"{"dirs":[{"id":"a","name":"UBAA","size":-1,"rev":"v","modified_at":"2026-11-05T01:00:00Z","created_at":"2026-11-05T01:00:00Z"}],"files":[],"next_marker":""}"#);
    f.post(
        create,
        json!({"docid":"a","name":"sync","ondup":1}),
        &json!({"docid":"b"}),
    );
    f.post(
        create,
        json!({"docid":"b","name":"state","ondup":1}),
        &json!({"docid":"c"}),
    );
    f.post("/api/efast/v1/dir/attribute",json!({"docid":"c"}),&json!({"id":"c","name":"state","rev":"rev","modified":1,"modified_at":"2026-11-05T01:00:00Z"}));
    let folder = ensure_folder_path(&f.client, STATE_PATH).await.unwrap();
    assert_eq!(folder.docid, "c");
    assert_eq!(folder.dir_rev, "rev");
    f.finish();
}

mod preferences;
