use super::*;
use crate::domain::RoutePolicy;
use crate::domain::bhpan::{
    BhpanItem, BhpanItemKind, BhpanPermission, BhpanShareSettings, BhpanTransferPhase,
    BhpanWriteIntent,
};
use crate::error::ErrorCode;
use crate::facade::NetworkState;
use crate::facade::testing::{
    FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport, RouteConfig,
};
use std::collections::VecDeque;
use std::sync::{Arc, Mutex};

pub(super) struct NeverProbe;
impl GatewayProbe for NeverProbe {
    fn probe(&self, _: std::time::Duration) -> NetworkState {
        panic!("固定路线不能探测网关")
    }
}
#[derive(Clone, Default)]
pub(super) struct Script {
    steps: Arc<Mutex<VecDeque<Step>>>,
}
struct Step {
    method: HttpMethod,
    path: &'static str,
    body: Option<serde_json::Value>,
    token: Option<&'static str>,
    secondary: Option<&'static str>,
    response: Result<HttpResponse>,
}
#[async_trait::async_trait]
impl HttpTransport for Script {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let step = self
            .steps
            .lock()
            .unwrap()
            .pop_front()
            .expect("不得额外发送请求或自动重试");
        assert_eq!(request.method, step.method);
        if step.path.starts_with("https://sso.buaa.edu.cn/") {
            assert_eq!(request.url.split('?').next(), step.path.split('?').next());
            let mut response = step.response?;
            response.final_url = request.url;
            return Ok(response);
        }
        if step.path == "/api/efast/v1/entry-item" {
            let cookie = request.headers.get("Cookie").map_or_default(String::as_str);
            assert!(cookie.contains("link_token:synthetic-share=share-fixture"));
            assert!(!cookie.contains("personal-cookie"));
        } else {
            assert!(
                !request.headers.contains_key("Cookie"),
                "Bearer API 不得携带个人或其他分享 Cookie"
            );
        }
        assert_eq!(
            request.url,
            format!("{}{path}", wire::ORIGIN, path = step.path)
        );
        assert_eq!(
            request.headers.get("Authorization").map(String::as_str),
            step.token
        );
        assert_eq!(
            request
                .headers
                .get("x-as-authorization")
                .map(String::as_str),
            step.secondary
        );
        if let Some(body) = step.body {
            let mut actual = serde_json::from_slice::<serde_json::Value>(&request.body).unwrap();
            if step.path.ends_with("/dupload") || step.path.ends_with("/osbeginupload") {
                assert!(
                    actual
                        .get("client_mtime")
                        .and_then(serde_json::Value::as_u64)
                        .is_some()
                );
                actual.as_object_mut().unwrap().remove("client_mtime");
            }
            assert_eq!(actual, body);
        }
        step.response
    }
}
impl Script {
    pub(super) fn add(
        &self,
        method: HttpMethod,
        path: &'static str,
        body: Option<serde_json::Value>,
        response: &[u8],
    ) {
        self.steps.lock().unwrap().push_back(Step {
            method,
            path,
            body,
            token: Some("Bearer personal-fixture"),
            secondary: None,
            response: Ok(HttpResponse::new(
                200,
                format!("{}{path}", wire::ORIGIN),
                response.to_vec(),
            )),
        });
    }
    fn oauth_unavailable(&self) {
        let path = "/anyshare/oauth2/login?redirect=%2Fanyshare%2Fzh-cn%2Fportal";
        self.steps.lock().unwrap().push_back(Step {
            method: HttpMethod::Get,
            path,
            body: None,
            token: None,
            secondary: None,
            response: Ok(HttpResponse::new(
                401,
                format!("{}{path}", wire::ORIGIN),
                Vec::new(),
            )),
        });
    }

