use super::*;
use crate::{
    facade::{MailAddress, MailEnvelope, MailTarget, testing::FnTransport},
    ports::{HttpRequest, HttpResponse},
};
use rusqlite::Connection;
use std::{fs, sync::Mutex};
use ubaa_test_support::{TestTempDir, test_temp_dir};

const NOW: i64 = 1_800_000_000_000;

pub(super) fn setup() -> (TestTempDir, AccountPaths, NotificationGrant) {
    let root = test_temp_dir("notifications").unwrap();
    let grant:NotificationGrant=serde_json::from_value(serde_json::json!({
        "version":1,"account_id":"0123456789abcdef0123456789abcdef","grant_generation":2,
        "notifications_db_key":"AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=",
        "mail":{"enabled":true,"email":"me@buaa.edu.cn","password":"fixture","self_addresses":["SELF@example.test"],"mail_binding_epoch":3},
        "dormitory":{"enabled":false,"bindings":[{"id":1,"kind":"lighting","source":"shsd","address":"room"}],"low_threshold_kwh":10.0,"bound_at_epoch_ms":NOW}
    })).unwrap();
    let paths = AccountPaths::new(&root, grant.account_id.clone());
    paths.ensure_account_dir().unwrap();
    fs::write(paths.notification_grant_file(), b"sealed").unwrap();
    (root, paths, grant)
}

type SsoCall = dyn Fn(ClientOptions, &SsoPollGrant, &mut sso::Observation) -> crate::error::Result<()>
    + Send
    + Sync;
