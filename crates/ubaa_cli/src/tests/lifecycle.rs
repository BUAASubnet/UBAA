use super::{Capture, CommandControl, Cursor, Streams, run_with};
use crate::session::{Error, Session};
use crate::vault::Vault;
use async_trait::async_trait;
use serde_json::Value;
use std::{
    fs::{self, File},
    io::Write,
    path::{Path, PathBuf},
    sync::Arc,
};
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
    from_webvpn_url,
};
use ubaa_core::facade::{
    self as core, UbaaClient,
    testing::{sso_fixture_response, sso_fixture_ticket},
};
use ubaa_test_support::{TestTempDir, test_temp_dir};

const INDEX: &str = "account-state.v1";
const CREDENTIAL: &str = "credential";
const LOGIN: &[&str] = &["auth", "login", "--username-stdin", "--password-stdin"];
const WRITE: &[&str] = &["bykc", "select", "--course-id", "42"];
const DRAFT:&[u8]=br#"{"kind":"event","title":"fixture-event","start":"2026-12-01T09:00:00+08:00","end":"2026-12-01T10:00:00+08:00"}"#;

struct Sandbox {
    root: TestTempDir,
    vault: Arc<Vault>,
}
impl Sandbox {
    fn new() -> Self {
        let root = test_temp_dir("cli_lifecycle").unwrap();
        let vault = Arc::new(Vault::memory(root.join("coord")).unwrap());
        Self { root, vault }
    }
    fn index(&self) -> Value {
        self.vault
            .coordinate(|tx| Ok(serde_json::from_str(&tx.read(INDEX)?.unwrap()).unwrap()))
            .unwrap()
    }
    async fn session(&self, dir: &str) -> Session {
        Session::open(self.root.join(dir), self.vault.clone(), || true)
            .await
            .unwrap()
    }
    async fn context(&self) -> crate::ops::OperationContext {
        let root = self.root.to_path_buf();
        crate::ops::OperationContext::with_factory(self.session("a").await, move |options| {
            open_client(&root, options, None)
        })
    }
    async fn run(&self, dir: &str, args: &[&str], input: &'static [u8]) -> (i32, Value) {
        let root = self.root.join(dir);
        let arguments = ["ubaa-cli", "--json", "--config-dir", root.to_str().unwrap()]
            .into_iter()
            .chain(args.iter().copied())
            .map(Into::into)
            .collect();
        let out = Capture::default();
        let err = Capture::default();
        let streams = Streams::new(Cursor::new(input), out.clone(), err.clone());
        let code = Box::pin(run_with(
            arguments,
            CommandControl::default(),
            streams,
            |path| async move {
                assert_eq!(path.as_ref(), Some(&root));
                let session = self.session(dir).await;
                let local = args[0] == "agenda" && args[1] != "sync";
                let revoke = self
                    .root
                    .join("change-owner")
                    .exists()
                    .then(|| session.clone());
                let sandbox_root = self.root.to_path_buf();
                Ok(crate::ops::OperationContext::with_factory(
                    session,
                    move |options| {
                        assert!(!local);
                        open_client(&sandbox_root, options, revoke.clone())
                    },
                ))
            },
        ))
        .await;
        for sink in [&out, &err] {
            let bytes = sink.0.lock().unwrap();
            let text = String::from_utf8_lossy(&bytes);
            assert!(!text.contains("synthetic-only") && !text.contains("fixture-ticket"));
        }
        let value: Value = serde_json::from_slice(&out.0.lock().unwrap()).unwrap();
        assert_eq!(value["ok"], code == 0);
        (code, value)
    }
    async fn login(&self, dir: &str) {
        let (code, result) = self.run(dir, LOGIN, b"fixture-a\nsynthetic-only\n").await;
        assert_eq!(code, 0, "登录错误类别：{}", result["error"]["code"]);
        assert!(self.session(dir).await.can_restore());
    }
    fn session_file(&self, dir: &str) -> PathBuf {
        let id = core_id(&self.index());
        ubaa_core::account::AccountPaths::new(self.root.join(dir), id).session_file()
    }
    fn store(&self, dir: &str) -> EncryptedFileSessionStore {
        use base64::Engine as _;
        let id = core_id(&self.index());
        let raw = self
            .vault
            .coordinate(|tx| tx.read(&format!("cache-key.{id}")))
            .unwrap()
            .unwrap();
        let key: [u8; 32] = base64::engine::general_purpose::STANDARD
            .decode(raw.as_bytes())
            .unwrap()
            .try_into()
            .unwrap();
        let paths = ubaa_core::account::AccountPaths::new(self.root.join(dir), id);
        EncryptedFileSessionStore::new(&paths, &ubaa_core::crypto::AccountKey::from_bytes(key))
            .unwrap()
            .with_process_lock(self.vault.lock_path())
    }
    fn slots(&self, dir: &str) -> (bool, bool) {
        let saved = self.store(dir).routes().unwrap();
        saved.map_or((false, false), |s| (s.direct.is_some(), s.webvpn.is_some()))
    }
}
fn core_id(index: &Value) -> ubaa_core::account::AccountId {
    ubaa_core::account::AccountId::parse(index["owner"]["dataId"].as_str().unwrap()).unwrap()
}

#[derive(Clone)]
struct Fixture(PathBuf, Option<Session>);
impl GatewayProbe for Fixture {
    fn probe(&self, _: std::time::Duration) -> core::NetworkState {
        if self.0.join("campus").exists() {
            core::NetworkState::Campus
        } else {
            core::NetworkState::OffCampus
        }
    }
}
fn open_client(
    sandbox_root: &Path,
    mut options: core::ClientOptions,
    fence: Option<Session>,
) -> Result<UbaaClient, Error> {
    let transport = Fixture(sandbox_root.to_owned(), fence);
    options.enable_ibuaa = false;
    let mut client =
        UbaaClient::with_test_options(transport.clone(), transport.clone(), transport, options)?;
    core::testing::set_captcha_recognizer(&mut client, |_| None);
    Ok(client)
}
impl Fixture {
    fn check_status_request(&self, request: &HttpRequest, url: &str) -> core::Result<()> {
        if self.0.join("only-vpn-status").exists() {
            assert_ne!(url, request.url, "核验 WebVPN 时不应访问直连");
            assert_eq!(request.method, core::testing::HttpMethod::Get);
            if self.0.join("status-offline").exists() {
                return Err(core::UbaaError::new(
                    core::ErrorCode::NetworkError,
                    core::ErrorKind::Network,
                    true,
                    "合成会话核验断网",
                ));
            }
        }
        Ok(())
    }