    pub(super) fn status(&self, status: u16) {
        self.steps
            .lock()
            .unwrap()
            .back_mut()
            .unwrap()
            .response
            .as_mut()
            .unwrap()
            .status = status;
    }
    pub(super) fn done(&self) {
        assert_eq!(self.steps.lock().unwrap().len(), 0);
    }
}
fn executor() -> tokio::runtime::Runtime {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
}
fn client(script: Script) -> (UbaaClient, crate::test_tmp::TestTempDir) {
    let root = crate::test_tmp::test_temp_dir("ubaa_core_facade_bhpan").unwrap();
    let mut config = RouteConfig::default();
    config.replace_default_policy(RoutePolicy::Direct);
    let client = UbaaClient::with_routing(
        script,
        Script::default(),
        FileSessionStore::new(&root).unwrap(),
        config,
        NeverProbe,
    )
    .unwrap();
    client
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();
    {
        let mut bhpan = client.lock_bhpan();
        bhpan.binding = Some(client.bhpan_binding());
        bhpan.token = Some(SecretValue::new("personal-fixture"));
    }
    (client, root)
}
pub(super) fn item(client: &mut UbaaClient, scope: BhpanScope) -> BhpanItem {
    item_with_root(
        client,
        scope,
        if scope == BhpanScope::Personal {
            crate::domain::bhpan::BhpanRootKind::Personal
        } else {
            crate::domain::bhpan::BhpanRootKind::All
        },
    )
}
fn item_with_root(
    client: &mut UbaaClient,
    scope: BhpanScope,
    root_kind: crate::domain::bhpan::BhpanRootKind,
) -> BhpanItem {
    client.lock_bhpan().publish(Authority {
        item: parse::Item {
            id: "gns://fixture/target".into(),
            name: "目录".into(),
            kind: BhpanItemKind::Folder,
            bytes: None,
            created: None,
            modified: None,
        },
        scope,
        root_kind,
        root_id: "gns://fixture/target".into(),
        token: None,
        context: String::new(),
    })
}
#[test]
fn 目录请求与字段解析保持来源语义() {
    executor().block_on(async {
        let script = Script::default();
        script.add(HttpMethod::Get,"/api/efast/v1/owned-doc-lib",None,r#"[{"id":"gns://fixture/target","name":"个人"}]"#.as_bytes());
        script.add(HttpMethod::Post,"/api/efast/v1/dir/list",Some(json!({"by":"name","docid":"gns://fixture/target","sort":"asc"})),
            br#"{"dirs":[],"files":[{"docid":"gns://fixture/file","name":"notes.txt","size":12,"modified":1700000000123456}]}"#);
        let (client,root) = client(script.clone());
        let personal = client.bhpan_personal_root().await.unwrap();
        let page = client.bhpan_list(&personal.items[0].handle).await.unwrap();
        assert_eq!(page.range,BhpanListRange::Unknown);
        assert_eq!(page.items[0].bytes,Some(12));
        assert_eq!(page.items[0].modified_at,Some(1_700_000_000));
        assert_eq!(page.items[0].created_at,None);
        assert!(!serde_json::to_string(&page).unwrap().contains("gns://"));
        script.done(); drop(client); std::fs::remove_dir_all(root).unwrap();
    });
}
#[test]
fn 写确认消费一次且网络响应丢失保持结果未知() {
    executor().block_on(async {
        let script = Script::default();
        script.steps.lock().unwrap().push_back(Step {
            method: HttpMethod::Post,
            path: "/api/efast/v1/file/delete",
            body: Some(json!({"docid":"gns://fixture/target"})),
            token: Some("Bearer personal-fixture"),
            secondary: None,
            response: Err(UbaaError::new(
                ErrorCode::NetworkError,
                crate::error::ErrorKind::Network,
                true,
                "synthetic",
            )),
        });
        let (mut client, root) = client(script.clone());
        let item = item(&mut client, BhpanScope::Personal);
        let prepared = client
            .bhpan_prepare_write(BhpanWriteIntent::Recycle { item: item.handle })
            .await
            .unwrap();
        let error = client
            .bhpan_commit_write(&prepared.handle)
            .await
            .unwrap_err();
        assert_eq!(error.code, ErrorCode::NetworkError);
        assert!(!error.retryable);
        assert_eq!(
            client
                .bhpan_commit_write(&prepared.handle)
                .await
                .unwrap_err()
                .code,
            ErrorCode::InvalidInput
        );
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}
#[test]
fn 写入成功响应缺少身份不能报告成功() {
    executor().block_on(async {
        let script = Script::default();
        script.add(
            HttpMethod::Post,
            "/api/efast/v1/dir/create",
            Some(json!({"docid":"gns://fixture/target","name":"新目录","ondup":1})),
            b"{}",
        );
        let (mut client, root) = client(script.clone());
        let parent = item(&mut client, BhpanScope::Personal);
        let prepared = client
            .bhpan_prepare_write(BhpanWriteIntent::CreateFolder {
                parent: parent.handle,
                name: "新目录".into(),
            })
            .await
            .unwrap();
        assert_eq!(
            client
                .bhpan_commit_write(&prepared.handle)
                .await
                .unwrap_err()
                .code,
            ErrorCode::OutcomeUnknown
        );
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}
#[test]
fn 退出或路线变化后旧句柄不能发出业务请求() {
    executor().block_on(async {
        let script = Script::default();
        let (mut client, root) = client(script.clone());
        let target = item(&mut client, BhpanScope::Personal);
        let p = client
            .bhpan_prepare_write(BhpanWriteIntent::Recycle {
                item: target.handle.clone(),
            })
            .await
            .unwrap();
        client
            .route_generation
            .fetch_add(1, std::sync::atomic::Ordering::AcqRel);
        // 路线代次变化时旧确认须在认证请求前拒绝。
        assert!(client.bhpan_commit_write(&p.handle).await.is_err());
        client.clear_all_memory();
        assert_eq!(
            client.bhpan_list(&target.handle).await.unwrap_err().code,
            ErrorCode::AuthenticationRequired
        );
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}
#[test]
fn 接收分享不能取得个人文件管理权限() {
    executor().block_on(async {
        let script = Script::default();
        let (mut client, root) = client(script.clone());
        let target = item(&mut client, BhpanScope::ReceivedShare);
        assert!(
            client
                .bhpan_prepare_write(BhpanWriteIntent::Recycle {
                    item: target.handle.clone()
                })
                .await
                .is_err()
        );
        assert!(
            client
                .bhpan_prepare_write(BhpanWriteIntent::Rename {
                    item: target.handle,
                    name: "x".into()
                })
                .await
                .is_err()
        );
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}

#[test]
fn 同客户端账号变化后旧确认不能提交() {
    executor().block_on(async {
        let script = Script::default();
        let (mut client, root) = client(script.clone());
        let target = item(&mut client, BhpanScope::Personal);
        let p = client
            .bhpan_prepare_write(BhpanWriteIntent::Recycle {
                item: target.handle,
            })
            .await
            .unwrap();
        client
            .runtime_for(ConnectionMode::Direct)
            .remember_account_name(Some("different-fixture-account"));
        assert!(client.bhpan_commit_write(&p.handle).await.is_err());
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}

#[test]
fn 显式授权请求不会附带个人会话cookie() {
    executor().block_on(async {
        let script = Script::default();
        script.add(
            HttpMethod::Get,
            "/api/efast/v1/entry-doc-lib?sort=doc_lib_name&direction=asc",
            None,
            b"[]",
        );
        let (client, root) = client(script.clone());
        client
            .runtime_for(ConnectionMode::Direct)
            .set_scoped_cookie(
                "client.oauth2_token=personal-cookie; Path=/; Secure",
                wire::ORIGIN,
            )
            .unwrap();
        client.bhpan_roots(BhpanRootKind::All).await.unwrap();
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}

#[test]
fn 秒传使用协议摘要且本机文件变化后不提交() {
    executor().block_on(async {
        let script = Script::default();
        script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/predupload",
            Some(json!({"length":5,"slice_md5":"5d41402abc4b2a76b9719d911017c592"})),
            br#"{"match":true}"#,
        );
        let (mut client, root) = client(script.clone());
        let parent = item(&mut client, BhpanScope::Personal);
        let path = root.join("upload.fixture");
        std::fs::write(&path, b"hello").unwrap();
        let transfer = super::BhpanTransfer::new();
        let p = client
            .bhpan_prepare_fast_upload(&parent.handle, path.clone(), "notes.txt", transfer.clone())
            .await
            .unwrap();
        assert_eq!(
            transfer.progress().phase,
            BhpanTransferPhase::AwaitingConfirmation
        );
        std::fs::write(&path, b"changed").unwrap();
        assert!(client.bhpan_commit_write(&p.handle).await.is_err());
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}
#[test]
fn 任务取消与重复使用不能继续准备或发出写入() {
    executor().block_on(async {
        let script = Script::default();
        script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/predupload",
            Some(json!({"length":5,"slice_md5":"5d41402abc4b2a76b9719d911017c592"})),
            br#"{"match":true}"#,
        );
        let (mut client, root) = client(script.clone());
        let parent = item(&mut client, BhpanScope::Personal);
        let path = root.join("upload.fixture");
        std::fs::write(&path, b"hello").unwrap();
        let transfer = super::BhpanTransfer::new();
        let p = client
            .bhpan_prepare_fast_upload(&parent.handle, path.clone(), "notes.txt", transfer.clone())
            .await
            .unwrap();
        assert!(
            client
                .bhpan_prepare_fast_upload(&parent.handle, path, "notes.txt", transfer.clone())
                .await
                .is_err()
        );
        transfer.cancel();
        assert!(client.bhpan_commit_write(&p.handle).await.is_err());
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}

#[test]
fn 秒传成功与响应丢失分别记账且不重放() {
    executor().block_on(async {
        for lost in [false,true] {
            let script=Script::default();
            script.add(HttpMethod::Post,"/api/efast/v1/file/predupload",Some(json!({"length":5,"slice_md5":"5d41402abc4b2a76b9719d911017c592"})),br#"{"match":true}"#);
            let step=Step {method:HttpMethod::Post,path:"/api/efast/v1/file/dupload",body:Some(json!({"crc32":"3610a686","docid":"gns://fixture/target","length":5,"md5":"5d41402abc4b2a76b9719d911017c592","name":"notes.txt","ondup":1})),token:Some("Bearer personal-fixture"),secondary:None,
                response:if lost {Err(UbaaError::new(ErrorCode::NetworkError,crate::error::ErrorKind::Network,true,"synthetic"))}else{Ok(HttpResponse::new(200,format!("{}/api/efast/v1/file/dupload",wire::ORIGIN),br#"{"success":true}"#.to_vec()))}};
            script.steps.lock().unwrap().push_back(step);
            let (mut client,root)=client(script.clone());let parent=item(&mut client,BhpanScope::Personal);let path=root.join("upload.fixture");std::fs::write(&path,b"hello").unwrap();let transfer=super::BhpanTransfer::new();
            let p=client.bhpan_prepare_fast_upload(&parent.handle,path,"notes.txt",transfer.clone()).await.unwrap();
            let result=client.bhpan_commit_write(&p.handle).await;
            if lost {assert_eq!(result.unwrap_err().code,ErrorCode::NetworkError);assert_eq!(transfer.progress().phase,BhpanTransferPhase::Failed);}
            else {assert!(result.is_ok());assert_eq!(transfer.progress().phase,BhpanTransferPhase::Completed);}
            assert!(client.bhpan_commit_write(&p.handle).await.is_err());script.done();drop(client);std::fs::remove_dir_all(root).unwrap();
        }
    });
}
#[test]
fn 秒传未匹配不自动创建普通上传或分片会话() {
    executor().block_on(async {
        let script = Script::default();
        script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/predupload",
            Some(json!({"length":5,"slice_md5":"5d41402abc4b2a76b9719d911017c592"})),
            br#"{"match":false}"#,
        );
        let (mut client, root) = client(script.clone());
        let parent = item(&mut client, BhpanScope::Personal);
        let path = root.join("upload.fixture");
        std::fs::write(&path, b"hello").unwrap();
        let transfer = super::BhpanTransfer::new();
        assert!(
            client
                .bhpan_prepare_fast_upload(&parent.handle, path, "notes.txt", transfer.clone())
                .await
                .is_err()
        );
        assert_eq!(transfer.progress().phase, BhpanTransferPhase::Blocked);
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}

#[test]
fn 共享文档库拒绝秒传且不发送探测请求() {
    executor().block_on(async {
        for root_kind in [
            crate::domain::bhpan::BhpanRootKind::Shared,
            crate::domain::bhpan::BhpanRootKind::Department,
            crate::domain::bhpan::BhpanRootKind::Group,
        ] {
            let script = Script::default();
            let (mut client, root) = client(script.clone());
            let parent = item_with_root(&mut client, BhpanScope::Personal, root_kind);
            let path = root.join("upload.fixture");
            std::fs::write(&path, b"hello").unwrap();
            let transfer = super::BhpanTransfer::new();
            let error = client
                .bhpan_prepare_fast_upload(&parent.handle, path, "notes.txt", transfer)
                .await
                .unwrap_err();
            assert_eq!(error.code, ErrorCode::InvalidInput);
            assert_eq!(error.message, "秒传只支持个人文档库");
            script.done();
            drop(client);
            std::fs::remove_dir_all(root).unwrap();
        }
    });
}

#[test]
fn all_entry_verifies_personal_root_before_fast_upload() {
    executor().block_on(async {
        let script = Script::default();
        script.add(
            HttpMethod::Get,
            "/api/efast/v1/owned-doc-lib",
            None,
            br#"[{"id":"gns://fixture/target","name":"personal"}]"#,
        );
        script.add(
            HttpMethod::Post,
            "/api/efast/v1/file/predupload",
            Some(json!({
                "length": 5,
                "slice_md5": "5d41402abc4b2a76b9719d911017c592"
            })),
            br#"{"match":false}"#,
        );
        let (mut client, root) = client(script.clone());
        let parent = item_with_root(
            &mut client,
            BhpanScope::Personal,
            crate::domain::bhpan::BhpanRootKind::All,
        );
        let path = root.join("upload.fixture");
        std::fs::write(&path, b"hello").unwrap();
        let transfer = super::BhpanTransfer::new();
        let error = client
            .bhpan_prepare_fast_upload(&parent.handle, path, "notes.txt", transfer)
            .await
            .unwrap_err();
        assert_eq!(error.message, "该文件不支持秒传，请改用普通上传");
        script.done();
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    });
}

#[path = "operation_tests.rs"]
mod operations;

#[test]
fn 重复刷新同一对象不会累积旧目标或旧分享() {
    let (mut client, root) = client(Script::default());
    let first = item(&mut client, BhpanScope::Personal);
    for _ in 0..100 {
        item(&mut client, BhpanScope::Personal);
    }
    assert_eq!(client.lock_bhpan().items.len(), 1);
    assert_eq!(
        client.lock_bhpan().item(&first.handle).unwrap().item.name,
        "目录"
    );
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn 当次动态授权允许_direct对象传输且保留_web_vpn未验证() {
    let (client, root) = client(Script::default());
    let capabilities = client.bhpan_capabilities();
    assert_eq!(
        capabilities.object_transfer,
        crate::domain::bhpan::BhpanCapability::Available
    );
    assert_eq!(
        capabilities.webvpn,
        crate::domain::bhpan::BhpanCapability::Unverified
    );
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[path = "pagination_tests.rs"]
mod pagination;

#[tokio::test]
async fn oauth_rejection_evicts_token_in_all_seven_paths_and_blocks_upload_fallback() {
    for (index, method, path) in [
        (0, HttpMethod::Post, "/api/efast/v1/dir/size"),
        (1, HttpMethod::Post, "/api/efast/v1/file/getsuggestname"),
        (2, HttpMethod::Get, "/api/efast/v1/owned-doc-lib"),
        (
            3,
            HttpMethod::Get,
            "/api/doc-share/v1/docs-shared-with-anyone",
        ),
        (
            4,
            HttpMethod::Get,
            "/api/shared-link/v1/document/folder/gns%3A%2F%2Ffixture%2Ftarget?type=anonymous",
        ),
        (5, HttpMethod::Post, "/api/efast/v1/file/batchdownload"),
        (6, HttpMethod::Post, "/api/efast/v1/file/predupload"),
    ] {
        let script = Script::default();
        script.add(method, path, None, b"");
        script.status(401);
        script.oauth_unavailable();
        let (mut client, root) = client(script.clone());
        let parent = item(&mut client, BhpanScope::Personal);
        let handle = parent.handle.as_str();
        let cached = SecretValue::new("personal-fixture");
        let binding = client.bhpan_binding();
        client.bhpan_token.set(binding.clone(), cached);

        let result = match index {
            0 => client.bhpan_size(handle).await.map(drop),
            1 => client
                .bhpan_suggest_name(handle, "notes.txt")
                .await
                .map(drop),
            2 => client.bhpan_recycle().await.map(drop),
            3 => client.bhpan_share_history().await.map(drop),
            4 => client.bhpan_share_records(handle).await.map(drop),
            5 => client
                .bhpan_download_preparation(std::slice::from_ref(&parent.handle), "download")
                .await
                .map(drop),
            6 => {
                let file = root.join("notes.txt");
                std::fs::write(&file, b"fixture").unwrap();
                client
                    .bhpan_upload_file(handle, file, "notes.txt", BhpanTransfer::new())
                    .await
                    .map(drop)
            }
            _ => unreachable!(),
        };
        assert!(is_bhpan_token_rejected(&result.unwrap_err()), "{path}");
        assert!(client.lock_bhpan().token.is_none(), "{path}");
        assert!(client.bhpan_token.get(&binding).is_none(), "{path}");
        script.done();
    }
}

#[tokio::test]
async fn private_read_retries_once_with_a_new_oauth_token() {
    let script = Script::default();
    let path = "/api/doc-share/v1/docs-shared-with-anyone";
    script.add(HttpMethod::Get, path, None, b"");
    script.status(401);

    add_fresh_oauth(&script);
    add_share_history(&script);
    let (client, _root) = client(script.clone());
    assert_eq!(client.bhpan_share_history().await.unwrap().len(), 0);
    script.done();
}

fn add_fresh_oauth(script: &Script) {
    let login = "/anyshare/oauth2/login?redirect=%2Fanyshare%2Fzh-cn%2Fportal";
    let callback = "/anyshare/oauth2/login/callback";
    let refresh = "/anyshare/oauth2/login/refreshToken";
    for target in [login, callback, refresh] {
        script.add(HttpMethod::Get, target, None, b"");
        let mut steps = script.steps.lock().unwrap();
        let step = steps.back_mut().unwrap();
        step.token = None;
        let response = step.response.as_mut().unwrap();
        if target == login {
            response.status = 302;
            response
                .headers
                .insert("Location".into(), vec![callback.into()]);
        } else if target == refresh {
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["client.oauth2_token=fixture-fresh; Path=/; Secure".into()],
            );
        }
    }
}

fn add_share_history(script: &Script) {
    script.add(
        HttpMethod::Get,
        "/api/doc-share/v1/docs-shared-with-anyone",
        None,
        br#"{"entries":[]}"#,
    );
    script.steps.lock().unwrap().back_mut().unwrap().token = Some("Bearer fixture-fresh");
}

#[tokio::test]
async fn oauth_and_main_session_recovery_preserve_directory_handles() {
    let script = Script::default();
    script.add(
        HttpMethod::Get,
        "/api/doc-share/v1/docs-shared-with-anyone",
        None,
        b"",
    );
    script.status(401);
    script.oauth_unavailable();
    add_sso_recovery(&script);
    add_fresh_oauth(&script);
    add_share_history(&script);
    script.add(
        HttpMethod::Post,
        "/api/efast/v1/dir/list",
        Some(json!({"by":"name","docid":"gns://fixture/target","sort":"asc"})),
        br#"{"dirs":[],"files":[]}"#,
    );
    script.steps.lock().unwrap().back_mut().unwrap().token = Some("Bearer fixture-fresh");

    let (mut client, _root) = client(script.clone());
    client
        .runtime_for(ConnectionMode::Direct)
        .confirm_route_identity(&crate::domain::UserProfile {
            school_id: Some("fixture-user".into()),
            username: Some("fixture-user".into()),
            ..Default::default()
        });
    client.remember_account_username("fixture-user");
    client.lock_bhpan().binding = Some(client.bhpan_binding());
    let target = item(&mut client, BhpanScope::Personal);
    let before = client.bhpan_binding().authentication;
    client.enable_interactive_l0b();
    let mut events = client.subscribe_events();
    let reply = async {
        while let Some(event) = events.recv().await {
            if let crate::events::CoreEvent::RequestL0bCredential { request_id } = event {
                assert!(client.supply_l0b_credential(
                    request_id,
                    zeroize::Zeroizing::new("fixture-password".into())
                ));
                break;
            }
        }
    };
    let read = async {
        client.bhpan_share_history().await.unwrap();
        assert_ne!(client.bhpan_binding().authentication, before);
        assert!(client.bhpan_token.get(&client.bhpan_binding()).is_some());
        assert_eq!(client.bhpan_list(&target.handle).await.unwrap().items, []);
    };
    tokio::time::timeout(crate::test_timeout::TEST_HANG_TIMEOUT, async {
        tokio::join!(reply, read);
    })
    .await
    .unwrap();
    script.done();
}

fn add_sso_recovery(script: &Script) {
    let login = "https://sso.buaa.edu.cn/login";
    script.add(HttpMethod::Get, login, None, b"");
    script.status(401);
    script.add(
        HttpMethod::Get,
        login,
        None,
        br#"<form id="fm1"><input name="execution" value="fixture-execution"></form>"#,
    );
    for method in [HttpMethod::Post, HttpMethod::Get] {
        script.add(method, login, None, b"");
        let mut steps = script.steps.lock().unwrap();
        let response = steps.back_mut().unwrap().response.as_mut().unwrap();
        response.status = 302;
        let location = if method == HttpMethod::Post {
            "https://uc.buaa.edu.cn/"
        } else {
            "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp&ticket=ST-fixture"
        };
        response
            .headers
            .insert("Location".into(), vec![location.into()]);
    }
    script.add(
        HttpMethod::Get,
        "https://sso.buaa.edu.cn/serviceValidate",
        None,
        br#"{"user":"fixture-user","attributes":{"employeeNumber":["fixture-user"]}}"#,
    );
}

#[tokio::test]
async fn external_session_change_blocks_oauth_read_retry() {
    struct LogoutTransport;
    #[async_trait::async_trait]
    impl HttpTransport for LogoutTransport {
        async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
            assert_eq!(
                crate::facade::testing::from_webvpn_url(&request.url).unwrap(),
                "https://sso.buaa.edu.cn/logout"
            );
            Ok(HttpResponse::new(200, request.url, Vec::new()))
        }
    }

    for logout in [true, false] {
        let root = crate::test_tmp::test_temp_dir("bhpan_external_session_change").unwrap();
        let client = UbaaClient::with_routing(
            LogoutTransport,
            LogoutTransport,
            FileSessionStore::new(&root).unwrap(),
            RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
            NeverProbe,
        )
        .unwrap();
        client
            .runtime_for(ConnectionMode::Direct)
            .refresh_authentication(&mut || {})
            .unwrap();
        client
            .runtime_for(ConnectionMode::Direct)
            .confirm_route_identity(&crate::domain::UserProfile {
                school_id: Some("fixture-a".into()),
                username: Some("fixture-a".into()),
                ..Default::default()
            });
        client.remember_account_username("fixture-a");
        let binding = client.bhpan_binding();
        client
            .bhpan_token
            .set(binding, SecretValue::new("fixture-token"));
        let result = client
            .bhpan_call_read(None, |_, _| async {
                if logout {
                    client.logout().await.unwrap();
                } else {
                    client
                        .runtime_for(ConnectionMode::Direct)
                        .remember_account_name(Some("fixture-b"));
                }
                crate::features::bhpan::wire::status(
                    &HttpResponse::new(401, wire::ORIGIN, Vec::new()),
                    false,
                )
            })
            .await;
        assert_eq!(result.unwrap_err().code, ErrorCode::AuthenticationRequired);
    }
}

#[test]
fn 云盘旧响应不能发放新账号的目录句柄() {
    let (client, _root) = client(Script::default());
    let binding = client.bhpan_binding();
    let mut runtime = client.runtime_for(ConnectionMode::Direct);
    runtime.renew_authentication_generation();
    runtime.remember_account_name(Some("fixture-next-account"));
    client.bhpan_scope().unwrap();

    let roots = vec![parse::Item {
        id: "gns://fixture/old-account".into(),
        name: "旧目录".into(),
        kind: BhpanItemKind::Folder,
        bytes: None,
        created: None,
        modified: None,
    }];
    let error = client
        .bhpan_page(
            (roots, binding),
            BhpanScope::Personal,
            BhpanRootKind::Personal,
            None,
            None,
            "",
        )
        .unwrap_err();
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(client.lock_bhpan().items.len(), 0);
}
