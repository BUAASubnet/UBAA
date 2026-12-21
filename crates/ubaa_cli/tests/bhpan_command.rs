use ubaa_cli::command::{CommandClass, parse};

#[test]
fn 云盘命令由唯一命令树分派且写操作不进入只读重跑器() {
    for arguments in [
        vec!["list"],
        vec!["stat", "/notes.txt"],
        vec!["share", "history"],
        vec!["download-prepare", "/notes.txt"],
    ] {
        let mut argv = vec!["ubaa-cli", "bhpan"];
        argv.extend(arguments);
        assert_eq!(
            parse(argv).unwrap().requirements().class,
            CommandClass::Readonly
        );
    }
    let plan = parse([
        "ubaa-cli",
        "bhpan",
        "mkdir",
        "/",
        "notes",
        "--confirm-write",
    ])
    .unwrap();
    assert_eq!(plan.requirements().class, CommandClass::SchoolWrite);
}

use serde_json::{Value, json};
use std::{
    io::Cursor,
    sync::{Arc, Mutex},
};
use ubaa_cli::command::{
    CommandControl, execute_attempt, prepare_input, runtime::execute_school_command,
};
use ubaa_core::facade::testing::{
    DualSessionSnapshot, FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
    RouteSessionSnapshot,
};
use ubaa_core::facade::{BhpanTransferPhase, bhpan::BhpanTransfer};
use ubaa_core::facade::{ErrorCode, ErrorKind, NetworkState, UbaaClient, UbaaError};
struct NeverProbe;
impl GatewayProbe for NeverProbe {
    fn probe(&self, _: std::time::Duration) -> NetworkState {
        panic!("固定路线不探测")
    }
}
#[derive(Clone, Default)]
struct Transport {
    calls: Arc<Mutex<Vec<HttpRequest>>>,
    rewrite_during_lookup: Arc<Mutex<Option<std::path::PathBuf>>>,
    transfer: Arc<Mutex<Option<BhpanTransfer>>>,
    cancel_download: bool,
    duplicate: bool,
    lost: bool,
}
#[async_trait::async_trait]
impl HttpTransport for Transport {
    async fn upload(
        &self,
        request: HttpRequest,
        source: Option<ubaa_core::facade::testing::HttpFileRange>,
        observer: Arc<dyn ubaa_core::facade::testing::HttpTransferObserver>,
    ) -> ubaa_core::facade::Result<HttpResponse> {
        use std::io::{Read, Seek};
        assert!(!request.headers.contains_key("Cookie"));
        assert_eq!(
            request.headers.get("authorization").map(String::as_str),
            Some("object-only")
        );
        self.calls.lock().unwrap().push(request.clone());
        if let Some(mut source) = source {
            source
                .file
                .seek(std::io::SeekFrom::Start(source.offset))
                .unwrap();
            let mut remaining = source.length;
            let mut buffer = vec![0; 64 * 1024];
            while remaining > 0 {
                observer.check()?;
                let length = usize::try_from(remaining.min(buffer.len() as u64)).unwrap();
                source.file.read_exact(&mut buffer[..length]).unwrap();
                observer.advance(length as u64);
                remaining -= length as u64;
            }
        }
        Ok(HttpResponse::new(200, request.url, vec![]))
    }
    async fn download(
        &self,
        request: HttpRequest,
        mut destination: std::fs::File,
        observer: Arc<dyn ubaa_core::facade::testing::HttpTransferObserver>,
    ) -> ubaa_core::facade::Result<HttpResponse> {
        use std::io::Write;
        assert!(!request.headers.contains_key("Cookie"));
        assert!(
            request.headers.is_empty()
                || request
                    .headers
                    .values()
                    .all(|value| value != "Bearer synthetic")
        );
        self.calls.lock().unwrap().push(request.clone());
        if self.cancel_download {
            self.transfer.lock().unwrap().as_ref().unwrap().cancel();
        }
        observer.check()?;
        destination.write_all(b"hello").unwrap();
        observer.advance(5);
        Ok(HttpResponse::new(200, request.url, vec![]))
    }
    async fn execute(&self, r: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        let url = r.url.clone();
        self.calls.lock().unwrap().push(r.clone());
        let mut response = HttpResponse::new(200, url.clone(), vec![]);
        if url.contains("/oauth2/login?") {
            response.status = 302;
            response.headers.insert(
                "Location".into(),
                vec!["/anyshare/oauth2/login/callback".into()],
            );
        } else if url.ends_with("/anyshare/oauth2/login/callback") {
        } else if url.ends_with("/refreshToken") {
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["client.oauth2_token=synthetic; Path=/; Secure".into()],
            );
        } else if url.ends_with("/owned-doc-lib") || url.contains("/entry-doc-lib?") {
            self.rewrite_source();
            response.body = br#"[{"id":"gns://fixture/root","name":"root"}]"#.to_vec();
        } else if url.ends_with("/links/synthetic-share") {
            self.rewrite_source();
            response.body = br#"{"password_required":false}"#.to_vec();
        } else if url.ends_with("/link/synthetic-share") {
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["link_token:synthetic-share=synthetic; Path=/; Secure".into()],
            );
        } else if url.ends_with("/entry-item") {
            response.body = br#"[{"id":"gns://share/root","name":"shared","created_at":"2026-11-05T00:00:00Z","modified_at":"2026-11-05T00:00:00Z"}]"#.to_vec();
        } else if url.ends_with("/dir/list") || url.ends_with("/recycle/list") {
            let file =
                json!({"docid":"gns://fixture/file","name":"notes.txt","size":5,"modified":0});
            response.body=serde_json::to_vec(&json!({"dirs":[{"docid":"gns://fixture/docs","name":"docs","size":-1,"modified":0}],"files":if self.duplicate {vec![file.clone(),file]}else{vec![file]}})).unwrap();
        } else if url.ends_with("/getsize") {
            response.body = br#"{"dirnum":0,"filenum":1,"totalsize":5}"#.to_vec();
        } else if url.ends_with("/getsuggestname") {
            response.body = br#"{"name":"new (1).txt"}"#.to_vec();
        } else if url.ends_with("/osdownload") {
            response.body=br#"{"authrequest":["GET","https://object.synthetic.invalid/file?signature=private","Authorization: private"]}"#.to_vec();
        } else if url.ends_with("/osbeginupload") {
            response.body=br#"{"docid":"gns://fixture/uploaded","rev":"u","authrequest":["PUT","https://object.synthetic.invalid/upload?signature=private","Authorization: object-only"]}"#.to_vec();
        } else if url.ends_with("/osendupload") {
            response.body = b"{}".to_vec();
        } else if url.ends_with("/predupload") {
            response.body = br#"{"match":false}"#.to_vec();
        } else if url.ends_with("/file/delete") {
            assert_eq!(
                serde_json::from_slice::<Value>(&r.body).unwrap(),
                json!({"docid":"gns://fixture/file"})
            );
            if self.lost {
                return Err(UbaaError::new(
                    ErrorCode::NetworkError,
                    ErrorKind::Network,
                    true,
                    "合成响应丢失",
                ));
            }
        } else {
            panic!("未安排的合成请求：{url}");
        }
        Ok(response)
    }
}
impl Transport {
    fn rewrite_source(&self) {
        if let Some(path) = self.rewrite_during_lookup.lock().unwrap().take() {
            std::fs::write(path, b"changed during lookup").unwrap();
        }
    }
}
struct Fixture {
    root: std::path::PathBuf,
    client: UbaaClient,
    transport: Transport,
    _temp: ubaa_test_support::TestTempDir,
}
impl Fixture {
    fn new(transport: Transport, route: &str) -> Self {
        let temp = ubaa_test_support::test_temp_dir("ubaa_cli_command_bhpan").unwrap();
        let root = temp.path().to_path_buf();
        let store = FileSessionStore::new(&root).unwrap();
        let session = RouteSessionSnapshot {
            cookies: vec![],
            authenticated_at: 1000,
            last_activity: 1001,
        };
        store
            .save_dual(&DualSessionSnapshot::new(
                Some(session.clone()),
                Some(session),
            ))
            .unwrap();
        let client = UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            store,
            match route {
                "direct" => Some(ubaa_core::facade::ConnectionMode::Direct),
                "webvpn" => Some(ubaa_core::facade::ConnectionMode::WebVpn),
                "auto" => None,
                _ => unreachable!(),
            },
            NeverProbe,
        )
        .unwrap();
        Self {
            _temp: temp,
            root,
            client,
            transport,
        }
    }
    async fn run(&self, arguments: &[&str]) -> (i32, Value) {
        let mut argv = vec!["ubaa-cli", "--json", "bhpan"];
        argv.extend(arguments);
        let control = CommandControl::default();
        let prepared = prepare_input(parse(argv).unwrap(), &mut Cursor::new([]), &control).unwrap();
        let result =
            execute_school_command(&prepared, &self.client, &control, &self.transport.transfer)
                .await;
        let (mut out, mut err) = (vec![], vec![]);
        let code = result.render(&control, &mut out, &mut err);
        let value: Value = serde_json::from_slice(&out).unwrap();
        let schema: Value =
            serde_json::from_str(include_str!("../../../docs/contracts/cli-json.schema.json"))
                .unwrap();
        jsonschema::validator_for(&schema)
            .unwrap()
            .validate(&value)
            .unwrap();
        (code, value)
    }
    fn finish(self) {
        drop(self);
    }
}
#[tokio::test]
async fn 云盘列表与写入只使用本次读取目标并保持公共信封() {
    let fixture = Fixture::new(Transport::default(), "direct");
    let (code, value) = fixture.run(&["list"]).await;
    assert_eq!(code, 0);
    assert_eq!(value["meta"]["feature"], "bhpan");
    assert_eq!(value["data"]["items"][1]["locator"], "gns://fixture/file");
    assert!(value["data"]["items"][1].get("handle").is_none());
    assert_eq!(
        fixture
            .run(&["delete", "/notes.txt", "--confirm-write"])
            .await
            .0,
        0
    );
    let calls = fixture.transport.calls.lock().unwrap();
    let write = calls
        .iter()
        .position(|r| r.url.ends_with("/file/delete"))
        .unwrap();
    assert!(calls[..write].iter().any(|r| r.url.ends_with("/dir/list")));
    assert!(
        calls
            .iter()
            .filter(|r| r.url.contains("/api/efast/"))
            .all(|r| !r.headers.contains_key("Cookie"))
    );
    drop(calls);
    fixture.finish();
}
#[tokio::test]
async fn 云盘同名歧义与未支持路线在写入或恢复业务网络前拒绝() {
    let duplicate = Fixture::new(
        Transport {
            duplicate: true,
            ..Transport::default()
        },
        "direct",
    );
    assert_eq!(
        duplicate
            .run(&["delete", "/notes.txt", "--confirm-write"])
            .await
            .0,
        2
    );
    assert!(
        !duplicate
            .transport
            .calls
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.url.ends_with("/file/delete"))
    );
    duplicate.finish();
    let unsupported = Fixture::new(Transport::default(), "webvpn");
    assert_ne!(unsupported.run(&["list"]).await.0, 0);
    assert_ne!(
        unsupported
            .run(&["mkdir", "/", "test", "--confirm-write"])
            .await
            .0,
        0
    );
    assert_eq!(unsupported.transport.calls.lock().unwrap().len(), 0);
    unsupported.finish();
}
#[tokio::test]
async fn 云盘发送后响应丢失只执行一次且下载准备不泄露签名值() {
    let fixture = Fixture::new(
        Transport {
            lost: true,
            ..Transport::default()
        },
        "direct",
    );
    let (code, value) = fixture
        .run(&["delete", "/notes.txt", "--confirm-write"])
        .await;
    assert_eq!(code, 5);
    assert_eq!(value["error"]["code"], "network_error");
    assert_eq!(value["error"]["retryable"], false);
    assert_eq!(
        fixture
            .transport
            .calls
            .lock()
            .unwrap()
            .iter()
            .filter(|r| r.url.ends_with("/file/delete"))
            .count(),
        1
    );
    let (code, value) = fixture.run(&["download-prepare", "/notes.txt"]).await;
    assert_eq!(code, 0);
    assert_eq!(value["data"]["preparation"]["destination_verified"], false);
    assert!(!value.to_string().contains("signature"));
    assert!(!value.to_string().contains("private"));
    fixture.finish();
}
#[tokio::test]
async fn 秒传文件自输入准备后变化时不发起业务网络() {
    let fixture = Fixture::new(Transport::default(), "direct");
    let file = fixture.root.join("input.txt");
    std::fs::write(&file, b"first").unwrap();
    let control = CommandControl::default();
    let prepared = prepare_input(
        parse([
            "ubaa-cli",
            "--json",
            "bhpan",
            "upload-fast",
            "/",
            file.to_str().unwrap(),
            "notes.txt",
            "--confirm-write",
        ])
        .unwrap(),
        &mut Cursor::new([]),
        &control,
    )
    .unwrap();
    std::fs::write(&file, b"changed file").unwrap();
    let result = execute_attempt(
        &prepared,
        &fixture.client,
        &control,
        &fixture.transport.transfer,
    )
    .await
    .into_result();
    assert_eq!(result.render(&control, &mut vec![], &mut vec![]), 2);
    assert_eq!(fixture.transport.calls.lock().unwrap().len(), 0);
    fixture.finish();
}

