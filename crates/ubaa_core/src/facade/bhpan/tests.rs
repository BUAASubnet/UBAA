use super::*;
use crate::domain::bhpan::{
    BhpanItem, BhpanItemKind, BhpanPermission, BhpanShareSettings, BhpanTransferPhase,
    BhpanWriteIntent,
};
use crate::error::ErrorCode;
use crate::facade::testing::{
    EncryptedFileSessionStore, FakeBhpanTransport as Script, HttpRequest, HttpResponse, TestProbe,
    bhpan::Step,
};
impl Script {
    pub(super) fn add(
        &self,
        method: HttpMethod,
        path: &'static str,
        body: Option<serde_json::Value>,
        response: &[u8],
    ) {
        self.push_step(Step {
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
        self.push_step(Step {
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
fn client(script: Script) -> (UbaaClient, ubaa_test_support::TestTempDir) {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_facade_bhpan").unwrap();
    let config = Some(crate::facade::ConnectionMode::Direct);
    let client = UbaaClient::with_routing(
        script,
        Script::default(),
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        config,
        TestProbe::Never,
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
            rev: None,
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
        script.push_step(Step {
            method: HttpMethod::Post,
            path: "/api/efast/v1/dir/delete",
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
            script.push_step(step);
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
        client.bhpan_personal_root().await.unwrap();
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

fn cold_client(script: Script) -> (UbaaClient, ubaa_test_support::TestTempDir) {
    let (initial, root) = client(Script::default());
    let mut rt = initial.runtime_for(ConnectionMode::Direct);
    rt.remember_account_name(Some("fixture-a"));
    rt.set_scoped_cookie(
        "client.oauth2_token=personal-fixture; Path=/; Secure",
        wire::ORIGIN,
    )
    .unwrap();
    rt.refresh_authentication(&mut || {}).unwrap();
    drop((rt, initial));
    (reopen_client(script, &root), root)
}

fn reopen_client(script: Script, root: &std::path::Path) -> UbaaClient {
    UbaaClient::with_routing(
        script,
        Script::default(),
        EncryptedFileSessionStore::fixture(root).unwrap(),
        Some(ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap()
}

#[tokio::test]
async fn 冷启动复用直连会话中的云盘授权且显式登录重新授权() {
    let script = Script::default();
    script.add(
        HttpMethod::Get,
        "/api/doc-share/v1/docs-shared-with-anyone",
        None,
        br#"{"entries":[]}"#,
    );
    add_fresh_oauth(&script);
    add_share_history(&script);
    let (client, _root) = cold_client(script.clone());
    client.bhpan_share_history().await.unwrap();
    client.bhpan_login().await.unwrap();
    client.bhpan_share_history().await.unwrap();
    script.done();
}

#[tokio::test]
async fn 显式登录先验证路线并在重新授权前清除适用于云盘的所有令牌() {
    let script = Script::default();
    let (client, root) = cold_client(script.clone());
    client.bhpan_ready().await.unwrap();
    let binding = client.bhpan_binding();
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
    assert!(
        client
            .bhpan_login()
            .await
            .unwrap_err()
            .is_bhpan_route_unverified()
    );
    assert!(client.lock_bhpan().token.is_some());
    assert!(client.bhpan_token.get(&binding).is_some());
    let mut rt = client.runtime_for(ConnectionMode::Direct);
    assert!(auth::cached_oauth_token(&rt).unwrap().is_some());

    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
    rt.set_scoped_cookie(
        "client.oauth2_token=fixture-parent; Domain=buaa.edu.cn; Path=/anyshare; Secure",
        wire::ORIGIN,
    )
    .unwrap();
    rt.refresh_authentication(&mut || {}).unwrap();
    script.oauth_unavailable();
    assert!(is_bhpan_token_rejected(
        &client.bhpan_login().await.unwrap_err()
    ));
    drop((rt, client));
    let reopened = reopen_client(script.clone(), &root);
    let mut rt = reopened.runtime_for(ConnectionMode::Direct);
    assert!(
        rt.cookie_value(
            "client.oauth2_token",
            &format!("{}/anyshare/", wire::ORIGIN)
        )
        .unwrap()
        .is_none()
    );
    script.done();
}

#[tokio::test]
async fn 冷启动授权被拒后清除旧_cookie并只重新授权一次() {
    let script = Script::default();
    script.add(
        HttpMethod::Get,
        "/api/doc-share/v1/docs-shared-with-anyone",
        None,
        b"",
    );
    script.status(401);
    add_fresh_oauth(&script);
    add_share_history(&script);
    let (client, _root) = cold_client(script.clone());
    client.bhpan_share_history().await.unwrap();
    script.done();
}

#[tokio::test]
async fn 云盘返回401且重新授权失败后重启不再使用旧_cookie() {
    let script = Script::default();
    script.add(
        HttpMethod::Get,
        "/api/doc-share/v1/docs-shared-with-anyone",
        None,
        b"",
    );
    script.status(401);
    script.oauth_unavailable();
    let (client, root) = cold_client(script.clone());
    assert!(is_bhpan_token_rejected(
        &client.bhpan_share_history().await.unwrap_err()
    ));
    drop(client);

    add_fresh_oauth(&script);
    add_share_history(&script);
    let reopened = reopen_client(script.clone(), &root);
    reopened.bhpan_share_history().await.unwrap();
    script.done();
}

#[test]
fn 冷启动后另一账号登录清除原账号的云盘_cookie并保留主会话() {
    let (client, root) = cold_client(Script::default());
    let mut rt = client.runtime_for(ConnectionMode::Direct);
    assert!(auth::cached_oauth_token(&rt).unwrap().is_some());
    rt.set_scoped_cookie(
        "client.oauth2_token=fixture-parent; Domain=buaa.edu.cn; Path=/; Secure",
        wire::ORIGIN,
    )
    .unwrap();
    rt.set_scoped_cookie(
        "client.oauth2_refresh_token=fixture-refresh; Domain=buaa.edu.cn; Path=/; Secure",
        wire::ORIGIN,
    )
    .unwrap();
    rt.set_scoped_cookie("login_challenge=fixture; Path=/; Secure", wire::ORIGIN)
        .unwrap();
    let sso = "https://sso.buaa.edu.cn/";
    rt.set_scoped_cookie("SESSION=fixture; Path=/; Secure", sso)
        .unwrap();
    rt.set_scoped_cookie("client.oauth2_token=fixture-other; Path=/; Secure", sso)
        .unwrap();
    rt.refresh_authentication_for_login(&mut || {}, Some("fixture-b"))
        .unwrap();
    assert!(auth::cached_oauth_token(&rt).unwrap().is_none());
    drop((rt, client));

    let reopened = reopen_client(Script::default(), &root);
    let mut rt = reopened.runtime_for(ConnectionMode::Direct);
    assert!(auth::cached_oauth_token(&rt).unwrap().is_none());
    assert!(
        rt.cookie_value("login_challenge", wire::ORIGIN)
            .unwrap()
            .is_none()
    );
    assert!(
        rt.cookie_value("client.oauth2_refresh_token", wire::ORIGIN)
            .unwrap()
            .is_none()
    );
    assert!(rt.cookie_value("SESSION", sso).unwrap().is_some());
    assert!(
        rt.cookie_value("client.oauth2_token", sso)
            .unwrap()
            .is_some()
    );
}

#[tokio::test]
async fn 账号授权撤销后拒绝交付缓存的个人根目录() {
    let script = Script::default();
    script.add(
        HttpMethod::Get,
        "/api/efast/v1/owned-doc-lib",
        None,
        br#"[{"id":"gns://fixture/root","name":"root"}]"#,
    );
    let (client, _root) = cold_client(script.clone());
    let fence = crate::facade::AccountFence::new(1);
    client.bind_account_fence(Some(fence.clone()));
    client
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("fixture-a"));
    client.bhpan_personal_root().await.unwrap();
    assert!(client.try_bhpan_ready_fast(None).is_some());
    fence.revoke();
    assert!(
        client
            .bhpan_personal_root()
            .await
            .unwrap_err()
            .is_shared_account_conflict()
    );
    script.done();
}

#[tokio::test]
async fn 个人根目录跨读取和回收站复用且登录或路线变化后重新获取() {
    let script = Script::default();
    let root_path = "/api/efast/v1/owned-doc-lib";
    let root_body = br#"[{"id":"gns://fixture/root","name":"root"}]"#;
    script.add(HttpMethod::Get, root_path, None, root_body);
    let recycle = || {
        script.add(
            HttpMethod::Post,
            "/api/efast/v1/recycle/list",
            Some(json!({"by":"time","docid":"gns://fixture/root","limit":100,"sort":"desc","start":0})),
            br#"{"dirs":[],"files":[]}"#,
        );
    };
    recycle();
    script.status(401);
    add_fresh_oauth(&script);
    recycle();
    script.steps.lock().unwrap().back_mut().unwrap().token = Some("Bearer fixture-fresh");
    add_fresh_oauth(&script);
    for _ in 0..2 {
        script.add(HttpMethod::Get, root_path, None, root_body);
        script.steps.lock().unwrap().back_mut().unwrap().token = Some("Bearer fixture-fresh");
    }
    let (client, _root) = client(script.clone());
    let first = client.bhpan_personal_root().await.unwrap();
    let reader = client.clone_shared_handle();
    assert_eq!(
        reader.bhpan_personal_root().await.unwrap().items,
        first.items
    );
    reader.bhpan_recycle().await.unwrap();
    client.bhpan_login().await.unwrap();
    client.bhpan_personal_root().await.unwrap();
    client
        .route_generation
        .fetch_add(1, std::sync::atomic::Ordering::AcqRel);
    client.bhpan_personal_root().await.unwrap();
    script.done();
}

#[tokio::test]
async fn 仅已核验的同账号缓存可跳过云盘认证锁() {
    use crate::facade::operation_control::with_command_route_owner;
    use futures_util::FutureExt;

    let (client, _root) = client(Script::default());
    client
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("fixture-user"));
    client.remember_account_username("fixture-user");
    client.bhpan_scope().unwrap();
    let binding = client.bhpan_binding();
    client
        .bhpan_token
        .set(binding.clone(), SecretValue::new("personal-fixture"));
    let _gate = client
        .auth_tree
        .subsystem_gate(SubsystemKind::Bhpan)
        .lock()
        .await;
    let ready = client.bhpan_ready_bound(Some(&binding)).now_or_never();
    assert!(matches!(ready, Some(Ok((_, current))) if current == binding));
    assert!(client.lock_bhpan().token.is_none());
    let other = with_command_route_owner("fixture-other".into(), client.bhpan_ready_bound(None));
    assert!(other.now_or_never().is_none());
}

#[tokio::test]
async fn 重认证更新绑定前并发读取等待认证锁并保留原目录句柄() {
    use futures_util::FutureExt;

    let (mut client, _root) = client(Script::default());
    let mut rt = client.runtime_for(ConnectionMode::Direct);
    rt.remember_account_name(Some("fixture-user"));
    let previous = client.bhpan_binding();
    client.lock_bhpan().binding = Some(previous.clone());
    let target = item(&mut client, BhpanScope::Personal);
    let reader = client.clone_shared_handle();
    let _gate = client
        .auth_tree
        .subsystem_gate(SubsystemKind::Bhpan)
        .lock()
        .await;
    rt.renew_authentication_generation();
    rt.remember_account_name(Some("fixture-user"));
    assert!(reader.bhpan_binding() != previous);
    assert!(reader.try_bhpan_ready_fast(None).is_none());
    assert!(reader.bhpan_ready_bound(None).now_or_never().is_none());
    let bhpan = client.lock_bhpan();
    assert!(bhpan.binding.as_ref() == Some(&previous));
    assert_eq!(bhpan.item(&target.handle).unwrap().item.name, target.name);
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
    let refresh = "/anyshare/oauth2/login/refreshToken?isforced=false";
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
    tokio::time::timeout(crate::facade::testing::TEST_HANG_TIMEOUT, async {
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
    use crate::facade::testing::FnTransport;
    let logout_transport = FnTransport(|request: HttpRequest| {
        assert_eq!(
            crate::facade::testing::from_webvpn_url(&request.url).unwrap(),
            "https://sso.buaa.edu.cn/logout"
        );
        Ok(HttpResponse::new(200, request.url, Vec::new()))
    });

    for logout in [true, false] {
        let root = ubaa_test_support::test_temp_dir("bhpan_external_session_change").unwrap();
        let client = UbaaClient::with_routing(
            logout_transport.clone(),
            logout_transport.clone(),
            EncryptedFileSessionStore::fixture(&root).unwrap(),
            Some(crate::facade::ConnectionMode::Direct),
            TestProbe::Never,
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
        rev: None,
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

#[tokio::test]
async fn 云盘重认证保留验票网络错误() {
    use crate::facade::testing::{FnTransport, PanicTransport};
    let root = ubaa_test_support::test_temp_dir("bhpan_sso_failure").unwrap();
    let client = UbaaClient::with_routing(
        FnTransport(|_| Err(UbaaError::network_error("合成验票失败"))),
        PanicTransport,
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        Some(ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    let mut runtime = client.runtime_for(ConnectionMode::Direct);
    runtime.refresh_authentication(&mut || {}).unwrap();
    runtime.remember_account_name(Some("synthetic-account"));
    let mut binding = client.bhpan_binding();
    let error = client
        .reauth_bhpan(
            &mut binding,
            client
                .auth_tree
                .l1_gate(ConnectionMode::Direct)
                .current_gen(),
        )
        .await
        .unwrap_err();
    assert_eq!(error.code, ErrorCode::NetworkError);
}

#[tokio::test]
async fn 冷启动访问授权失效时先刷新且退出后不复用刷新授权() {
    let script = Script::default();
    let (initial, root) = cold_client(script.clone());
    let mut rt = initial.runtime_for(ConnectionMode::Direct);
    rt.set_scoped_cookie(
        "client.oauth2_refresh_token=fixture-refresh; Path=/; Secure",
        wire::ORIGIN,
    )
    .unwrap();
    rt.refresh_authentication(&mut || {}).unwrap();
    drop((rt, initial));
    let client = reopen_client(script.clone(), &root);
    script.add(
        HttpMethod::Get,
        "/api/doc-share/v1/docs-shared-with-anyone",
        None,
        b"",
    );
    script.status(401);
    let refresh = "https://bhpan.buaa.edu.cn/anyshare/oauth2/login/refreshToken?isforced=false";
    let mut response = HttpResponse::new(200, refresh, vec![]);
    response.headers.insert(
        "Set-Cookie".into(),
        vec!["client.oauth2_token=fixture-fresh; Path=/; Secure".into()],
    );
    script.push_step(Step {
        method: HttpMethod::Get,
        path: refresh,
        body: None,
        token: None,
        secondary: None,
        response: Ok(response),
    });
    add_share_history(&script);
    client.bhpan_share_history().await.unwrap();
    assert!(
        script.calls.lock().unwrap()[1].headers["Cookie"].contains("client.oauth2_refresh_token=")
    );
    script.done();
    client.logout().await.unwrap();
    drop(client);
    let reopened = reopen_client(script, &root);
    let mut rt = reopened.runtime_for(ConnectionMode::Direct);
    assert!(
        rt.cookie_value("client.oauth2_refresh_token", refresh)
            .unwrap()
            .is_none()
    );
    assert!(auth::cached_oauth_token(&rt).unwrap().is_none());
}