    fn plain_login(&self, request: HttpRequest, expired: bool) -> core::Result<HttpResponse> {
        if request.method == core::testing::HttpMethod::Get {
            return Ok(HttpResponse::new(200, request.url, br#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution-1"></form>"#.to_vec()));
        }
        File::options()
            .append(true)
            .create(true)
            .open(self.0.join("login-posts"))
            .unwrap()
            .write_all(b"1")
            .unwrap();
        if expired {
            return Err(core::UbaaError::new(
                core::ErrorCode::InvalidCredentials,
                core::ErrorKind::Authentication,
                false,
                "合成凭据已失效",
            ));
        }
        let mut response = HttpResponse::new(302, request.url, Vec::new());
        response
            .headers
            .insert("Location".into(), vec!["https://uc.buaa.edu.cn/".into()]);
        Ok(response)
    }
}

#[async_trait]
impl HttpTransport for Fixture {
    async fn execute(&self, request: HttpRequest) -> core::Result<HttpResponse> {
        let lock = File::open(self.0.join("coord/vault.lock")).unwrap();
        lock.try_lock_shared().unwrap();
        drop(lock);
        let url = from_webvpn_url(&request.url).unwrap_or_else(|_| request.url.clone());
        self.check_status_request(&request, &url)?;
        let expired = self.0.join("expired-sso").exists();
        if expired && url.contains("/api/uc/userinfo") {
            return Ok(HttpResponse::new(401, request.url, Vec::new()));
        }
        if (expired && url.starts_with("https://sso.buaa.edu.cn/login"))
            || (self.0.join("refresh-plain").exists() && url == "https://sso.buaa.edu.cn/login")
        {
            return self.plain_login(request, expired);
        }
        if let Some(response) = sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let path = url.split('?').next().unwrap();
        let (status, body) = if path.ends_with("/sscv/cas/login") {
            return Ok(HttpResponse::new(
                302,
                "https://bykc.buaa.edu.cn/cas-login?token=fixture-ticket",
                Vec::new(),
            ));
        } else if path.ends_with("/sscv/queryCourseById") {
            (200,br#"{"status":"0","data":{"id":42,"courseName":"fixture","courseStartDate":"2999-01-01 00:00:00","courseSelectStartDate":"2000-01-01 00:00:00","courseSelectEndDate":"2999-01-01 00:00:00","courseCurrentCount":1,"courseMaxCount":10,"selected":false}}"#.to_vec())
        } else if path.ends_with("/sscv/choseCourse") {
            File::options()
                .append(true)
                .create(true)
                .open(self.0.join("writes"))
                .unwrap()
                .write_all(b"1")
                .unwrap();
            if self.0.join("change-owner").exists() {
                tokio::task::yield_now().await;
                self.1.clone().unwrap().revoke().await.unwrap();
            }
            (503, Vec::new())
        } else if url.ends_with("/login")
            && self
                .0
                .join(if url == request.url {
                    "direct-offline"
                } else {
                    "vpn-offline"
                })
                .exists()
        {
            return Err(core::UbaaError::new(
                core::ErrorCode::NetworkError,
                core::ErrorKind::Network,
                true,
                "合成路线不可用",
            ));
        } else if url.ends_with("/login") && self.0.join("reject-password").exists() {
            return Err(core::UbaaError::new(
                core::ErrorCode::InvalidCredentials,
                core::ErrorKind::Authentication,
                false,
                "合成凭据已失效",
            ));
        } else if path.ends_with("/captcha") {
            (
                200,
                include_bytes!("../../../../fixtures/auth/captcha_synthetic.png").to_vec(),
            )
        } else if url.ends_with("/login")
            && (self.0.join("captcha").exists()
                || (url != request.url && self.0.join("vpn-captcha").exists()))
        {
            if request.method == core::testing::HttpMethod::Get {
                (200,br#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution-1"></form><script>config.captcha = { type: 'image', id: 'synthetic-captcha-1' }</script>"#.to_vec())
            } else {
                (200, b"synthetic-authenticated".to_vec())
            }
        } else if url.ends_with("/login") && url.contains("sso.buaa.edu.cn") {
            (302, Vec::new())
        } else if url.contains("/serviceValidate?") || url.contains("/api/uc/userinfo") {
            let user = if self.0.join("owner-b").exists() {
                "fixture-b"
            } else {
                "fixture-a"
            };
            (200, serde_json::to_vec(&serde_json::json!({"code":0,"data":{"schoolid":user,"username":user,"name":"fixture"}})).unwrap())
        } else if url.contains("/api/login")
            || url.contains("/wengine-vpn/cookie")
            || url.ends_with("/logout")
        {
            (200, Vec::new())
        } else {
            panic!("未登记的合成请求")
        };
        Ok(sso_fixture_response(status, request.url, body))
    }
}

#[tokio::test]
async fn 登录后跨命令读写日程并在登出后撤销旧守卫() {
    let app = Sandbox::new();
    app.login("a").await;
    assert_eq!(app.slots("a"), (true, true));
    let old = app.session("a").await;
    assert_eq!(app.run("a", &["auth", "status"], b"").await.0, 0);
    assert_eq!(app.run("a", &["user", "show"], b"").await.0, 0);
    fs::create_dir(app.root.join("b")).unwrap();
    let (code, created) = app
        .run("b", &["agenda", "create", "--input", "-"], DRAFT)
        .await;
    assert_eq!(code, 0);
    let show = [
        "agenda",
        "show",
        "--id",
        created["data"]["id"].as_str().unwrap(),
    ];
    assert_eq!(app.run("b", &show, b"").await.0, 0);
    assert_eq!(app.run("a", &["auth", "logout"], b"").await.0, 0);
    assert!(matches!(
        old.transaction(|_, _| Ok(())).await,
        Err(Error::Conflict)
    ));
    assert_eq!(app.slots("a"), (false, false));
    let (code, closed) = app.run("b", &show, b"").await;
    assert_eq!(code, 3);
    assert!(!closed.to_string().contains("fixture-event"));
    app.login("b").await;
    assert_eq!(app.run("b", &show, b"").await.0, 0);
}
#[tokio::test]
async fn 撤销后禁止命令访问保留的离线日程() {
    let app = Sandbox::new();
    app.login("a").await;
    let mut index = app.index();
    index["canRestore"] = false.into();
    index["revision"] = 2.into();

    app.vault
        .coordinate(|tx| tx.write(INDEX, &index.to_string()))
        .unwrap();
    assert_eq!(app.run("a", &["agenda", "unsynced"], b"").await.0, 3);
    assert_eq!(app.run("a", &["user", "show"], b"").await.0, 3);
}
async fn logout_damaged(missing_key: bool) {
    let app = Sandbox::new();
    let _ = saved_context(&app).await;
    let index = app.index();
    let id = index["owner"]["dataId"].as_str().unwrap();
    let store = app.session("a").await.user_db().await.unwrap();
    if missing_key {
        app.vault
            .coordinate(|tx| tx.delete(&format!("cache-key.{id}")))
            .unwrap();
    } else {
        fs::write(
            app.root.join(format!("a/accounts/{id}/cache.sqlite")),
            b"broken",
        )
        .unwrap();
    }
    let file = app.session_file("a");
    assert!(file.is_file());
    let (code, _) = app.run("a", &["auth", "logout"], b"").await;
    assert_ne!(code, 0);
    assert!(!app.session("a").await.can_restore());
    assert!(!file.exists());
    assert!(
        app.vault
            .coordinate(|tx| tx.read(CREDENTIAL))
            .unwrap()
            .is_none()
    );
    if !missing_key {
        assert_eq!(store.device_id(), Err(core::CacheError::Inactive));
    }
}
#[tokio::test]
async fn 缺密钥仍注销双槽() {
    logout_damaged(true).await;
}
#[tokio::test]
async fn 坏缓存仍注销双槽() {
    logout_damaged(false).await;
}

#[tokio::test]
async fn 会话文件暂不可删除时先撤销授权再于重开时完成清理() {
    let app = Sandbox::new();
    let _ = saved_context(&app).await;
    let stale = app.session("a").await;
    let path = app.session_file("a");
    let backup = path.with_extension("fixture");
    fs::rename(&path, &backup).unwrap();
    // 用同名目录稳定模拟无法删除的会话路径，不依赖平台对文件占用的处理。
    fs::create_dir(&path).unwrap();
    assert!(app.session("a").await.revoke().await.is_err());
    assert_eq!(app.index()["canRestore"], false);
    assert!(
        app.vault
            .coordinate(|tx| tx.read(CREDENTIAL))
            .unwrap()
            .is_none()
    );
    assert!(stale.saved_login().await.is_err());
    fs::remove_dir(&path).unwrap();
    fs::rename(backup, &path).unwrap();
    let reopened = app.session("a").await;
    assert!(!reopened.can_restore());
    assert!(!path.exists());
    assert!(matches!(stale.saved_login().await, Err(Error::Conflict)));
    app.login("a").await;
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_none()
    );
}
async fn write_once(change: bool) {
    let app = Sandbox::new();
    app.login("a").await;
    if change {
        File::create(app.root.join("change-owner")).unwrap();
    }
    let (code, value) = app.run("a", WRITE, b"").await;
    assert_eq!(
        fs::metadata(app.root.join("writes")).map_or(0, |m| m.len()),
        1,
        "错误类别：{}",
        value["error"]["code"]
    );
    assert_eq!(code, 5);
    assert_eq!(value["error"]["code"], "outcome_unknown");
    assert_eq!(value["error"]["retryable"], false);
    if change {
        assert!(
            value["error"]["message"]
                .as_str()
                .unwrap()
                .contains("只读核对")
        );
    }
}
#[tokio::test]
async fn 写入结果未知只发送一次() {
    write_once(false).await;
}
#[tokio::test]
async fn 写后切号仅提示只读核对() {
    write_once(true).await;
}

#[tokio::test]
async fn 显式退出后不能用其他资料目录的双槽恢复状态() {
    let app = Sandbox::new();
    app.login("b").await;
    let mut stale = app.session("b").await;
    app.login("a").await;
    assert!(matches!(stale.revoke().await, Err(Error::Conflict)));
    assert_eq!(app.run("a", &["auth", "logout"], b"").await.0, 0);
    assert_eq!(app.slots("b"), (true, true));
    let (code, status) = app.run("b", &["auth", "status"], b"").await;
    assert_eq!(code, 0);
    assert_eq!(status["data"], serde_json::json!({"logged_in":false}));
    assert_eq!(app.run("b", &["user", "show"], b"").await.0, 3);
}

#[tokio::test]
async fn 未登记账号登出只发布受限撤销版本() {
    let app = Sandbox::new();
    assert_eq!(app.run("a", &["auth", "logout"], b"").await.0, 0);
    let session = app.session("a").await;
    assert!(!session.can_restore());
    assert!(session.username().is_none());
    assert!(!session.guard().unwrap().retains_session());
}

#[tokio::test]
async fn 本机日程区分库锁忙和不支持的版本() {
    let app = Sandbox::new();
    app.login("a").await;
    let args = [
        "agenda",
        "list",
        "--from",
        "2026-12-01",
        "--to",
        "2026-12-02",
    ];
    assert_eq!(app.run("a", &args, b"").await.0, 0);
    let index = app.index();
    let id = index["owner"]["dataId"].as_str().unwrap();
    let db_path = app.root.join(format!("a/accounts/{id}/user.sqlite"));
    {
        let db = rusqlite::Connection::open(&db_path).unwrap();
        db.execute_batch("PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE;")
            .unwrap();
        let (code, value) = app.run("a", &args, b"").await;
        assert_eq!(code, 7);
        assert_eq!(value["error"]["code"], "cache_busy");
        assert_eq!(value["op"], "agenda.list");
        db.execute_batch("ROLLBACK;").unwrap();
    }
    {
        let db = rusqlite::Connection::open(&db_path).unwrap();
        db.execute_batch("PRAGMA user_version=99;").unwrap();
    }
    let (code, value) = app.run("a", &args, b"").await;
    assert_eq!(code, 7);
    assert_eq!(value["error"]["code"], "cache_unsupported_version");
    assert_eq!(value["op"], "agenda.list");
}

#[tokio::test]
async fn 同步未通过路线身份核验时拒绝上传并保留本机待办() {
    let app = Sandbox::new();
    app.login("a").await;
    fs::create_dir(app.root.join("b")).unwrap();
    let create = ["agenda", "create", "--input", "-"];
    assert_eq!(app.run("b", &create, DRAFT).await.0, 0);
    for action in ["pull", "push"] {
        let (exit, envelope) = app.run("b", &["agenda", "sync", action], b"").await;
        assert_eq!(exit, 3);
        assert_eq!(
            envelope["schemaVersion"],
            crate::command::CLI_JSON_SCHEMA_VERSION
        );
        assert_eq!(envelope["op"], format!("agenda.sync.{action}"));
        assert!(envelope["data"].is_null());
        assert_eq!(envelope["error"]["code"], "auth_required");
    }
    let agenda = app.session("b").await.agenda().unwrap();
    assert_eq!(agenda.unsynced_count().unwrap(), 1);
    assert!(!agenda.sync_enabled().unwrap());
}

#[tokio::test]
async fn 邮箱凭据只随当前账号恢复且解绑和普通退出均擦除() {
    let app = Sandbox::new();
    app.login("a").await;
    let index = app.index();
    let key = format!(
        "mail-credential.{}",
        index["owner"]["dataId"].as_str().unwrap()
    );
    let seed = || {
        app.vault
            .coordinate(|tx| {
                tx.write(
                    &key,
                    r#"{"email":"fixture@buaa.edu.cn","password":"synthetic-only"}"#,
                )
            })
            .unwrap();
    };
    let set = ["mail", "auth", "set", "--email", "fixture@buaa.edu.cn"];
    assert_ne!(app.run("a", &set, b"synthetic-only\n").await.0, 0);
    seed();
    let (code, value) = app.run("a", &["mail", "auth", "status"], b"").await;
    assert_eq!(code, 0);
    assert_eq!(value["op"], "mail.auth.status");
    assert_eq!(value["data"]["email"], "fixture@buaa.edu.cn");
    assert_eq!(value["data"]["bound"], true);
    assert!(value["data"].get("password").is_none());
    assert!(jsonschema::is_valid(
        &crate::command::cli_json_schema(),
        &value
    ));
    let (_, value) = app.run("a", &["mail", "auth", "clear"], b"").await;
    assert_eq!(value["data"]["bound"], false);
    assert!(app.vault.coordinate(|tx| tx.read(&key)).unwrap().is_none());
    seed();
    assert_eq!(app.run("a", &["auth", "logout"], b"").await.0, 0);
    assert!(app.vault.coordinate(|tx| tx.read(&key)).unwrap().is_none());
}

#[tokio::test]
async fn 操作引擎跨登录和外部撤销重新绑定账号() {
    use crate::ops::{OperationContext, dispatch_json};
    use serde_json::json;
    let app = Sandbox::new();
    let sandbox_root = app.root.to_path_buf();
    let ctx = Arc::new(OperationContext::with_factory(
        app.session("a").await,
        move |options| open_client(&sandbox_root, options, None),
    ));
    let run = |id: &'static str, input| Box::pin(dispatch_json(ctx.clone(), id, input));
    assert_eq!(
        run("auth.status", json!({})).await.unwrap().data,
        json!({"logged_in":false})
    );
    assert!(run("user.show", json!({})).await.unwrap_err().auth_required);
    let error = run("auth.login", json!({"password":"synthetic-only"}))
        .await
        .unwrap_err();
    assert_eq!(error.code, "invalid_params");
    assert!(!error.message.contains("synthetic-only"));
    for _ in 0..2 {
        let login = run(
            "auth.login",
            json!({"username":"fixture-a","password":"synthetic-only"}),
        )
        .await
        .unwrap();
        assert!(!login.data.to_string().contains("synthetic-only"));
        assert_eq!(
            run("auth.status", json!({})).await.unwrap().data["logged_in"],
            true
        );
        assert!(
            run("user.show", json!({}))
                .await
                .unwrap()
                .route_meta
                .is_some()
        );
        run("account.set_campus", json!({"campus":"hangzhou"}))
            .await
            .unwrap();
        assert_eq!(
            run("account.scope", json!({})).await.unwrap().data["campusPreference"],
            "hangzhou"
        );
        assert!(run("cache.usage", json!({})).await.is_ok());
        app.session("a").await.revoke().await.unwrap();
        assert!(run("user.show", json!({})).await.unwrap_err().auth_required);
    }
    app.login("a").await;
    run("auth.logout", json!({"clear_data":true}))
        .await
        .unwrap();
    assert!(app.session("a").await.username().is_none());
}

async fn saved_context(app: &Sandbox) -> crate::ops::OperationContext {
    let args = [
        "auth",
        "login",
        "--username-stdin",
        "--password-stdin",
        "--remember-password",
    ];
    assert_eq!(
        app.run("a", &args, b"fixture-a\nsynthetic-only\n").await.0,
        0
    );
    app.context().await
}

async fn mcp(
    ctx: &crate::ops::OperationContext,
    name: &str,
    args: Value,
) -> Result<Value, crate::ops::OpError> {
    let spec = crate::ops::find_by_mcp_name(name).unwrap();
    let data = ctx.dispatch(spec, args).await?.data;
    assert!(!data.to_string().contains("synthetic-only"));
    Ok(data)
}

#[tokio::test]
async fn 本机记住允许同配置恢复且取消记住与退出都会清除() {
    let app = Sandbox::new();
    let ctx = saved_context(&app).await;
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_some()
    );
    assert_eq!(
        app.run("a", &["auth", "login", "--use-saved"], b"").await.0,
        0
    );
    assert_eq!(
        app.run(
            "a",
            &["auth", "login", "--use-saved", "--username", "fixture-b"],
            b""
        )
        .await
        .0,
        2
    );
    assert_eq!(
        app.run(
            "a",
            &["auth", "login", "--use-saved", "--remember-password=false"],
            b""
        )
        .await
        .0,
        0
    );
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_none()
    );
    assert!(
        app.vault
            .coordinate(|tx| tx.read(CREDENTIAL))
            .unwrap()
            .is_none()
    );
    let _ = saved_context(&app).await;
    mcp(&ctx, "ubaa_auth_logout", serde_json::json!({}))
        .await
        .unwrap();
    assert!(
        app.vault
            .coordinate(|tx| tx.read(CREDENTIAL))
            .unwrap()
            .is_none()
    );
    assert!(app.index().get("captchaInChat").is_none());
}

#[tokio::test]
async fn 常驻服务复用已登录会话并仅在授权有效时恢复失效的双槽() {
    use serde_json::json;
    let app = Sandbox::new();
    let ctx = saved_context(&app).await;
    let previous = app.index();
    let login = || mcp(&ctx, "ubaa_auth_login", json!({}));
    assert_ne!(login().await.unwrap()["readiness"], "none_ready");
    assert_eq!(app.index(), previous);
    let store = app.store("a");
    let revision = store.versioned_routes().unwrap().revision;
    store.replace_routes(revision, None).unwrap();
    assert_eq!(app.slots("a"), (false, false));
    let restored = login().await.unwrap();
    assert_eq!(restored["readiness"], "all_ready");
    assert_eq!(app.slots("a"), (true, true));
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_some()
    );
    assert_eq!(app.run("a", &["auth", "logout"], b"").await.0, 0);
    assert!(login().await.unwrap_err().auth_required);
    assert_eq!(app.slots("a"), (false, false));
}