#[test]
fn 显式分享密码拒绝空输入但仍允许省略密码参数() {
    let argv = [
        "ubaa-cli",
        "bhpan",
        "share",
        "create",
        "/notes.txt",
        "--title",
        "合成",
        "--expires-at",
        "2027-01-01T00:00:00+08:00",
        "--allow",
        "download",
        "--confirm-write",
    ];
    let prepare = |explicit, bytes: &[u8]| {
        let mut arguments = argv.to_vec();
        if explicit {
            arguments.push("--password-stdin");
        }
        prepare_input(
            parse(arguments).unwrap(),
            &mut Cursor::new(bytes),
            &CommandControl::default(),
        )
    };
    assert!(prepare(false, b"").is_ok());
    assert!(prepare(true, b"synthetic\n").is_ok());
    for bytes in [b"".as_slice(), b"\n", b"\r\n"] {
        let result = prepare(true, bytes);
        assert!(matches!(result, Err(error) if error.code == ErrorCode::InvalidInput));
    }
}

#[test]
fn 无效分享链接在全部公共入口的准备阶段拒绝且不回显原值() {
    let fixture = Fixture::new(Transport::default(), "direct");
    let source = fixture.root.join("source");
    let output = fixture.root.join("output");
    std::fs::write(&source, b"content").unwrap();
    let link = "https://synthetic.invalid/link/do-not-echo";
    for arguments in [
        vec!["share", "open", link],
        vec!["share", "save", link, "/", "/", "--confirm-write"],
        vec![
            "share",
            "update",
            link,
            "--title",
            "合成",
            "--expires-at",
            "2027-01-01T00:00:00+08:00",
            "--allow",
            "download",
            "--confirm-write",
        ],
        vec!["share", "cancel", link, "--confirm-write"],
        vec![
            "upload",
            "/",
            source.to_str().unwrap(),
            "file",
            "--share-link",
            link,
            "--confirm-write",
        ],
        vec![
            "download",
            "/",
            "--share-link",
            link,
            "--output",
            output.to_str().unwrap(),
        ],
    ] {
        let mut argv = vec!["ubaa-cli", "bhpan"];
        argv.extend(&arguments);
        let result = prepare_input(
            parse(argv).unwrap(),
            &mut Cursor::new([]),
            &CommandControl::default(),
        );
        let Err(error) = result else {
            panic!("应在材料前拒绝：{}", arguments[..2].join(" "));
        };
        assert_eq!(error.code, ErrorCode::InvalidInput);
        assert!(!error.message.contains("do-not-echo"));
    }
    fixture.finish();
}

