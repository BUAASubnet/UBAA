use super::common::{Cli, login::LoginTransport};
use serde_json::{Value, json};
use std::sync::{
    Arc,
    atomic::{AtomicUsize, Ordering::SeqCst},
};
use ubaa_core::facade::{
    self as core,
    testing::{
        FakeBhpanTransport as Transport, HttpFileRange, HttpRequest, HttpResponse,
        HttpTransferObserver, HttpTransport,
    },
};

#[derive(Clone)]
pub(super) struct Drive {
    transport: Transport,
    pub folders_created: Arc<AtomicUsize>,
    history_reads: Arc<AtomicUsize>,
}
impl Default for Drive {
    fn default() -> Self {
        Self::new(Transport::with_canned_tree())
    }
}
impl Drive {
    fn new(transport: Transport) -> Self {
        Self {
            transport,
            folders_created: Arc::default(),
            history_reads: Arc::default(),
        }
    }
}
#[async_trait::async_trait]
impl HttpTransport for Drive {
    async fn execute(&self, req: HttpRequest) -> core::Result<HttpResponse> {
        if req.url.contains("sso.buaa.edu.cn") {
            return LoginTransport::default().execute(req).await;
        }
        let body = || serde_json::from_slice::<Value>(&req.body).unwrap();
        let value = if req.url.ends_with("/quota/user") {
            json!({"allocated":100,"used":11})
        } else if req.url.contains("/quota/doc-lib/") {
            json!({"allocated":80,"used":9})
        } else if req.url.ends_with("/recycle/getretentiondays") {
            json!({"admincontrol":true,"days":-1})
        } else if req.url.ends_with("/recycle/restore") {
            assert_eq!(body()["ondup"], 2);
            json!({"docid":"restored"})
        } else if req.url.ends_with("/file-search") {
            assert_eq!(body()["range"], json!(["gns://fixture/docs/*"]));
            assert_eq!(body()["keyword"], "note");
            assert_eq!(body()["start"], 2);
            assert_eq!(body()["rows"], 1);
            json!({"files":[{"doc_id":"f","basename":"note","extension":".txt","parent_path":"root","size":3,"created_at":1_000_000,"modified_at":2_000_000}],"hits":3,"next":false})
        } else if req.url.ends_with("/file/revisions") {
            json!([{"rev":"r","name":"notes.txt","size":3,"modified":123,"client_mtime":121,"editor":"fixture"}])
        } else if req.url.ends_with("/file/restorerevision") {
            assert_eq!(body(), json!({"docid":"gns://fixture/file","rev":"r"}));
            json!({})
        } else if req.url.ends_with("/file/osdownload")
            && serde_json::from_slice::<Value>(&req.body).unwrap()["rev"] == "base-r"
        {
            json!({
                "rev": "base-r",
                "name": "notes.txt",
                "size": 5,
                "authrequest": ["GET", "https://object.synthetic.invalid/file?signature=private", "Authorization: private"]
            })
        } else if req.url.ends_with("/sub_objects?limit=1000") {
            json!({"dirs":[],"files":[],"next_marker":""})
        } else if req.url.ends_with("/dir/attribute") {
            assert_eq!(body()["docid"], "gns://fixture/target");
            json!({"id":"gns://fixture/target","name":"agenda_snapshots","rev":"d","modified":1,"modified_at":"2026-11-05T01:00:00Z"})
        } else if req.url.ends_with("/dir/create") {
            self.folders_created.fetch_add(1, SeqCst);
            let name = serde_json::from_slice::<Value>(&req.body).unwrap()["name"].clone();
            let id = match name.as_str().unwrap() {
                "UBAA" => "gns://fixture/ubaa",
                "agenda_snapshots" => "gns://fixture/target",
                _ => panic!("意外的日程目录"),
            };
            json!({"docid":id})
        } else if req.url.ends_with("/file/metadata") {
            assert_eq!(
                serde_json::from_slice::<Value>(&req.body).unwrap()["docid"],
                "gns://fixture/file"
            );
            json!({"docid":"gns://fixture/file","rev":"base-r","name":"notes.txt","size":5})
        } else if req.url.ends_with("/docs-shared-with-anyone") {
            self.history_reads.fetch_add(1, SeqCst);
            json!({
                "entries": [{
                    "doc": {"id": "gns://fixture/target", "type": "folder"},
                    "link_configs": [{
                        "id": "protected-share",
                        "title": "old",
                        "allow": ["display"],
                        "expires_at": "1970-01-01T08:00:00+08:00",
                        "password": "fixture-original-password",
                        "limited_times": -1
                    }]
                }]
            })
        } else {
            return self.transport.execute(req).await;
        };
        Ok(HttpResponse::new(
            200,
            req.url,
            value.to_string().into_bytes(),
        ))
    }
    async fn upload(
        &self,
        req: HttpRequest,
        source: Option<HttpFileRange>,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> core::Result<HttpResponse> {
        if source.is_none() && self.folders_created.load(SeqCst) > 0 {
            assert_ne!(req.body.len(), 0);
            return Ok(HttpResponse::new(200, req.url, vec![]));
        }
        self.transport.upload(req, source, observer).await
    }
    async fn download(
        &self,
        req: HttpRequest,
        destination: std::fs::File,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> core::Result<HttpResponse> {
        self.transport.download(req, destination, observer).await
    }
}
#[tokio::test]
async fn 云盘按路径解析后单发删除且拒绝歧义() {
    for (transport, exit, count) in [
        (Transport::with_canned_tree(), 0, 1),
        (Transport::with_canned_tree().duplicate_file(), 2, 0),
        (Transport::with_canned_tree().fail_on("/file/delete"), 5, 1),
    ] {
        let cli = Cli::new(Drive::new(transport.clone())).await;
        let list = cli.run(&["bhpan", "list"], 0).await;
        assert_eq!(list["data"]["items"][1]["locator"], "gns://fixture/file");
        assert!(list["data"]["items"][1].get("handle").is_none());
        let deleted = cli
            .run(&["bhpan", "delete", "--path", "/notes.txt"], exit)
            .await;
        assert_eq!(transport.writes.load(SeqCst), count);
        if exit == 5 {
            assert_eq!(deleted["error"]["retryable"], false);
        }
    }
}
#[tokio::test]
async fn 上传下载与版本读取不交付对象授权() {
    let drive = Drive::default();
    let cli = Cli::new(drive.clone()).await;
    let source = cli.ctx.root().join("input.txt");
    std::fs::write(&source, b"hello").unwrap();
    let up = cli
        .run(
            &[
                "bhpan",
                "upload",
                "--parent",
                "/",
                "--file",
                source.to_str().unwrap(),
                "--name",
                "notes.txt",
            ],
            0,
        )
        .await;
    assert!(!up.to_string().contains("object-only"));
    let uploaded = cli
        .run(
            &[
                "bhpan",
                "upload-version",
                "--parent",
                "/",
                "--file",
                source.to_str().unwrap(),
                "--name",
                "notes.txt",
            ],
            0,
        )
        .await;
    assert_eq!(uploaded["data"]["status"], "committed");
    assert!(uploaded["data"]["version"]["rev"].is_string());
    assert!(!uploaded.to_string().contains("object-only"));
    let version = cli
        .run(&["bhpan", "version", "show", "--path", "/notes.txt"], 0)
        .await;
    assert_eq!(version["data"]["rev"], "base-r");
    let prep = cli
        .run(&["bhpan", "download-prepare", "--paths", "/notes.txt"], 0)
        .await;
    assert_eq!(prep["data"]["destination_verified"], false);
    for mut args in [
        vec!["bhpan", "download", "--paths", "/notes.txt"],
        vec!["bhpan", "version", "download", "--path", "/notes.txt"],
    ] {
        let output = cli.ctx.root().join(args[1]);
        args.extend(["--output-path", output.to_str().unwrap()]);
        let result = cli.run(&args, 0).await;
        assert_eq!(std::fs::read(output).unwrap(), b"hello");
        for v in [&result, &prep] {
            assert!(!v.to_string().contains("signature"));
            assert!(!v.to_string().contains("private"));
        }
    }
    assert_eq!(drive.transport.object_calls.load(SeqCst), 4);
}
#[tokio::test]
async fn 分享历史隐藏提取码而按唯一标题交付可用链接() {
    let drive = Drive::default();
    let cli = Cli::new(drive.clone()).await;
    let history = cli.run(&["bhpan", "share", "history"], 0).await;
    assert!(!history.to_string().contains("fixture-original-password"));
    let result = cli
        .run(&["bhpan", "share", "delivery", "--selector", "old"], 0)
        .await;
    assert_eq!(result["data"]["extract_code"], "fixture-original-password");
    assert!(
        result["data"]["link"]
            .as_str()
            .unwrap()
            .ends_with("/link/protected-share")
    );
    assert_eq!(drive.history_reads.load(SeqCst), 2);
}

#[tokio::test]
async fn 删除发送后取消保留结果未知且不重发() {
    use ubaa_cli::command::CommandControl;
    use ubaa_core::facade::testing::{BhpanGate, TEST_HANG_TIMEOUT};
    let gate = Arc::new(BhpanGate::default());
    let transport = Transport::with_canned_tree().pause_on("/file/delete", gate.clone());
    let cli = Cli::new(Drive::new(transport.clone())).await;
    let control = CommandControl::default();
    let result = tokio::time::timeout(TEST_HANG_TIMEOUT, async {
        let command = cli.controlled(
            &["bhpan", "delete", "--path", "/notes.txt"],
            b"",
            5,
            control.clone(),
        );
        let cancel = async {
            gate.entered.notified().await;
            control.cancel();
        };
        tokio::join!(command, cancel).0
    })
    .await
    .unwrap();
    assert_eq!(transport.writes.load(SeqCst), 1);
    assert_eq!(result["error"]["code"], "outcome_unknown");
    assert_eq!(result["error"]["outcomeUnknown"], true);
    assert_eq!(result["error"]["retryable"], false);
}

#[tokio::test]
async fn 配额分页回收搜索与版本恢复() {
    let drive = Drive::default();
    let cli = Cli::new(drive.clone()).await;
    assert_eq!(cli.run(&["bhpan", "quota"], 0).await["data"]["used"], 11);
    assert_eq!(
        cli.run(&["bhpan", "quota", "--library", "root"], 0).await["data"]["allocated"],
        80
    );
    assert_eq!(
        cli.run(&["bhpan", "recycle", "retention"], 0).await["data"]["days"],
        -1
    );
    let default = cli.run(&["bhpan", "recycle", "list"], 0).await;
    assert!(default["data"].get("has_more").is_none());
    let page = cli
        .run(
            &["bhpan", "recycle", "list", "--start", "4", "--limit", "2"],
            0,
        )
        .await;
    assert_eq!(page["data"]["has_more"], true);
    assert_eq!(page["data"]["start"], 4);
    cli.run(
        &[
            "bhpan",
            "recycle",
            "restore",
            "--selector",
            "notes.txt",
            "--ondup",
            "rename",
        ],
        0,
    )
    .await;
    cli.run(
        &[
            "bhpan",
            "recycle",
            "restore",
            "--selector",
            "notes.txt",
            "--ondup",
            "overwrite",
        ],
        2,
    )
    .await;
    let hits = cli
        .run(
            &[
                "bhpan", "search", "note", "--scope", "/docs", "--start", "2", "--rows", "1",
            ],
            0,
        )
        .await;
    assert_eq!(hits["data"]["items"][0]["name"], "note.txt");
    assert_eq!(hits["data"]["next"], false);
    assert!(!hits.to_string().contains("handle"));
    let revisions = cli.run(&["bhpan", "revisions", "/notes.txt"], 0).await;
    assert_eq!(revisions["data"][0]["rev"], "r");
    cli.run(
        &["bhpan", "restore-revision", "/notes.txt", "--rev", "r"],
        0,
    )
    .await;
    let file = cli.ctx.root().join("notes.txt");
    std::fs::write(&file, b"hello").unwrap();
    for (name, policy) in [("rename", 2), ("overwrite", 3)] {
        cli.run(
            &[
                "bhpan",
                "upload",
                "--file",
                file.to_str().unwrap(),
                "--parent",
                "/",
                "--name",
                "notes.txt",
                "--ondup",
                name,
            ],
            0,
        )
        .await;
        let calls = drive.transport.calls.lock().unwrap();
        let request = calls
            .iter()
            .rev()
            .find(|r| r.url.ends_with("/osbeginupload"))
            .unwrap();
        assert_eq!(
            serde_json::from_slice::<Value>(&request.body).unwrap()["ondup"],
            policy
        );
    }
}