#[tokio::test]
async fn 只核验指定路线且就绪时不需要保存密码也不登录() {
    use serde_json::json;
    let app = Sandbox::new();
    app.login("a").await;
    let ctx = app.context().await;
    assert!(
        ctx.session()
            .await
            .unwrap()
            .saved_login()
            .await
            .unwrap()
            .is_none()
    );
    File::create(app.root.join("only-vpn-status")).unwrap();
    let check = || {
        mcp(
            &ctx,
            "ubaa_auth_login",
            json!({"for_operation":"ubaa_finance_incomes"}),
        )
    };
    let status = check().await.unwrap();
    assert_eq!(status["readiness"], "partial");
    assert_eq!(status["routes"][1]["state"], "ready");
    File::create(app.root.join("status-offline")).unwrap();
    assert_eq!(check().await.unwrap_err().code, "network_error");
    assert_eq!(app.slots("a"), (true, true));
    assert!(!app.root.join("writes").exists());
}

#[tokio::test]
async fn 旧版仅记住密码记录不能直接授权恢复() {
    use serde_json::json;
    let app = Sandbox::new();
    File::create(app.root.join("vpn-captcha")).unwrap();
    let ctx = saved_context(&app).await;
    assert_eq!(app.slots("a"), (true, false));
    for flag in [Some(false), None] {
        let mut old = json!({"username":"fixture-a","password":"synthetic-only"});
        if let Some(v) = flag {
            old["autoLogin"] = json!(v);
        }
        let mut index = app.index();
        index["captchaInChat"] = json!(true);
        app.vault
            .coordinate(|tx| {
                tx.write(CREDENTIAL, &old.to_string())?;
                tx.write(INDEX, &index.to_string())
            })
            .unwrap();
        assert!(
            app.session("a")
                .await
                .saved_login()
                .await
                .unwrap()
                .is_none()
        );
        assert_eq!(
            app.run("a", &["auth", "login", "--use-saved"], b"").await.0,
            3
        );
        let err = mcp(
            &ctx,
            "ubaa_auth_login",
            json!({"for_operation":"ubaa_finance_incomes"}),
        )
        .await
        .unwrap_err();
        assert!(
            err.auth_required
                && err
                    .message
                    .contains("auth login --for-operation finance.incomes")
        );
        assert!(
            mcp(&ctx, "ubaa_auth_reauth_ibuaa", json!({}))
                .await
                .unwrap_err()
                .auth_required
        );
        assert_eq!(app.index(), index);
    }
    app.login("a").await;
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_none()
    );
    assert!(app.index().get("captchaInChat").is_none());
    let _ = saved_context(&app).await;
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_some()
    );
}

