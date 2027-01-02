use super::{bhpan::Drive, common::Cli};
use serde_json::json;
use ubaa_core::facade::testing::FakeBhpanTransport;

#[tokio::test]
async fn 本地开关与偏好按域隔离且不访问网络() {
    let cli = Cli::new(FakeBhpanTransport::default()).await;
    let status = cli.run(&["sync", "status"], 0).await;
    assert_eq!(status["data"]["master_enabled"], false);
    assert_eq!(status["data"]["vault_unlocked"], false);
    assert_eq!(status["data"]["domains"].as_array().unwrap().len(), 7);
    cli.run(&["sync", "enable"], 0).await;
    cli.run(&["sync", "disable", "--domain", "ai_history"], 0)
        .await;
    cli.run(
        &[
            "sync",
            "pref",
            "set",
            "--key",
            "campus_preference",
            "--value",
            "hangzhou",
        ],
        0,
    )
    .await;
    let value = cli
        .run(&["sync", "pref", "get", "--key", "campus_preference"], 0)
        .await;
    assert_eq!(value["data"]["value"], "hangzhou");
    let all = cli.run(&["sync", "pref", "list"], 0).await;
    assert_eq!(all["data"][0], value["data"]);
    let status = cli.run(&["sync", "status"], 0).await;
    assert_eq!(status["data"]["master_enabled"], true);
    let domains = status["data"]["domains"].as_array().unwrap();
    assert!(
        domains
            .iter()
            .any(|d| d["domain"] == "ai_history" && d["enabled"] == false)
    );
    assert!(
        domains
            .iter()
            .any(|d| d["domain"] == "preferences" && d["pending_count"] == 1)
    );
    cli.run(
        &[
            "sync",
            "pref",
            "set",
            "--key",
            "campus_preference",
            "--value",
            "null",
        ],
        0,
    )
    .await;
    assert!(
        cli.run(&["sync", "pref", "get", "--key", "campus_preference"], 0)
            .await["data"]["value"]
            .is_null()
    );
    cli.run(&["sync", "enable", "--domain", "agenda"], 0).await;
    let agenda = cli.ctx.session().await.unwrap().agenda().unwrap();
    assert!(agenda.sync_enabled().unwrap());
    cli.run(&["agenda", "sync", "disable"], 0).await;
    assert!(!agenda.sync_enabled().unwrap());
    cli.run(&["sync", "enable", "--domain", "all"], 0).await;
    assert!(agenda.sync_enabled().unwrap());
    cli.run(&["sync", "disable"], 0).await;
    assert!(!agenda.sync_enabled().unwrap());
    cli.run(&["sync", "pull"], 2).await;
}

