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
const WRITE: &[&str] = &["bykc", "select", "--course-id", "42", "--confirm-write"];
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
            |request| async move {
                let path = request.plan.requirements().config_dir.unwrap();
                assert_eq!(path, root);
                let control = request.control.clone();
                let session =
                    Session::open(path, self.vault.clone(), move || control.check().is_ok()).await;
                let fence = session.as_ref().ok().and_then(Session::guard);
                let open = |root: &Path| {
                    assert!(!(args[0] == "agenda" && args[1] != "sync"));
                    open_client(root, fence)
                };
                let mut account = None;
                let result = crate::dispatch::execute(request, session, open, &mut account).await;
                assert_eq!(
                    account.is_some(),
                    args == LOGIN
                        || args.starts_with(&["agenda", "sync"])
                        || (args == WRITE && !self.root.join("change-owner").exists())
                );
                result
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
        assert_eq!(result["agendaRegistration"]["state"], "ready");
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
struct Fixture(PathBuf, Option<core::AccountFence>);
impl GatewayProbe for Fixture {
    fn probe(&self, _: std::time::Duration) -> core::NetworkState {
        panic!("不允许真实探测")
    }
}
fn open_client(root: &Path, fence: Option<core::AccountFence>) -> Result<UbaaClient, Error> {
    let transport = Fixture(root.parent().unwrap().to_owned(), fence);
    let store = FileSessionStore::new(root)?;
    Ok(UbaaClient::with_routing(
        transport.clone(),
        transport.clone(),
        store,
        Some(ubaa_core::facade::ConnectionMode::Direct),
        transport,
    )?)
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
                self.1.as_ref().unwrap().revoke();
            }
            (503, Vec::new())
        } else if url.ends_with("/login") && url.contains("sso.buaa.edu.cn") {
            (302, Vec::new())
        } else if url.contains("/serviceValidate?") || url.contains("/api/uc/userinfo") {
            (200,br#"{"code":0,"data":{"schoolid":"fixture-a","username":"fixture-a","name":"fixture"}}"#.to_vec())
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
        .run(
            "b",
            &["agenda", "create", "--input", "-", "--confirm-local-write"],
            DRAFT,
        )
        .await;
    assert_eq!(code, 0);
    let show = [
        "agenda",
        "show",
        "--id",
        created["data"]["item"]["id"].as_str().unwrap(),
    ];
    assert_eq!(app.run("b", &show, b"").await.0, 0);
    assert_eq!(app.run("a", &["auth", "logout"], b"").await.0, 0);
    assert!(matches!(old.mcp_grant().await, Err(Error::Conflict)));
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
    assert_eq!(app.run("b", &["auth", "status"], b"").await.0, 3);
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
        ("BEGIN EXCLUSIVE;", "agenda_busy"),
        (
            "ROLLBACK; PRAGMA user_version=99;",
            "agenda_unsupported_version",
        ),
    ] {
        db.execute_batch(sql).unwrap();
        let (code, value) = app.run("a", &args, b"").await;
        assert_eq!(code, 7);
        assert_eq!(value["error"]["code"], expected);
        assert_eq!(value["meta"]["accountState"], "active");
    }
}

#[tokio::test]
async fn 同步未通过路线身份核验时拒绝上传并保留本机待办() {
    let app = Sandbox::new();
    app.login("a").await;
    fs::create_dir(app.root.join("b")).unwrap();
    let create = ["agenda", "create", "--input", "-", "--confirm-local-write"];
    assert_eq!(app.run("b", &create, DRAFT).await.0, 0);
    for action in ["--pull", "--confirm-write"] {
        let (exit, envelope) = app.run("b", &["agenda", "sync", action], b"").await;
        assert_eq!(exit, 3);
        assert_eq!(
            envelope["schemaVersion"],
            crate::command::CLI_JSON_SCHEMA_VERSION
        );
        assert_eq!(
            envelope["meta"],
            serde_json::json!({"feature":"agenda","operation":"sync"})
        );
        assert!(envelope["data"].is_null());
        assert_eq!(envelope["error"]["code"], "authentication_required");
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
    assert_eq!(value["meta"]["feature"], "mail");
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