#[derive(Default)]
struct Fake {
    sso: Option<Box<SsoCall>>,
    cas: Option<sso_tests::Cas>,
    highest: u32,
    auth_failed: bool,
    sender: Option<u32>,
    extra_from: Vec<MailAddress>,
    ac: Option<u32>,
    meter: Option<(&'static str, u32)>,
    during: Option<Box<dyn Fn() + Send + Sync>>,
    calls: Mutex<Vec<Option<u32>>>,
}

#[async_trait::async_trait]
impl Sources for Fake {
    async fn sso(
        &self,
        options: ClientOptions,
        grant: &SsoPollGrant,
        observed: &mut sso::Observation,
    ) -> crate::error::Result<()> {
        if let Some(cas) = &self.cas {
            let client = cas.client(options)?;
            return sso::observe(&client, grant, observed).await;
        }
        self.sso.as_ref().expect("不应发起 SSO 请求")(options, grant, observed)
    }
    async fn mail(
        &self,
        _: &MailPollGrant,
        state: &MailState,
    ) -> crate::error::Result<IncrementalPoll> {
        self.calls.lock().unwrap().push(state.last_uid);
        if let Some(action) = &self.during {
            action();
        }
        if self.auth_failed {
            return Err(UbaaError::business_rejected("拒绝")
                .with_diagnostic("mail", "mail_authentication_failed"));
        }
        let messages = (state.last_uid.unwrap_or(self.highest) + 1..=self.highest)
            .map(|uid| MailEnvelope {
                target: MailTarget {
                    uid,
                    uid_validity: 42,
                    folder: "INBOX".into(),
                },
                subject: "synthetic-subject".into(),
                from: std::iter::once(MailAddress {
                    name: Some("   ".into()),
                    address: if self.sender == Some(uid) {
                        "self@example.test"
                    } else {
                        "sender@example.test"
                    }
                    .into(),
                })
                .chain(
                    self.extra_from
                        .iter()
                        .filter(|_| uid == self.highest)
                        .cloned(),
                )
                .collect(),
                ..Default::default()
            })
            .collect();
        Ok(IncrementalPoll {
            uid_validity: 42,
            highest_uid: self.highest,
            baseline_initialized: state.last_uid.is_none(),
            new_messages: messages,
        })
    }
    async fn meter(&self, binding: &CachedDormitoryMeter) -> crate::error::Result<f64> {
        let (address, remain) = match binding.kind {
            crate::domain::MeterKind::AirConditioning => {
                ("room", self.ac.expect("不应调用空调电表"))
            }
            crate::domain::MeterKind::Lighting => self.meter.expect("不应调用照明电表"),
        };
        let transport = FnTransport(move |request: HttpRequest| {
            if address.is_empty() {
                return Err(UbaaError::network_error("中断"));
            }
            let bytes=serde_json::to_vec(&serde_json::json!({"id":1,"address":address,"remain":remain,"price":1,"readingTime":"now","meterNo":"sample"})).unwrap();
            Ok(HttpResponse::new(200, request.url, bytes))
        });
        Ok(
            crate::features::dormitory::fetch_public_meter_reading(&transport, binding)
                .await?
                .remaining_kwh,
        )
    }
}

async fn poll(root: &Path, g: &NotificationGrant, now: i64, fake: &Fake) -> PollResult {
    BackgroundPollRunner::new(root)
        .poll_with(g, None, now, Duration::from_secs(5), true, fake)
        .await
        .unwrap()
}
fn mail(highest: u32) -> Fake {
    Fake {
        highest,
        ..Default::default()
    }
}
fn ack(root: &Path, g: &NotificationGrant, result: &PollResult) {
    let ids = result
        .deliveries
        .iter()
        .map(|d| d.id.clone())
        .collect::<Vec<_>>();
    ack_deliveries(root, g, &ids).unwrap();
    ack_deliveries(root, g, &ids).unwrap();
}

#[tokio::test]
async fn 首次静默去重过滤本人合并与崩溃补发() {
    let (root, paths, g) = setup();
    assert_eq!(
        poll(&root, &g, NOW, &mail(8)).await.deliveries,
        Vec::<Delivery>::new()
    );
    assert_eq!(
        poll(&root, &g, NOW, &mail(8)).await.deliveries,
        Vec::<Delivery>::new()
    );
    let items = poll(
        &root,
        &g,
        NOW,
        &Fake {
            sender: Some(10),
            ..mail(11)
        },
    )
    .await;
    assert_eq!(items.deliveries.len(), 2);
    assert_eq!(
        items.deliveries[0].deep_link,
        format!(
            "ubaa://open?target=utility&utility=mail&owner={}&generation=2&forceRefresh=true&openUid=9",
            g.account_id
        )
    );
    assert_eq!(items.deliveries[0].title, "sender@example.test");
    assert!(items.deliveries[1].deep_link.ends_with("&openUid=11"));
    let again = poll(&root, &g, NOW, &mail(11)).await;
    assert_eq!(items.deliveries, again.deliveries);
    ack(&root, &g, &again);
    assert!(
        !Connection::open(paths.notifications_db())
            .unwrap()
            .prepare("SELECT 1 FROM pending_deliveries")
            .unwrap()
            .exists([])
            .unwrap()
    );
    assert_eq!(
        poll(&root, &g, NOW, &mail(11)).await.deliveries,
        Vec::<Delivery>::new()
    );
    let summary = poll(&root, &g, NOW, &mail(14)).await;
    assert_eq!(summary.deliveries.len(), 1);
    assert_eq!(summary.deliveries[0].title, "收到 3 封新邮件");
    assert!(!summary.deliveries[0].deep_link.contains("openUid"));
    let bytes = fs::read(paths.notifications_db()).unwrap();
    for needle in [
        "synthetic-subject",
        "sender@example.test",
        "last_uid",
        "ubaa://",
    ] {
        assert!(!bytes.windows(needle.len()).any(|w| w == needle.as_bytes()));
    }
    for p in [
        paths.user_db(),
        paths.cache_db(),
        paths.session_file(),
        root.join("app_service.sqlite3"),
    ] {
        assert!(!p.exists());
    }
}

#[tokio::test]
async fn 认证熔断直到重绑() {
    let (root, _, mut g) = setup();
    let fake = Fake {
        auth_failed: true,
        ..mail(0)
    };
    let result = poll(&root, &g, NOW, &fake).await;
    assert_eq!(result.deliveries.len(), 1);
    assert_eq!(
        result.deliveries[0].deep_link,
        format!(
            "ubaa://open?target=utility&utility=mail&owner={}&generation=2&forceRefresh=true",
            g.account_id
        )
    );
    ack(&root, &g, &result);
    assert_eq!(
        poll(&root, &g, NOW, &fake).await.deliveries,
        Vec::<Delivery>::new()
    );
    assert_eq!(fake.calls.lock().unwrap().len(), 1);
    g.mail.as_mut().unwrap().enabled = false;
    poll(&root, &g, NOW, &fake).await;
    g.mail.as_mut().unwrap().enabled = true;
    poll(&root, &g, NOW, &fake).await;
    assert_eq!(fake.calls.lock().unwrap().len(), 1);
    g.mail.as_mut().unwrap().mail_binding_epoch += 1;
    assert_eq!(
        poll(&root, &g, NOW, &mail(15)).await.deliveries,
        Vec::<Delivery>::new()
    );
    let item = poll(&root, &g, NOW, &mail(16)).await;
    assert_eq!(item.deliveries.len(), 1);
    assert_eq!(item.deliveries[0].body, "synthetic-subject");
}

#[tokio::test]
async fn 网络期间撤销或替换授权及提升代次均拒绝提交() {
    for action in 0..4 {
        let (root, paths, g) = setup();
        poll(&root, &g, NOW, &mail(1)).await;
        let dir = root.to_path_buf();
        let target = paths.clone();
        let fake = Fake {
            during: Some(Box::new(move || match action {
                0 => revoke_notification_storage(&dir, target.account_id()).unwrap(),
                1 => fs::remove_file(target.notification_grant_file()).unwrap(),
                2 => {
                    Connection::open(target.notifications_db())
                        .unwrap()
                        .execute("UPDATE meta SET grant_generation=3", [])
                        .unwrap();
                }
                _ => fs::write(target.notification_grant_file(), b"new sealed").unwrap(),
            })),
            ..mail(2)
        };
        let result = poll(&root, &g, NOW, &fake).await;
        assert_eq!(result.status, "revoked");
        assert_eq!(result.deliveries, Vec::<Delivery>::new());
        if action == 0 {
            assert!(!paths.notifications_db().exists());
            assert!(!paths.notification_grant_file().exists());
        } else {
            let db = Connection::open(paths.notifications_db()).unwrap();
            assert_eq!(
                db.query_row("SELECT count(*) FROM pending_deliveries", [], |r| r
                    .get::<_, i64>(0))
                    .unwrap(),
                0
            );
        }
        if action == 2 {
            assert_eq!(poll(&root, &g, NOW, &fake).await.status, "revoked");
            assert_eq!(fake.calls.lock().unwrap().len(), 1);
        }
    }
}

#[tokio::test]
async fn 写入失败回滚水位且只读门控阻止网络() {
    use crate::facade::app_service::{AppServiceConfig, Platform, Surface, open_installation};
    let (root, paths, g) = setup();
    poll(&root, &g, NOW, &mail(1)).await;
    let db = Connection::open(paths.notifications_db()).unwrap();
    db.execute_batch("CREATE TRIGGER fail_insert BEFORE INSERT ON pending_deliveries BEGIN SELECT RAISE(ABORT,'fail'); END;").unwrap();
    assert!(
        BackgroundPollRunner::new(&root)
            .poll_with(&g, None, NOW, Duration::from_secs(1), true, &mail(2))
            .await
            .is_err()
    );
    db.execute_batch("DROP TRIGGER fail_insert;").unwrap();
    assert_eq!(poll(&root, &g, NOW, &mail(2)).await.deliveries.len(), 1);
    let config = AppServiceConfig::from_build(None, None, None, Platform::Android, false);
    let gui = open_installation(&root, config, Surface::Gui, 1).unwrap();
    gui.agree(1).unwrap();
    let gate = Connection::open(root.join("app_service.sqlite3")).unwrap();
    gate.execute_batch("INSERT INTO app_service_bootstrap(channel,min_supported_version) VALUES('github','99.0.0'),('app_gallery','99.0.0'),('app_store','99.0.0');").unwrap();
    let fake = mail(3);
    let blocked = poll(&root, &g, NOW, &fake).await;
    assert_eq!(blocked.status, "blocked_update_required");
    assert_eq!(blocked.deliveries, Vec::<Delivery>::new());
    assert!(fake.calls.lock().unwrap().is_empty());
}

#[tokio::test]
async fn 电表错配和断网不改变告警状态且到期只提示一次() {
    let (root, _, mut g) = setup();
    g.mail = None;
    g.dormitory.as_mut().unwrap().enabled = true;
    for (address, remain, count) in [
        ("other", 0, 0),
        ("", 0, 0),
        ("room", 9, 1),
        ("room", 8, 0),
        ("", 0, 0),
        ("other", 12, 0),
        ("room", 8, 0),
        ("room", 10, 0),
        ("room", 9, 0),
        ("room", 11, 0),
        ("room", 7, 1),
    ] {
        let result = poll(
            &root,
            &g,
            NOW,
            &Fake {
                meter: Some((address, remain)),
                ..Default::default()
            },
        )
        .await;
        assert_eq!(result.deliveries.len(), count);
        if count > 0 {
            assert_eq!(result.deliveries[0].channel, "campus_updates");
            assert_eq!(
                result.deliveries[0].deep_link,
                format!(
                    "ubaa://open?target=utility&utility=dormitory&owner={}&generation=2&forceRefresh=true",
                    g.account_id
                )
            );
            ack(&root, &g, &result);
        }
    }
    let expired = NOW + 30 * 86_400_000 + 1;
    let result = poll(&root, &g, expired, &Fake::default()).await;
    assert_eq!(
        result.deliveries[0].title,
        "宿舍电表绑定已超过 30 天，请打开应用核验"
    );
    ack(&root, &g, &result);
    assert_eq!(
        poll(&root, &g, expired, &Fake::default()).await.deliveries,
        Vec::<Delivery>::new()
    );
}

#[tokio::test]
async fn 过期预算不发请求且通知密钥和记录标识不可替换() {
    let (root, paths, mut g) = setup();
    let fake = mail(1);
    BackgroundPollRunner::new(&root)
        .poll_with(&g, None, NOW, Duration::ZERO, true, &fake)
        .await
        .unwrap();
    assert_eq!(fake.calls.lock().unwrap().len(), 0);
    poll(&root, &g, NOW, &fake).await;
    poll(&root, &g, NOW, &mail(2)).await;
    g.notifications_db_key[0] ^= 1;
    let runner = BackgroundPollRunner::new(&root);
    assert!(matches!(
        runner
            .poll_with(&g, None, NOW, Duration::from_secs(1), true, &fake)
            .await,
        Err(CacheError::Corrupt)
    ));
    g.notifications_db_key[0] ^= 1;
    let db = Connection::open(paths.notifications_db()).unwrap();
    db.execute("UPDATE pending_deliveries SET id='replacement'", [])
        .unwrap();
    assert!(matches!(
        runner
            .poll_with(&g, None, NOW, Duration::from_secs(1), true, &fake)
            .await,
        Err(CacheError::Corrupt)
    ));
    assert_eq!(fake.calls.lock().unwrap().len(), 1);
}

#[tokio::test]
async fn 提升代次保留同密钥水位和待投递项且换密钥后静默重建() {
    let (root, paths, mut g) = setup();
    poll(&root, &g, NOW, &mail(1)).await;
    let queued = poll(&root, &g, NOW, &mail(2)).await;
    g.grant_generation += 1;
    let carry = poll(&root, &g, NOW, &mail(3)).await;
    assert_eq!(carry.deliveries.len(), 2);
    assert_eq!(carry.deliveries[0].id, queued.deliveries[0].id);
    let db = Connection::open(paths.notifications_db()).unwrap();
    db.execute(
        "INSERT INTO pending_foreground_events(id,source,payload_blob,created_at_ms)
         SELECT id,'mail',payload_blob,created_at_ms FROM pending_deliveries",
        [],
    )
    .unwrap();
    g.notifications_db_key[0] ^= 1;
    g.grant_generation += 1;
    let fake = mail(9);
    let baseline = poll(&root, &g, NOW, &fake).await;
    assert_eq!(baseline.status, "ok");
    assert_eq!(baseline.deliveries, Vec::<Delivery>::new());
    assert_eq!(*fake.calls.lock().unwrap(), [None]);
    for table in ["pending_deliveries", "pending_foreground_events"] {
        assert!(
            !db.prepare(&format!("SELECT 1 FROM {table}"))
                .unwrap()
                .exists([])
                .unwrap()
        );
    }
    assert_eq!(poll(&root, &g, NOW, &mail(10)).await.deliveries.len(), 1);
}

#[test]
fn 撤销删除授权备份和数据库旁文件并保留锁() {
    let (root, paths, g) = setup();
    let files = [
        "notification-grant.enc.new",
        "notification-grant.enc.bak",
        "notifications.sqlite-journal",
        "notifications.sqlite-wal",
        "notifications.sqlite-shm",
        "notifications.sqlite",
    ]
    .map(|name| paths.account_dir().join(name));
    for path in &files {
        fs::write(path, b"fixture").unwrap();
    }
    revoke_notification_storage(&root, &g.account_id).unwrap();
    assert!(!paths.notification_grant_file().exists());
    assert!(files.iter().all(|path| !path.exists()));
    assert!(paths.notification_grant_lock().is_file());
}

#[tokio::test]
async fn 后台渠道缺失取最近尝试且已有空最低版本不回退() {
    use crate::facade::app_service::{AppServiceConfig, Platform, Surface, open_installation};
    let (root, _, g) = setup();
    let config = AppServiceConfig::from_build(None, None, None, Platform::Android, false);
    let gui = open_installation(&root, config, Surface::Gui, 1).unwrap();
    gui.agree(1).unwrap();
    let db = Connection::open(root.join("app_service.sqlite3")).unwrap();
    db.execute_batch(
        "INSERT INTO app_service_bootstrap(channel,min_supported_version,last_attempt)
        VALUES('github','0.0.1',1),('app_store','0.0.1',1),('app_gallery','0.0.1',1);",
    )
    .unwrap();
    let channel = option_env!("UBAA_DISTRIBUTION_CHANNEL")
        .and_then(crate::app_service::Channel::parse)
        .unwrap_or(if cfg!(target_os = "ios") {
            crate::app_service::Channel::AppStore
        } else {
            crate::app_service::Channel::Github
        });
    let channel = serde_json::to_value(channel).unwrap();
    let channel = channel.as_str().unwrap();
    db.execute(
        "DELETE FROM app_service_bootstrap WHERE channel=?1",
        [channel],
    )
    .unwrap();
    db.execute(
        "UPDATE app_service_bootstrap SET min_supported_version='99.0.0',last_attempt=2
        WHERE rowid=(SELECT max(rowid) FROM app_service_bootstrap)",
        [],
    )
    .unwrap();
    let fake = mail(1);
    assert_eq!(
        poll(&root, &g, NOW, &fake).await.status,
        "blocked_update_required"
    );
    assert!(fake.calls.lock().unwrap().is_empty());
    db.execute(
        "INSERT INTO app_service_bootstrap(channel,last_attempt) VALUES(?1,0)",
        [channel],
    )
    .unwrap();
    assert_eq!(poll(&root, &g, NOW, &fake).await.status, "ok");
}

#[tokio::test]
async fn 快照拒绝过期摘要但同密钥确认可跨授权刷新() {
    use sha2::{Digest, Sha256};
    let (root, paths, grant) = setup();
    let runner = BackgroundPollRunner::new(&root);
    let expected = Some(Sha256::digest(b"sealed").into());
    fs::write(paths.notification_grant_file(), b"replacement").unwrap();
    let fake = mail(1);
    let result = runner
        .poll_with(&grant, expected, NOW, Duration::from_secs(1), true, &fake)
        .await
        .unwrap();
    assert_eq!(result.status, "revoked");
    assert_eq!(result.deliveries, Vec::<Delivery>::new());
    assert!(fake.calls.lock().unwrap().is_empty());
    assert!(!paths.notifications_db().exists());
    poll(&root, &grant, NOW, &fake).await;
    let result = poll(&root, &grant, NOW, &mail(2)).await;
    let ids = [result.deliveries[0].id.clone()];
    let mut next: NotificationGrant =
        serde_json::from_value(serde_json::to_value(&grant).unwrap()).unwrap();
    next.grant_generation += 1;
    assert!(ack_deliveries(&root, &next, &ids).is_err());
    poll(&root, &next, NOW, &mail(2)).await;
    next.notifications_db_key[0] ^= 1;
    assert!(ack_deliveries(&root, &next, &ids).is_err());
    next.notifications_db_key[0] ^= 1;
    ack_deliveries(&root, &grant, &ids).unwrap();
    assert_eq!(
        poll(&root, &next, NOW, &mail(2)).await.deliveries,
        Vec::<Delivery>::new()
    );
    fs::remove_file(paths.notification_grant_file()).unwrap();
    assert!(ack_deliveries(&root, &grant, &ids).is_err());
}

#[tokio::test]
async fn 超限授权在快照前被拒绝() {
    let (root, paths, g) = setup();
    fs::write(paths.notification_grant_file(), vec![0; 1024 * 1024 + 65]).unwrap();
    let fake = mail(1);
    assert!(
        BackgroundPollRunner::new(&root)
            .poll_with(&g, None, NOW, Duration::from_secs(1), true, &fake)
            .await
            .is_err()
    );
    assert!(fake.calls.lock().unwrap().is_empty());
    assert!(!paths.notifications_db().exists());
}

#[tokio::test]
async fn 双表独立告警与恢复且房间只提醒一次过期() {
    let (root, _, mut g) = setup();
    g.mail = None;
    let dorm = g.dormitory.as_mut().unwrap();
    dorm.enabled = true;
    dorm.bindings.push(
        serde_json::from_value(serde_json::json!({
            "id":1,"kind":"air_conditioning","source":"xylktsd","address":"room"
        }))
        .unwrap(),
    );
    let meters = |lighting, ac| Fake {
        meter: Some(("room", lighting)),
        ac: Some(ac),
        ..Fake::default()
    };
    let both = poll(&root, &g, NOW, &meters(8, 4)).await;
    assert_eq!(both.deliveries.len(), 2);
    assert_ne!(both.deliveries[0].id, both.deliveries[1].id);
    for (label, reading) in [("照明", "8"), ("空调", "4")] {
        assert!(both.deliveries.iter().any(|d| d.title.contains(label)
            && d.body.contains(label)
            && d.body.contains(reading)));
    }
    g.dormitory.as_mut().unwrap().bindings.reverse();
    assert_eq!(
        poll(&root, &g, NOW + 1, &meters(8, 4)).await.deliveries,
        both.deliveries
    );
    // 只保留空调表时仍应补发空调告警，不能随照明告警一起丢弃。
    let lighting = g.dormitory.as_mut().unwrap().bindings.pop().unwrap();
    let pending = poll(&root, &g, NOW + 1, &meters(8, 4)).await;
    assert_eq!(pending.deliveries.len(), 1);
    assert!(pending.deliveries[0].title.contains("空调"));
    assert!(both.deliveries.contains(&pending.deliveries[0]));
    ack(&root, &g, &pending);
    g.dormitory.as_mut().unwrap().bindings.push(lighting);

    assert_eq!(
        poll(&root, &g, NOW + 2, &meters(13, 12)).await.deliveries,
        Vec::<Delivery>::new()
    );
    let ac = poll(&root, &g, NOW + 3, &meters(11, 3)).await;
    assert_eq!(ac.deliveries.len(), 1);
    assert!(ac.deliveries[0].title.contains("空调"));
    assert!(both.deliveries.iter().all(|d| d.id != ac.deliveries[0].id));
    ack(&root, &g, &ac);
    let expired = NOW + 30 * 86_400_000 + 1;
    let expiry = poll(&root, &g, expired, &Fake::default()).await;
    assert_eq!(expiry.deliveries.len(), 1);
    ack(&root, &g, &expiry);
    assert_eq!(
        poll(&root, &g, expired + 1, &Fake::default())
            .await
            .deliveries,
        Vec::<Delivery>::new()
    );
}

#[test]
fn 拒绝空电表列表重复电表超量和无效编号() {
    let (root, _, mut g) = setup();
    let meter = g.dormitory.as_ref().unwrap().bindings[0].clone();
    let mut invalid = meter.clone();
    invalid.id = 0;
    for bindings in [
        vec![],
        vec![meter.clone(); 2],
        vec![meter; 3],
        vec![invalid],
    ] {
        g.dormitory.as_mut().unwrap().bindings = bindings;
        assert!(matches!(
            Store::new(&root, &g, None),
            Err(CacheError::InvalidInput)
        ));
    }
}

#[path = "sso_tests.rs"]
mod sso_tests;

#[test]
fn 未初始化的通知库允许空消费并拒绝旧确认() {
    let (root, paths, g) = setup();
    let user =
        crate::sync::UserDb::from_paths(&paths, &crate::crypto::AccountKey::from_bytes([9; 32]))
            .unwrap();
    crate::internal::sqlite::private_file(&paths, &paths.notifications_db()).unwrap();
    assert_eq!(
        consume_background_grade_events(&root, &g.account_id, &g.notifications_db_key, &user)
            .unwrap(),
        Vec::<crate::facade::GradeScoreNotice>::new()
    );
    assert!(matches!(
        ack_deliveries(&root, &g, &[]),
        Err(CacheError::Superseded)
    ));
    Store::new(&root, &g, None).unwrap().snapshot().unwrap();
}

#[test]
fn 授权代次必须能写入有符号整数() {
    let (root, _, mut g) = setup();
    g.grant_generation = i64::MAX as u64;
    assert!(Store::new(&root, &g, None).is_ok());
    g.grant_generation += 1;
    assert!(matches!(
        Store::new(&root, &g, None),
        Err(CacheError::InvalidInput)
    ));
}

#[tokio::test]
async fn 主地址与静音发件人按任一邮箱匹配且先推进水位再汇总() {
    let (root, _, mut g) = setup();
    let grant = g.mail.as_mut().unwrap();
    assert_eq!(grant.muted_senders, Vec::<String>::new());
    grant.muted_senders.push(" muted@example.test ".into());
    poll(&root, &g, NOW, &mail(1)).await;
    for (highest, address) in [(4, " Muted@Example.test "), (7, "ME@buaa.edu.cn")] {
        let fake = Fake {
            extra_from: vec![MailAddress {
                name: Some("教师".into()),
                address: address.into(),
            }],
            ..mail(highest)
        };
        let result = poll(&root, &g, NOW, &fake).await;
        assert_eq!(result.deliveries.len(), 2);
        ack(&root, &g, &result);
        assert_eq!(
            poll(&root, &g, NOW, &mail(highest)).await.deliveries,
            Vec::<Delivery>::new()
        );
    }
    g.mail
        .as_mut()
        .unwrap()
        .muted_senders
        .resize(1025, String::new());
    assert!(matches!(
        Store::new(&root, &g, None),
        Err(CacheError::InvalidInput)
    ));
}

#[test]
fn 电量阈值必须是有限正数() {
    let (root, _, mut g) = setup();
    for threshold in [0.0, -1.0, f64::NAN, f64::INFINITY] {
        g.dormitory.as_mut().unwrap().low_threshold_kwh = threshold;
        assert!(matches!(
            Store::new(&root, &g, None),
            Err(CacheError::InvalidInput)
        ));
    }
}

#[test]
fn 密封授权原子替换和单独删除不清除通知库() {
    let (root, paths, g) = setup();
    let id = &g.account_id;
    Store::new(&root, &g, None).unwrap().snapshot().unwrap();
    write_sealed_grant(&root, id, b"new").unwrap();
    assert_eq!(read_sealed_grant(&root, id).unwrap().unwrap(), b"new");
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        assert_eq!(
            paths
                .notification_grant_file()
                .metadata()
                .unwrap()
                .permissions()
                .mode()
                & 0o777,
            0o600
        );
    }
    delete_sealed_grant(&root, id).unwrap();
    assert!(read_sealed_grant(&root, id).unwrap().is_none());
    assert!(paths.notifications_db().is_file());
    assert!(paths.notification_grant_lock().is_file());
}