#[tokio::test]
async fn 前一路网络失败不能掩盖另一路明确拒绝且不能误删不同密码() {
    for network in ["direct-offline", "vpn-offline"] {
        let app = Sandbox::new();
        let _ = saved_context(&app).await;
        File::create(app.root.join(network)).unwrap();
        File::create(app.root.join("reject-password")).unwrap();
        let (code, _) = app.run("a", LOGIN, b"fixture-a\nother-input\n").await;
        assert_ne!(code, 0);
        assert!(
            app.session("a")
                .await
                .saved_login()
                .await
                .unwrap()
                .is_some()
        );
        let (code, result) = app.run("a", &["auth", "login", "--use-saved"], b"").await;
        assert_ne!(code, 0);
        assert_eq!(result["error"]["code"], "invalid_credentials");
        let current = app.session("a").await;
        assert!(current.can_restore());
        assert!(current.saved_login().await.unwrap().is_none());
    }
}

#[tokio::test]
async fn 日程库锁定时本机激活失败不能留下可用凭据() {
    let app = Sandbox::new();
    app.login("a").await;
    let list = [
        "agenda",
        "list",
        "--from",
        "2026-12-01",
        "--to",
        "2026-12-02",
    ];
    assert_eq!(app.run("a", &list, b"").await.0, 0);
    let index = app.index();
    let id = index["owner"]["dataId"].as_str().unwrap();
    let db =
        rusqlite::Connection::open(app.root.join(format!("a/accounts/{id}/user.sqlite"))).unwrap();
    db.execute_batch("PRAGMA locking_mode=EXCLUSIVE; BEGIN EXCLUSIVE;")
        .unwrap();
    let mut args = LOGIN.to_vec();
    args.push("--remember-password");
    let (code, result) = app.run("a", &args, b"fixture-a\nsynthetic-only\n").await;
    assert_ne!(code, 0);
    assert_eq!(result["error"]["code"], "cache_busy");
    db.execute_batch("ROLLBACK;").unwrap();
    drop(db);
    assert!(!app.session_file("a").exists());
    assert!(!app.session("a").await.can_restore());
    assert!(
        app.vault
            .coordinate(|tx| tx.read(CREDENTIAL))
            .unwrap()
            .is_none()
    );
    assert_eq!(
        app.run("a", &["auth", "login", "--use-saved"], b"").await.0,
        3
    );
    app.login("a").await;
}