#[tokio::test]
async fn 口令只从标准输入读取() {
    let cli = Cli::new(Drive::default()).await;
    for action in ["init-vault", "unlock", "change-passphrase", "reset-vault"] {
        for flags in [
            vec![],
            vec!["--passphrase", "synthetic-only"],
            vec!["--input-json", r#"{"passphrase":"synthetic-only"}"#],
            vec!["--passphrase-stdin"],
        ] {
            let mut args = vec!["sync", action];
            args.extend(flags);
            cli.run(&args, 2).await;
        }
    }
}

#[test]
fn 新命令输入输出架构有效() {
    let schema = ubaa_cli::command::cli_json_schema();
    assert_eq!(schema["schemaVersion"], 30);
    for id in [
        "sync.status",
        "sync.detect",
        "sync.enable",
        "sync.disable",
        "sync.init_vault",
        "sync.unlock",
        "sync.lock",
        "sync.change_passphrase",
        "sync.reset_vault",
        "sync.pull",
        "sync.push",
        "sync.pref.get",
        "sync.pref.set",
        "sync.pref.list",
        "agenda.sync.disable",
        "agenda.sync.force_republish",
        "agenda.sync.discard_pending",
        "bhpan.quota",
        "bhpan.recycle.retention",
        "bhpan.search",
        "bhpan.revisions",
        "bhpan.restore_revision",
    ] {
        let op = schema["operations"]
            .as_array()
            .unwrap()
            .iter()
            .find(|o| o["id"] == id)
            .unwrap_or_else(|| panic!("缺少 {id}"));
        let input = jsonschema::validator_for(&op["input_schema"]).unwrap();
        assert!(!input.is_valid(&json!({"passphrase":"synthetic-only"})));
        jsonschema::validator_for(&op["output_schema"]).unwrap();
    }
}

use serde_json::Value;
use std::{
    collections::BTreeMap,
    sync::{Arc, Mutex},
};
use ubaa_core::facade::{
    self as core,
    testing::{HttpFileRange, HttpRequest, HttpResponse, HttpTransferObserver, HttpTransport},
};

#[derive(Clone, Default)]
struct Cloud {
    drive: Drive,
    files: Arc<Mutex<BTreeMap<String, Vec<u8>>>>,
    upload_name: Arc<Mutex<String>>,
}
#[async_trait::async_trait]
impl HttpTransport for Cloud {
    async fn execute(&self, req: HttpRequest) -> core::Result<HttpResponse> {
        let body = || serde_json::from_slice::<Value>(&req.body).unwrap();
        let url = &req.url;
        let response = if url.ends_with("/file/convertpath") {
            json!({"namepath":"root"})
        } else if url.ends_with("/file/getinfobypath") {
            let value = body();
            let name = value["namepath"]
                .as_str()
                .unwrap()
                .rsplit('/')
                .next()
                .unwrap();
            json!({"name":name,"docid":name,"size":-1,"rev":"d","modified":1,"client_mtime":1})
        } else if url.ends_with("/dir/attribute") {
            json!({"id":body()["docid"],"name":body()["docid"],"rev":"d","modified":1,"modified_at":"2026-11-05T01:00:00Z"})
        } else if url.ends_with("/sub_objects?limit=1000") {
            let files:Vec<_>=self.files.lock().unwrap().iter().map(|(name,data)|json!({"id":name,"name":name,"size":data.len(),"rev":"r","created_at":"2026-11-05T01:00:00Z","modified_at":"2026-11-05T01:00:00Z"})).collect();
            json!({"dirs":[],"files":files,"next_marker":""})
        } else if url.ends_with("/file/osbeginupload") {
            let name = body()["name"].as_str().unwrap().to_owned();
            self.upload_name.lock().unwrap().clone_from(&name);
            json!({"docid":name,"rev":"r","authrequest":["PUT","https://object.synthetic.invalid/upload","Authorization: object-only"]})
        } else if url.ends_with("/file/osendupload") {
            json!({})
        } else if url.ends_with("/file/osdownload") {
            let name = body()["docid"].as_str().unwrap().to_owned();
            let size = self.files.lock().unwrap()[&name].len();
            json!({"size":size,"rev":"r","authrequest":["GET",format!("https://object.synthetic.invalid/{name}"),"Authorization: object-only"]})
        } else {
            return self.drive.execute(req).await;
        };
        Ok(HttpResponse::new(
            200,
            req.url,
            response.to_string().into_bytes(),
        ))
    }
    async fn upload(
        &self,
        req: HttpRequest,
        source: Option<HttpFileRange>,
        _: Arc<dyn HttpTransferObserver>,
    ) -> core::Result<HttpResponse> {
        assert!(source.is_none());
        let name = self.upload_name.lock().unwrap().clone();
        assert!(
            !req.body
                .windows(b"synthetic-only".len())
                .any(|w| w == b"synthetic-only")
        );
        self.files.lock().unwrap().insert(name, req.body);
        Ok(HttpResponse::new(200, req.url, vec![]))
    }
    async fn download_signed_bytes(
        &self,
        req: HttpRequest,
        limit: usize,
    ) -> core::Result<HttpResponse> {
        let name = req.url.rsplit('/').next().unwrap();
        let bytes = self.files.lock().unwrap()[name].clone();
        assert!(bytes.len() <= limit);
        Ok(HttpResponse::new(200, req.url, bytes))
    }
}

fn material(cli: &Cli, name: &str) -> Option<zeroize::Zeroizing<String>> {
    cli.vault
        .coordinate(|tx| tx.read(&format!("{name}.{}", "a".repeat(32))))
        .unwrap()
}

#[tokio::test]
async fn 加密保险库跨设备解锁更换口令和重置() {
    let cloud = Cloud::default();
    let first = Cli::new(cloud.clone()).await;
    let other = Cli::new(cloud.clone()).await;
    let first_key = first
        .input(
            &["sync", "init-vault", "--passphrase-stdin"],
            b" synthetic-only \r\n",
            0,
        )
        .await;
    let id = first_key["data"]["vault_identity"]["vault_id"]
        .as_str()
        .unwrap();
    let rvk = material(&first, "sync-rvk").unwrap();
    assert!(!first_key.to_string().contains(rvk.as_str()));
    assert!(material(&other, "sync-rvk").is_none());
    let detected = other.run(&["sync", "detect"], 0).await;
    assert_eq!(detected["data"]["vaults"][0]["vault_id"], id);
    assert_eq!(cloud.files.lock().unwrap().len(), 1);
    let change = first
        .input(
            &["sync", "change-passphrase", "--passphrase-stdin"],
            b"synthetic-only-new\n",
            0,
        )
        .await;
    assert_eq!(change["data"]["vault_identity"]["version"], 2);
    other
        .input(
            &["sync", "unlock", "--passphrase-stdin"],
            b" synthetic-only \n",
            2,
        )
        .await;
    assert!(material(&other, "sync-rvk").is_none());
    other
        .input(
            &["sync", "unlock", "--passphrase-stdin", "--vault-id", id],
            b"synthetic-only-new\n",
            0,
        )
        .await;
    assert!(material(&other, "sync-rvk").unwrap().eq(&rvk));
    first.run(&["sync", "lock"], 0).await;
    assert!(material(&first, "sync-rvk").is_none());
    assert!(material(&other, "sync-rvk").is_some());
    let reset = other
        .input(
            &["sync", "reset-vault", "--passphrase-stdin"],
            b"synthetic-only-next\n",
            0,
        )
        .await;
    assert_ne!(reset["data"]["vault_identity"]["vault_id"], id);
    assert!(!material(&other, "sync-rvk").unwrap().eq(&rvk));
    other.run(&["auth", "logout", "--clear-data"], 0).await;
    assert!(material(&other, "sync-rvk").is_none());
    assert!(
        !other
            .ctx
            .root()
            .join(format!("accounts/{}", "a".repeat(32)))
            .exists()
    );
}

#[tokio::test]
async fn 锁定域独立报告且不阻断偏好推送() {
    let cloud = Cloud::default();
    let cli = Cli::new(cloud.clone()).await;
    cli.run(&["sync", "enable"], 0).await;
    cli.run(&["sync", "disable", "--domain", "agenda"], 0).await;
    cli.run(
        &[
            "sync",
            "pref",
            "set",
            "--key",
            "campus_preference",
            "--value",
            "beijing",
        ],
        0,
    )
    .await;
    let report = cli.run(&["sync", "push", "--force-republish"], 2).await;
    let items = report["data"]["domains"].as_array().unwrap();
    assert_eq!(items.len(), 4);
    assert_eq!(items[0]["summary"]["pending_count"], 0);
    assert!(
        items[1..]
            .iter()
            .all(|d| d["error"]["message"].as_str().unwrap().contains("锁定"))
    );
    let other = Cli::new(cloud).await;
    other.run(&["sync", "enable"], 0).await;
    other
        .run(&["sync", "pull", "--domain", "preferences"], 0)
        .await;
    assert_eq!(
        other.run(&["account", "scope"], 0).await["data"]["campusPreference"],
        "beijing"
    );
}

#[tokio::test]
async fn 邮箱密码只在安全存储与加密同步对象间传递() {
    let cloud = Cloud::default();
    let a = Cli::new(cloud.clone()).await;
    let b = Cli::new(cloud).await;
    a.vault
        .coordinate(|tx| {
            tx.write(
                &format!("mail-credential.{}", "a".repeat(32)),
                r#"{"email":"fixture@buaa.edu.cn","password":"synthetic-only"}"#,
            )
        })
        .unwrap();
    for (cli, action) in [(&a, "init-vault"), (&b, "unlock")] {
        cli.input(
            &["sync", action, "--passphrase-stdin"],
            b"synthetic-only\n",
            0,
        )
        .await;
        cli.run(&["sync", "enable"], 0).await;
    }
    a.run(&["sync", "push", "--domain", "secrets_vault"], 0)
        .await;
    b.run(&["sync", "pull", "--domain", "secrets_vault"], 0)
        .await;
    assert!(
        material(&b, "mail-credential")
            .unwrap()
            .contains("synthetic-only")
    );
    let db = rusqlite::Connection::open(
        b.ctx
            .root()
            .join(format!("accounts/{}/user.sqlite", "a".repeat(32))),
    )
    .unwrap();
    let value: String = db
        .query_row(
            "SELECT CAST(value_json AS TEXT) FROM account_values WHERE key='mail_password'",
            [],
            |r| r.get(0),
        )
        .unwrap();
    assert_eq!(value, "present");
}

#[tokio::test]
async fn 切换账号清除旧同步库与根密钥并保留无关材料() {
    let cli = Cli::new(super::common::login::LoginTransport::default()).await;
    let id = "a".repeat(32);
    let other_key = format!("sync-rvk.{}", "b".repeat(32));
    cli.vault.coordinate(|tx|{
        tx.write("account-state.v1",&json!({"revision":2,"canRestore":true,"owner":{"username":"fixture-old","dataId":id}}).to_string())?;
        tx.write(&format!("sync-rvk.{id}"),&format!("{}=","A".repeat(43)))?;
        tx.write(&other_key,"fixture")
    }).unwrap();
    cli.run(
        &["sync", "pref", "set", "--key", "accent", "--value", "42"],
        0,
    )
    .await;
    let old = core::UserDb::open(
        cli.ctx.root(),
        &id,
        &ubaa_core::crypto::AccountKey::from_bytes([0; 32]),
    )
    .unwrap();
    let account_dir = cli.ctx.root().join(format!("accounts/{id}"));
    let path = account_dir.join("user.sqlite");
    assert!(path.exists());
    let credentials = b"fixture-user\nsynthetic-only\n";
    let mut login = vec!["auth", "login", "--username-stdin", "--password-stdin"];
    let rejected = cli.input(&login, credentials, 2).await;
    assert_eq!(rejected["error"]["code"], "invalid_input");
    assert!(path.exists());
    assert!(old.master_enabled().is_ok());
    assert!(material(&cli, "sync-rvk").is_some());

    login.push("--clear-previous");
    // Windows 上旧连接占用数据库文件时，先撤销旧账号，再等连接释放后完成清理。
    let exit = if cfg!(windows) { 7 } else { 0 };
    cli.input(&login, credentials, exit).await;
    assert!(material(&cli, "sync-rvk").is_none());
    assert!(matches!(
        old.master_enabled(),
        Err(core::CacheError::Inactive)
    ));
    drop(old);
    if cfg!(windows) {
        assert!(path.exists());
        let status = cli.run(&["auth", "status"], 0).await;
        assert_eq!(status["data"]["logged_in"], false);
        assert!(!path.exists());
        cli.input(&login, credentials, 0).await;
    }
    assert!(
        cli.vault
            .coordinate(|tx| tx.read(&other_key))
            .unwrap()
            .is_some()
    );
    assert!(!account_dir.exists());
    assert_eq!(
        cli.run(&["sync", "pref", "list"], 0).await["data"],
        json!([])
    );
}

#[tokio::test]
async fn 已解锁时独立同步私密偏好和导入课表并拒绝助手域() {
    let cloud = Cloud::default();
    let cli = Cli::new(cloud.clone()).await;
    cli.input(
        &["sync", "init-vault", "--passphrase-stdin"],
        b"synthetic-only\n",
        0,
    )
    .await;
    cli.run(&["sync", "enable"], 0).await;
    cli.run(&["sync", "disable", "--domain", "agenda"], 0).await;
    let report = cli.run(&["sync", "pull"], 0).await;
    for domain in ["private_preferences", "imported_schedules"] {
        assert!(
            report["data"]["domains"]
                .as_array()
                .unwrap()
                .iter()
                .any(|d| d["domain"] == domain && d["summary"]["last_synced_at"].is_number())
        );
    }
    for unsupported in ["ai_memory", "ai_history"] {
        let err = cli.run(&["sync", "pull", "--domain", unsupported], 2).await;
        assert!(err["error"]["message"].as_str().unwrap().contains("助手"));
        cli.run(&["sync", "push", "--domain", unsupported], 2).await;
    }
}