#[tokio::test]
async fn 目标查询期间改写文件阻止普通共享和秒传上传() {
    for (command, shared) in [("upload", false), ("upload", true), ("upload-fast", false)] {
        let fixture = Fixture::new(Transport::default(), "direct");
        let source = fixture.root.join("source");
        std::fs::write(&source, b"before").unwrap();
        *fixture.transport.rewrite_during_lookup.lock().unwrap() = Some(source.clone());
        let mut args = vec![
            command,
            "/",
            source.to_str().unwrap(),
            "notes.txt",
            "--confirm-write",
        ];
        if shared {
            args.extend(["--share-link", "synthetic-share"]);
        }
        let (code, _) = fixture.run(&args).await;
        assert_eq!(std::fs::read(source).unwrap(), b"changed during lookup");
        let sent_transfer = fixture
            .transport
            .calls
            .lock()
            .unwrap()
            .iter()
            .any(|r| r.url.ends_with("/osbeginupload") || r.url.ends_with("/predupload"));
        fixture.finish();
        assert!(
            !sent_transfer,
            "变更后不得发起文件传输：{command}，共享={shared}"
        );
        assert_eq!(code, 2);
    }
}

#[tokio::test]
async fn 公开聚合执行入口同样拒绝未确认云盘写入() {
    let fixture = Fixture::new(Transport::default(), "direct");
    let cli = ubaa_cli::command::parse(["ubaa-cli", "--json", "bhpan", "delete", "/notes.txt"])
        .unwrap()
        .cli()
        .clone();
    let control = CommandControl::default();
    let code = match prepare_input(cli.into(), &mut Cursor::new([]), &control) {
        Err(error) => ubaa_cli::command::render_startup_error(
            true,
            ubaa_cli::command::CliFeature::Bhpan,
            error,
            &mut vec![],
            &mut vec![],
        ),
        Ok(prepared) => execute_school_command(
            &prepared,
            &fixture.client,
            &control,
            &fixture.transport.transfer,
        )
        .await
        .render(&control, &mut vec![], &mut vec![]),
    };
    assert_eq!(code, 2);
    assert_eq!(fixture.transport.calls.lock().unwrap().len(), 0);
    fixture.finish();
}

