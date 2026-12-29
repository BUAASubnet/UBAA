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
    FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport, from_webvpn_url,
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
                Ok(crate::ops::OperationContext::with_factory(
                    session,
                    move |root| {
                        assert!(!local);
                        open_client(root, revoke.clone())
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
    fn slots(&self, dir: &str) -> (bool, bool) {
        let saved = FileSessionStore::new(self.root.join(dir))
            .unwrap()
            .load_dual()
            .unwrap();
        saved.map_or((false, false), |s| {
            (s.direct().is_some(), s.webvpn().is_some())
        })
    }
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
fn open_client(root: &Path, fence: Option<Session>) -> Result<UbaaClient, Error> {
    let transport = Fixture(root.parent().unwrap().to_owned(), fence);
    let store = FileSessionStore::new(root)?;
    let mut client =
        UbaaClient::with_routing(transport.clone(), transport.clone(), store, None, transport)?;
    core::testing::set_captcha_recognizer(&mut client, |_| None);
    Ok(client)
}
#[async_trait]
impl HttpTransport for Fixture {
    async fn execute(&self, request: HttpRequest) -> core::Result<HttpResponse> {
        let lock = File::open(self.0.join("coord/vault.lock")).unwrap();
        lock.try_lock_shared().unwrap();
        drop(lock);
        if let Some(response) = sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let url = from_webvpn_url(&request.url).unwrap_or_else(|_| request.url.clone());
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
    assert!(
        app.vault
            .coordinate(|tx| tx.read(CREDENTIAL))
            .unwrap()
            .is_none()
    );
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
    app.login("a").await;
    let index = app.index();
    let id = index["owner"]["dataId"].as_str().unwrap();
    if missing_key {
        app.vault
            .coordinate(|tx| tx.delete(&format!("cache-key.{id}")))
            .unwrap();
    } else {
        fs::write(
            app.root.join(format!("a/business-cache/{id}.sqlite")),
            b"broken",
        )
        .unwrap();
    }
    assert_eq!(app.slots("a"), (true, true));
    let (code, _) = app.run("a", &["auth", "logout"], b"").await;
    assert_ne!(code, 0);
    assert!(!app.session("a").await.can_restore());
    assert_eq!(app.slots("a"), (false, false));
}
#[tokio::test]
async fn 缺密钥仍注销双槽() {
    logout_damaged(true).await;
}
#[tokio::test]
async fn 坏缓存仍注销双槽() {
    logout_damaged(false).await;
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
    let db = rusqlite::Connection::open(app.root.join(format!("a/agenda/{id}.sqlite"))).unwrap();
    for (sql, expected) in [
        ("BEGIN EXCLUSIVE;", "cache_busy"),
        (
            "ROLLBACK; PRAGMA user_version=99;",
            "cache_unsupported_version",
        ),
    ] {
        db.execute_batch(sql).unwrap();
        let (code, value) = app.run("a", &args, b"").await;
        assert_eq!(code, 7);
        assert_eq!(value["error"]["code"], expected);
        assert_eq!(value["op"], "agenda.list");
    }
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
    let ctx = Arc::new(OperationContext::with_factory(
        app.session("a").await,
        |root| open_client(root, None),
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
        "--auto-login",
        "--captcha-in-chat",
    ];
    assert_eq!(
        app.run("a", &args, b"fixture-a\nsynthetic-only\n").await.0,
        0
    );
    crate::ops::OperationContext::with_factory(app.session("a").await, |root| {
        open_client(root, None)
    })
}

async fn mcp(
    ctx: &crate::ops::OperationContext,
    name: &str,
    args: Value,
) -> Result<Value, crate::ops::OpError> {
    use base64::{Engine, engine::general_purpose::STANDARD};
    let mut call = ctx.clone();
    let images = Arc::new(std::sync::OnceLock::new());
    call.captcha_images = Some(images.clone());
    let spec = crate::ops::find_by_mcp_name(name).unwrap();
    let data = call.dispatch(spec, args).await?.data;
    let mut count = 0;
    for r in data["routes"].as_array().into_iter().flatten() {
        if let Some(index) = r["image_index"].as_u64() {
            let png = &images.get().unwrap()[usize::try_from(index).unwrap()];
            assert!(!data.to_string().contains(png));
            let bytes = STANDARD.decode(png).unwrap();
            assert!(image::load_from_memory_with_format(&bytes, image::ImageFormat::Png).is_ok());
            count += 1;
        }
    }
    assert_eq!(images.get().map_or(0, Vec::len), count);
    assert!(!data.to_string().contains("synthetic-only"));
    Ok(data)
}

#[tokio::test]
async fn 记住密码不等于自动登录且退出清除授权() {
    let app = Sandbox::new();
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
    let (consent, password) = app.session("a").await.saved_login().await.unwrap();
    assert!(consent.remember && !consent.auto_login && !consent.captcha_in_chat);
    assert!(password.is_some());
    assert_eq!(
        app.run("a", &["auth", "login", "--use-saved"], b"").await.0,
        3
    );
    let ctx = saved_context(&app).await;
    let (consent, _) = app.session("a").await.saved_login().await.unwrap();
    assert!(consent.remember && consent.auto_login && consent.captcha_in_chat);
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
    let args = [
        "auth",
        "login",
        "--use-saved",
        "--remember-password=false",
        "--captcha-in-chat=false",
    ];
    assert_eq!(app.run("a", &args, b"").await.0, 0);
    let (consent, password) = app.session("a").await.saved_login().await.unwrap();
    assert!(!consent.remember && !consent.auto_login && !consent.captcha_in_chat);
    assert!(password.is_none());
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
    assert_eq!(app.index()["captchaInChat"], false);
}

#[tokio::test]
async fn 明确拒绝时仅移除实际使用的同号密码() {
    let app = Sandbox::new();
    let ctx = saved_context(&app).await;
    File::create(app.root.join("reject-password")).unwrap();
    let (code, _) = app.run("a", LOGIN, b"fixture-a\nother-input\n").await;
    assert_ne!(code, 0);
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .0
            .auto_login
    );
    let failed = mcp(&ctx, "ubaa_auth_login", serde_json::json!({}))
        .await
        .unwrap_err();
    assert_eq!(failed.code, "invalid_credentials");
    let current = app.session("a").await;
    let (consent, password) = current.saved_login().await.unwrap();
    assert!(current.can_restore() && consent.captcha_in_chat);
    assert!(!consent.remember && !consent.auto_login && password.is_none());
}

#[tokio::test]
async fn 切换账号需显式允许且不继承授权() {
    let app = Sandbox::new();
    let _ = saved_context(&app).await;
    let old = app.index();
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
            .0
            .auto_login
    );
    let mut switch = LOGIN.to_vec();
    switch.push("--clear-previous");
    assert_eq!(app.run("a", &switch, input).await.0, 0);
    let now = app.session("a").await;
    assert_eq!(now.username(), Some("fixture-b"));
    let (consent, password) = now.saved_login().await.unwrap();
    assert!(password.is_none());
    assert!(!consent.remember && !consent.auto_login && !consent.captcha_in_chat);
}

#[tokio::test]
async fn 过期图片不能提交但可以刷新() {
    use serde_json::json;
    let app = Sandbox::new();
    let _ = saved_context(&app).await;
    File::create(app.root.join("captcha")).unwrap();
    let ctx = crate::ops::OperationContext::with_factory(app.session("a").await, |root| {
        let client = open_client(root, None)?;
        let clock = root.parent().unwrap().join("expire");
        client.set_interactive_clock(Arc::new(move || {
            let now = std::time::Instant::now();
            if clock.exists() {
                now + std::time::Duration::from_mins(3)
            } else {
                now
            }
        }));
        Ok(client)
    });
    let state = mcp(&ctx, "ubaa_auth_login", json!({})).await.unwrap();
    File::create(app.root.join("expire")).unwrap();
    let args = json!({"session_id":state["session_id"],"answers":[{"route":"webvpn","revision":state["routes"][1]["revision"],"answer":"synthetic-answer-7"}]});
    assert!(
        mcp(&ctx, "ubaa_auth_interactive_submit", args)
            .await
            .unwrap_err()
            .stale
    );
    let next = mcp(
        &ctx,
        "ubaa_auth_interactive_refresh_captcha",
        json!({"session_id":state["session_id"],"route":"webvpn"}),
    )
    .await
    .unwrap();
    assert_ne!(
        next["routes"][1]["revision"],
        state["routes"][1]["revision"]
    );
    assert!(next["routes"][1]["image_index"].is_number());
}

#[tokio::test]
async fn 未完成验证在取消或其他进程撤销后失效() {
    use serde_json::json;
    let app = Sandbox::new();
    let ctx = saved_context(&app).await;
    File::create(app.root.join("captcha")).unwrap();
    let prepare = || mcp(&ctx, "ubaa_auth_interactive_prepare", json!({}));
    let first = prepare().await.unwrap();
    let cancel = json!({"session_id":first["session_id"]});
    mcp(&ctx, "ubaa_auth_interactive_cancel", cancel.clone())
        .await
        .unwrap();
    assert!(
        mcp(&ctx, "ubaa_auth_interactive_cancel", cancel)
            .await
            .unwrap_err()
            .stale
    );
    assert!(app.session("a").await.can_restore());
    let next = prepare().await.unwrap();
    app.session("a").await.revoke().await.unwrap();
    let input = json!({"session_id":next["session_id"],"route":"webvpn"});
    assert!(
        mcp(&ctx, "ubaa_auth_interactive_refresh_captcha", input)
            .await
            .unwrap_err()
            .stale
    );
}

#[tokio::test]
async fn 刷新仅替换目标路线图片并拒绝旧答案() {
    use serde_json::json;
    let app = Sandbox::new();
    let ctx = saved_context(&app).await;
    File::create(app.root.join("captcha")).unwrap();
    let prepared = mcp(&ctx, "ubaa_auth_login", json!({})).await.unwrap();
    assert_eq!(prepared["registered"], false);
    assert_eq!(prepared["routes"][1]["image_index"], 1);
    let args = json!({"session_id":prepared["session_id"],"route":"webvpn"});
    let refreshed = mcp(&ctx, "ubaa_auth_interactive_refresh_captcha", args.clone())
        .await
        .unwrap();
    assert_eq!(
        refreshed["routes"][0]["revision"],
        prepared["routes"][0]["revision"]
    );
    assert_eq!(refreshed["routes"][0]["image_index"], 0);
    let submit = |response: &Value| {
        mcp(
            &ctx,
            "ubaa_auth_interactive_submit",
            json!({
                "session_id":prepared["session_id"],"answers":[{"route":"webvpn","revision":response["routes"][1]["revision"],"answer":"synthetic-answer-7"}]
            }),
        )
    };
    assert!(submit(&prepared).await.unwrap_err().stale);
    let result = submit(&refreshed).await.unwrap();
    assert_eq!(result["readiness"], "partial");
    assert_eq!(result["registered"], true);
    assert_eq!(result["routes"][1]["state"], "ready");
    assert!(result["session_id"].is_null());
    assert!(submit(&refreshed).await.unwrap_err().stale);
}

#[tokio::test]
async fn 校外直连就绪时不向对话发送另一路验证码() {
    use serde_json::json;
    let app = Sandbox::new();
    let ctx = saved_context(&app).await;
    File::create(app.root.join("vpn-captcha")).unwrap();
    let result = mcp(&ctx, "ubaa_auth_login", json!({})).await.unwrap();
    assert_eq!(result["registered"], true);
    assert_eq!(result["routes"][0]["state"], "ready");
    assert_eq!(result["routes"][1]["state"], "not_ready");
    assert!(result["routes"][1]["image_index"].is_null());
    assert!(result["session_id"].is_null());
    assert_eq!(app.slots("a"), (true, false));
    assert!(mcp(&ctx, "ubaa_user_show", json!({})).await.is_ok());
    let previous = app.index();
    let pending = mcp(
        &ctx,
        "ubaa_auth_login",
        json!({"for_operation":"ubaa_finance_incomes"}),
    )
    .await
    .unwrap();
    assert_eq!(pending["required_route"], "webvpn");
    assert_eq!(pending["registered"], false);
    assert!(pending["routes"][0]["image_index"].is_null());
    assert_eq!(pending["routes"][1]["image_index"], 0);
    let answer = json!({"session_id":pending["session_id"], "answers":[{
        "route":"webvpn","revision":pending["routes"][1]["revision"],"answer":"synthetic-answer-7"
    }]});
    let done = mcp(&ctx, "ubaa_auth_interactive_submit", answer)
        .await
        .unwrap();
    assert_eq!(done["registered"], true);
    assert_eq!(app.slots("a"), (true, true));
    assert_eq!(previous, app.index());
    assert!(
        mcp(
            &ctx,
            "ubaa_auth_login",
            json!({"for_operation":"bykc.select"})
        )
        .await
        .is_err()
    );
    assert!(!app.root.join("writes").exists());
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
    let (grant, password) = isolated.saved_login().await.unwrap();
    assert!(password.is_none() && !grant.captcha_in_chat);
    separate.login("a").await;
    assert!(
        app.session("a")
            .await
            .saved_login()
            .await
            .unwrap()
            .0
            .auto_login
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
    let restore = || async {
        let client = open_client(session.root(), None).unwrap();
        session.bind_online(&client, Binding::Read).await.unwrap();
        client
    };
    let ctx =
        crate::ops::OperationContext::with_factory(session.clone(), |root| open_client(root, None));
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
    app.session("a").await.clear_mail(&client).await.unwrap();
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
        Arc::new(OperationContext::with_factory(
            app.session("a").await,
            |root| open_client(root, None),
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
    let ctx =
        OperationContext::with_factory(app.session("a").await, |root| open_client(root, None));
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
async fn 终端登录支持刷新并在首条路线完成后登记() {
    let app = Sandbox::new();
    File::create(app.root.join("captcha")).unwrap();
    let ctx = crate::ops::OperationContext::with_factory(app.session("a").await, |root| {
        open_client(root, None)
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