#[tokio::test]
async fn 切换账号需显式允许且不继承授权() {
    let app = Sandbox::new();
    let _ = saved_context(&app).await;
    let old = app.index();
    let old_session = app.session("a").await;
    let old_path = app.session_file("a");
    File::create(app.root.join("owner-b")).unwrap();
    let input = b"fixture-b\nsynthetic-only\n";
    assert_ne!(app.run("a", LOGIN, input).await.0, 0);
    assert_eq!(app.index(), old);
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_some()
    );
    let mut switch = LOGIN.to_vec();
    switch.push("--clear-previous");
    assert_eq!(app.run("a", &switch, input).await.0, 0);
    let now = app.session("a").await;
    assert_eq!(now.username(), Some("fixture-b"));
    assert!(now.saved_login().await.unwrap().is_none());
    assert_ne!(old_path, app.session_file("a"));
    assert!(!old_path.exists());
    assert!(matches!(
        old_session.saved_login().await,
        Err(Error::Conflict)
    ));
}

#[tokio::test]
async fn 同号重新登录后旧代次不得读取或删除新授权() {
    let app = Sandbox::new();
    let _ = saved_context(&app).await;
    let stale = app.session("a").await;
    let _ = saved_context(&app).await;
    assert!(matches!(stale.saved_login().await, Err(Error::Conflict)));
    assert!(matches!(
        stale
            .clear_rejected_password("fixture-a", &core::SecretValue::new("synthetic-only"))
            .await,
        Err(Error::Conflict)
    ));
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_some()
    );
}