#[tokio::test]
async fn 公共上传下载命令交付实际文件且不输出对象授权() {
    let fixture = Fixture::new(Transport::default(), "direct");
    let source = fixture.root.join("input.txt");
    std::fs::write(&source, b"hello").unwrap();
    let (code, value) = fixture
        .run(&[
            "upload",
            "/",
            source.to_str().unwrap(),
            "notes.txt",
            "--confirm-write",
        ])
        .await;
    assert_eq!(code, 0);
    assert!(!value.to_string().contains("private"));
    let upload = fixture.transport.transfer.lock().unwrap().take().unwrap();
    assert_eq!(upload.progress().phase, BhpanTransferPhase::Completed);
    let output = fixture.root.join("downloaded.txt");
    let (code, value) = fixture
        .run(&[
            "download",
            "/notes.txt",
            "--output",
            output.to_str().unwrap(),
        ])
        .await;
    assert_eq!(code, 0);
    assert_eq!(std::fs::read(output).unwrap(), b"hello");
    assert_eq!(value["data"]["operation"], "downloaded");
    let download = fixture.transport.transfer.lock().unwrap().take().unwrap();
    assert_eq!(download.progress().phase, BhpanTransferPhase::Completed);
    assert_eq!(download.progress().bytes, 5);
    assert!(!value.to_string().contains("signature"));
    fixture.finish();
}

#[tokio::test]
async fn 宿主取消正在下载的传输后不交付文件() {
    let fixture = Fixture::new(
        Transport {
            cancel_download: true,
            ..Transport::default()
        },
        "direct",
    );
    let output = fixture.root.join("cancelled.txt");
    let (code, value) = fixture
        .run(&[
            "download",
            "/notes.txt",
            "--output",
            output.to_str().unwrap(),
        ])
        .await;
    assert_ne!(code, 0);
    assert_eq!(value["ok"], false);
    assert!(!output.exists());
    let transfer = fixture.transport.transfer.lock().unwrap().take().unwrap();
    assert_eq!(transfer.progress().phase, BhpanTransferPhase::Cancelled);
}

#[tokio::test]
async fn 命令等待材料锁跨过绝对期限后不发送云盘写入() {
    use std::time::{Duration, Instant};
    let f = Fixture::new(Transport::default(), "direct");
    let parent = f
        .client
        .bhpan_personal_root()
        .await
        .unwrap()
        .items
        .remove(0);
    let file = f
        .client
        .bhpan_list(&parent.handle)
        .await
        .unwrap()
        .items
        .into_iter()
        .find(|item| item.name == "notes.txt")
        .unwrap();
    let materials = f.root.join("materials");
    std::fs::create_dir_all(&materials).unwrap();
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(materials.join(name), value).unwrap();
    }
    f.client.bind_shared_account(Some(
        ubaa_core::facade::SharedAccountGuard::new(&materials, 1).unwrap(),
    ));
    let control = CommandControl::new(Instant::now(), Duration::from_secs(1));
    let wait = control.clone();
    let (locked, ready) = std::sync::mpsc::sync_channel(0);
    let worker = std::thread::spawn(move || {
        let file = std::fs::OpenOptions::new()
            .read(true)
            .write(true)
            .open(materials.join("materials.lock"))
            .unwrap();
        file.lock().unwrap();
        locked.send(()).unwrap();
        while !wait.remaining().is_zero() {
            std::thread::sleep(Duration::from_millis(10));
        }
        assert!(wait.check().is_err());
        drop(file);
    });
    ready.recv().unwrap();
    // 锁释放前期限一定已到达，取消不能仅依赖异步定时器抢占本次轮询。
    let result =
        Box::pin(control.run(f.client.bhpan_execute_write(
            ubaa_core::facade::BhpanWriteIntent::Recycle { item: file.handle },
        )))
        .await;
    worker.join().unwrap();
    assert!(result.is_err());
    assert!(
        !f.transport
            .calls
            .lock()
            .unwrap()
            .iter()
            .any(|request| request.url.ends_with("/file/delete"))
    );
    f.finish();
}