#[tokio::test]
async fn 校外直连成功即可登记且常驻服务能读取另一进程补验后的会话() {
    use crate::session::Binding;
    use serde_json::json;
    let app = Sandbox::new();
    File::create(app.root.join("vpn-captcha")).unwrap();
    let ctx = saved_context(&app).await;
    assert_eq!(app.slots("a"), (true, false));
    let before = ctx.bind_online(Binding::Read).await.unwrap();
    let previous = app.index();
    let err = mcp(
        &ctx,
        "ubaa_auth_login",
        json!({"for_operation":"ubaa_finance_incomes"}),
    )
    .await
    .unwrap_err();
    assert!(
        err.auth_required
            && err
                .message
                .contains("auth login --for-operation finance.incomes")
    );
    assert!(!err.message.contains("synthetic"));
    assert_eq!(app.slots("a"), (true, false));
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_some()
    );
    fs::remove_file(app.root.join("vpn-captcha")).unwrap();
    let args = [
        "auth",
        "login",
        "--use-saved",
        "--for-operation",
        "finance.incomes",
    ];
    let (code, result) = app.run("a", &args, b"").await;
    assert_eq!(code, 0, "{result}");
    assert_eq!(app.slots("a"), (true, true));
    assert_eq!(app.index(), previous);
    assert!(mcp(&ctx, "ubaa_user_show", json!({})).await.is_ok());
    let after = ctx.bind_online(Binding::Read).await.unwrap();
    assert!(!Arc::ptr_eq(&before.client, &after.client));
    assert!(Arc::ptr_eq(
        &after.client,
        &ctx.bind_online(Binding::Read).await.unwrap().client
    ));
    assert_eq!(
        mcp(
            &ctx,
            "ubaa_auth_login",
            json!({"for_operation":"bykc.select"})
        )
        .await
        .unwrap_err()
        .code,
        "invalid_params"
    );
    assert!(!app.root.join("writes").exists());
}

#[tokio::test]
async fn 冷启动同号原地补验成功或中止都保留固定校区() {
    use serde_json::json;
    let app = Sandbox::new();
    File::create(app.root.join("vpn-captcha")).unwrap();
    let first = saved_context(&app).await;
    mcp(
        &first,
        "ubaa_account_set_campus",
        json!({"campus":"hangzhou"}),
    )
    .await
    .unwrap();
    let previous = app.index();
    for success in [false, true] {
        if success {
            fs::remove_file(app.root.join("vpn-captcha")).unwrap();
        }
        let fresh = app.context().await;
        let result = mcp(
            &fresh,
            "ubaa_auth_login",
            json!({"for_operation":"ubaa_finance_incomes"}),
        )
        .await;
        assert_eq!(result.is_ok(), success);
        assert_eq!(
            mcp(&fresh, "ubaa_account_scope", json!({})).await.unwrap()["campusPreference"],
            "hangzhou"
        );
        assert_eq!(app.index(), previous);
        assert_eq!(app.slots("a"), (true, success));
    }
}

#[tokio::test]
async fn 校内只准备直连且配置之间不复用授权() {
    let app = Sandbox::new();
    File::create(app.root.join("campus")).unwrap();
    let _ = saved_context(&app).await;
    assert_eq!(app.slots("a"), (true, false));
    let separate = Sandbox::new();
    let isolated = separate.session("a").await;
    assert!(!isolated.can_restore());
    assert!(isolated.saved_login().await.unwrap().is_none());
    separate.login("a").await;
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_some()
    );
}

#[tokio::test]
async fn 同号不同配置的加密会话不能互换或触发密码重登() {
    let app = Sandbox::new();
    let ctx = saved_context(&app).await;
    let other = Sandbox::new();
    other.login("a").await;
    let _ = ctx
        .bind_online(crate::session::Binding::Read)
        .await
        .unwrap();
    let index = app.index();
    let path = app.session_file("a");
    let foreign = fs::read(other.session_file("a")).unwrap();
    fs::write(&path, &foreign).unwrap();
    let result = mcp(&ctx, "ubaa_auth_login", serde_json::json!({})).await;
    assert!(result.is_err());
    assert_eq!(app.index(), index);
    assert!(fs::read(&path).unwrap() == foreign);
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_some()
    );
}

#[tokio::test]
async fn 旧邮箱凭据可读且别名增删跨客户端保留() {
    use crate::session::Binding;
    let app = Sandbox::new();
    app.login("a").await;
    let key = format!(
        "mail-credential.{}",
        app.index()["owner"]["dataId"].as_str().unwrap()
    );
    app.vault
        .coordinate(|tx| {
            tx.write(
                &key,
                r#"{"email":"fixture@buaa.edu.cn","password":"synthetic-only"}"#,
            )
        })
        .unwrap();
    let session = app.session("a").await;
    let sandbox_root = app.root.to_path_buf();
    let restore = || async {
        let client =
            open_client(&sandbox_root, session.online_options().await.unwrap(), None).unwrap();
        session.bind_online(&client, Binding::Read).await.unwrap();
        client
    };
    let ctx_root = app.root.to_path_buf();
    let ctx = crate::ops::OperationContext::with_factory(session.clone(), move |options| {
        open_client(&ctx_root, options, None)
    });
    let mut status = ctx
        .bind_online(Binding::Read)
        .await
        .unwrap()
        .client
        .mail_binding_status();
    assert!(status.bound && status.aliases.is_empty());
    let alias = "fixture-alias@buaa.edu.cn".to_owned();
    status.aliases.push(alias.clone());
    session.save_mail_aliases(&status).await.unwrap();
    let client = restore().await;
    let status = client.mail_binding_status();
    assert_eq!(status.aliases, std::slice::from_ref(&alias));
    let removed = client
        .remove_mail_alias(status.binding_epoch, alias)
        .unwrap();
    session.save_mail_aliases(&removed).await.unwrap();
    assert_eq!(
        restore().await.mail_binding_status().aliases,
        Vec::<String>::new()
    );
    let store = session.user_db().await.unwrap();
    assert_eq!(
        store.mail_binding_epoch().unwrap().cast_signed(),
        status.binding_epoch
    );
    let cleared = app.session("a").await.clear_mail(&client).await.unwrap();
    assert_eq!(cleared.binding_epoch, status.binding_epoch + 1);
    assert_eq!(
        store.mail_binding_epoch().unwrap().cast_signed(),
        cleared.binding_epoch
    );
    assert!(
        !ctx.bind_online(Binding::Read)
            .await
            .unwrap()
            .client
            .mail_binding_status()
            .bound
    );
}

#[tokio::test]
async fn 校区偏好跨上下文保留且退出后清除() {
    use crate::ops::{OperationContext, dispatch_json};
    use serde_json::json;
    let app = Sandbox::new();
    app.login("a").await;
    let fresh = || async {
        let sandbox_root = app.root.to_path_buf();
        Arc::new(OperationContext::with_factory(
            app.session("a").await,
            move |options| open_client(&sandbox_root, options, None),
        ))
    };
    dispatch_json(
        fresh().await,
        "account.set_campus",
        json!({"campus":"hangzhou"}),
    )
    .await
    .unwrap();
    let scope = dispatch_json(fresh().await, "account.scope", json!({}))
        .await
        .unwrap();
    assert_eq!(scope.data["campusPreference"], "hangzhou");
    app.session("a").await.revoke().await.unwrap();
    assert!(app.index()["campusPreference"].is_null());
}

#[tokio::test]
async fn 读取预检和写入沿用同一客户端且写入未知不重试() {
    use crate::{ops::OperationContext, session::Binding};
    let app = Sandbox::new();
    app.login("a").await;
    let sandbox_root = app.root.to_path_buf();
    let ctx = OperationContext::with_factory(app.session("a").await, move |options| {
        open_client(&sandbox_root, options, None)
    });
    let read = ctx.bind_online(Binding::Read).await.unwrap();
    let mut count = 0;
    let error = ctx
        .run_routed_write::<(), _>(|client| {
            assert!(Arc::ptr_eq(&read.client, &client));
            count += 1;
            async {
                Err(core::RoutedError {
                    resolution: None,
                    error: core::UbaaError::outcome_unknown("合成写入结果未知"),
                })
            }
        })
        .await
        .unwrap_err();
    assert!(error.outcome_unknown && !error.retryable);
    assert_eq!(count, 1);
    let error = ctx
        .run_mail_write::<(), _>(|_, _| async { panic!("未绑定邮箱不能发送") })
        .await
        .unwrap_err();
    assert!(error.auth_required && !error.retryable);
    app.session("a").await.revoke().await.unwrap();
    assert!(ctx.bind_online(Binding::Read).await.is_err());
    assert!(read.session.guard().unwrap().check().is_err());
}

#[tokio::test]
async fn 自动恢复被明确拒绝后不再提供旧密码() {
    let app = Sandbox::new();
    File::create(app.root.join("campus")).unwrap();
    let ctx = saved_context(&app).await;
    File::create(app.root.join("expired-sso")).unwrap();
    let _ = mcp(&ctx, "ubaa_user_show", serde_json::json!({}))
        .await
        .unwrap_err();
    assert_eq!(fs::read(app.root.join("login-posts")).unwrap(), b"1");
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .is_none()
    );
    let (code, _) = app.run("a", &["auth", "login", "--use-saved"], b"").await;
    assert_eq!(code, 3);
    assert_eq!(fs::read(app.root.join("login-posts")).unwrap(), b"1");
}

#[tokio::test]
async fn 刷新变回普通登录页时必须等用户确认才提交() {
    use std::io::{BufReader, Read};
    struct Input(PathBuf, Cursor<&'static [u8]>);
    impl Read for Input {
        fn read(&mut self, buffer: &mut [u8]) -> std::io::Result<usize> {
            // 仅在终端已看到验证码、开始读答案时变更模拟登录页，不依赖静默尝试次数。
            File::create(&self.0)?;
            self.1.read(buffer)
        }
    }
    for (answer, submit) in [
        (b":refresh\nn\n".as_slice(), false),
        (b":refresh\ny\n".as_slice(), true),
    ] {
        let app = Sandbox::new();
        File::create(app.root.join("campus")).unwrap();
        let ctx = saved_context(&app).await;
        File::create(app.root.join("captcha")).unwrap();
        let log = Capture::default();
        let input = Input(app.root.join("refresh-plain"), Cursor::new(answer));
        let mut streams = Streams::new(BufReader::new(input), Capture::default(), log.clone());
        streams.interactive = true;
        let words = ["ubaa-cli", "--json", "auth", "login", "--use-saved"]
            .into_iter()
            .map(Into::into)
            .collect();
        let code = run_with(words, CommandControl::default(), streams, |_| async {
            Ok(ctx)
        })
        .await;
        let prompts = String::from_utf8(log.0.lock().unwrap().clone()).unwrap();
        assert!(prompts.contains("继续提交登录"));
        assert_eq!(code == 0, submit);
        let posts = app.root.join("login-posts");
        if submit {
            assert_eq!(fs::read(posts).unwrap(), b"1");
        } else {
            assert!(!posts.exists());
        }
    }
}

#[tokio::test]
async fn 终端登录支持刷新并在首条路线完成后登记() {
    let app = Sandbox::new();
    File::create(app.root.join("captcha")).unwrap();
    let sandbox_root = app.root.to_path_buf();
    let ctx = crate::ops::OperationContext::with_factory(app.session("a").await, move |options| {
        open_client(&sandbox_root, options, None)
    });
    let log = Capture::default();
    let out = Capture::default();
    let mut streams = Streams::new(
        Cursor::new(b"fixture-a\nsynthetic-only\n:refresh\nsynthetic-answer-7\n"),
        out.clone(),
        log.clone(),
    );
    streams.interactive = true;
    let words = ["ubaa-cli", "--json"]
        .into_iter()
        .chain(LOGIN.iter().copied())
        .map(Into::into)
        .collect();
    let code = run_with(words, CommandControl::default(), streams, |_| async {
        Ok(ctx)
    })
    .await;
    assert_eq!(code, 0);
    let result: Value = serde_json::from_slice(&out.0.lock().unwrap()).unwrap();
    assert_eq!(result["op"], "auth.login");
    assert!(!result.to_string().contains("synthetic-"));
    assert!(app.session("a").await.can_restore());
    let text = String::from_utf8(log.0.lock().unwrap().clone()).unwrap();
    assert_eq!(text.matches("输入 Direct 验证码").count(), 2);
    assert!(!text.contains("synthetic-"));
    for path in text
        .lines()
        .filter_map(|line| line.split("请打开本机图片 ").nth(1))
    {
        assert!(!Path::new(path).exists());
    }
}

#[tokio::test]
async fn 保留数据登出停用同步库且同号重登沿用原库() {
    let app = Sandbox::new();
    app.login("a").await;
    let session = app.session("a").await;
    let sync = session.user_db().await.unwrap();
    sync.set_master_enabled(true).unwrap();
    let id = sync.device_id().unwrap();
    assert_eq!(app.run("a", &["auth", "logout"], b"").await.0, 0);
    assert!(matches!(
        sync.master_enabled(),
        Err(core::CacheError::Inactive)
    ));
    assert_eq!(app.run("a", &["sync", "status"], b"").await.0, 3);
    app.login("a").await;
    let restored = app.session("a").await.user_db().await.unwrap();
    assert_eq!(restored.device_id().unwrap(), id);
    assert!(restored.master_enabled().unwrap());
}

#[tokio::test]
async fn 外部推进会话修订号后共享上下文驱逐冲突客户端并恢复() {
    use crate::{
        ops::{OperationContext, dispatch_json},
        session::Binding,
    };
    use serde_json::json;
    use ubaa_core::facade::testing::{RouteSessionSnapshot, RouteSessions, StoredCookie};

    let app = Sandbox::new();
    app.login("a").await;
    let sandbox_root = app.root.to_path_buf();
    let ctx = Arc::new(OperationContext::with_factory(
        app.session("a").await,
        move |options| open_client(&sandbox_root, options, None),
    ));

    // 1. 先缓存一个已绑定的客户端。
    let first = ctx.bind_online(Binding::Read).await.unwrap();
    assert!(!first.client.is_session_conflicted());

    // 2. 模拟另一 CLI 进程推进 session.enc 修订号（不改动 Vault AccountState.revision）。
    let store = app.store("a");
    let mut cookie = StoredCookie::fixture("SESSION", "advanced-by-cli");
    cookie.domain = "sso.buaa.edu.cn".into();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: vec![cookie],
                authenticated_at: 10,
                last_activity: 20,
            }),
            None,
        ))
        .unwrap();

    // 3. 触发 first.client 检测到冲突，再验证 bind_online 驱逐已冲突客户端并重建。
    assert!(first.client.auth_status().await.is_err());
    assert!(first.client.is_session_conflicted());
    let second = ctx.bind_online(Binding::Read).await.unwrap();
    assert!(!Arc::ptr_eq(&first.client, &second.client));
    assert!(!second.client.is_session_conflicted());

    // 4. 再次外部推进 session.enc，验证 dispatch/refresh 主动驱逐旧客户端且无需先报错。
    let mut cookie2 = StoredCookie::fixture("SESSION", "advanced-twice");
    cookie2.domain = "sso.buaa.edu.cn".into();
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: vec![cookie2],
                authenticated_at: 11,
                last_activity: 21,
            }),
            None,
        ))
        .unwrap();
    let user = dispatch_json(ctx.clone(), "user.show", json!({}))
        .await
        .unwrap();
    assert!(user.route_meta.is_some());
    let third = ctx.bind_online(Binding::Read).await.unwrap();
    assert!(!Arc::ptr_eq(&second.client, &third.client));
    assert!(!third.client.is_session_conflicted());
}
