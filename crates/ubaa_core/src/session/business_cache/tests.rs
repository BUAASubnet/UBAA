use super::{BusinessMaterial, BusinessScope, BusinessSessionCache, HzCgyyToken, Invalidation};
use crate::domain::{CampusArea, ConnectionMode};
use crate::internal::route_state::{SpocCredential, StudentKind, YgdkCredential};
use crate::session::FileSessionStore;
use std::path::Path;

const ACCOUNT: &str = "fixture-user";
const NOW: i64 = 1_700_000_000;

fn pause_file_job(
    cache: &BusinessSessionCache,
) -> (std::sync::mpsc::Receiver<()>, std::sync::mpsc::Sender<()>) {
    let (arrived, wait) = std::sync::mpsc::channel();
    let (resume, paused) = std::sync::mpsc::channel();
    cache.lock().before_file_job = Some(Box::new(move || {
        arrived.send(()).unwrap();
        let _ = paused.recv();
    }));
    (wait, resume)
}

fn wait_for_file_job(wait: &std::sync::mpsc::Receiver<()>) {
    wait.recv_timeout(std::time::Duration::from_secs(5))
        .expect("任务必须在取得旁车锁之前到达同步点");
}

fn root(name: &str) -> ubaa_test_support::TestTempDir {
    ubaa_test_support::test_temp_dir(name).unwrap()
}

fn cache(path: &Path) -> BusinessSessionCache {
    BusinessSessionCache::new(&FileSessionStore::new(path).unwrap())
}

fn materials() -> Vec<(BusinessScope, Option<BusinessMaterial>)> {
    vec![
        (
            BusinessScope::Identity,
            Some(BusinessMaterial::Identity(StudentKind::Graduate)),
        ),
        (
            BusinessScope::Campus,
            Some(BusinessMaterial::Campus(CampusArea::Hangzhou)),
        ),
        (
            BusinessScope::Spoc,
            Some(BusinessMaterial::Spoc(SpocCredential::new(
                "fixture-spoc".into(),
                "01".into(),
            ))),
        ),
        (
            BusinessScope::Ygdk,
            Some(BusinessMaterial::Ygdk(YgdkCredential {
                uid: 42,
                token: "fixture-ygdk".into(),
            })),
        ),
        (
            BusinessScope::HzCgyy,
            Some(BusinessMaterial::HzCgyy(HzCgyyToken("fixture-hzsm".into()))),
        ),
    ]
}

fn write_materials(path: &Path, saved_at: i64) {
    let cache = cache(path);
    let (generation, _) = cache.seeds(ACCOUNT, ConnectionMode::Direct, saved_at);
    cache
        .write(
            ACCOUNT,
            generation,
            ConnectionMode::Direct,
            materials(),
            saved_at,
            || true,
        )
        .unwrap();
    drop(cache);
}

#[test]
fn 重开旁车按账号和路线恢复对应材料() {
    let path = root("restore");
    write_materials(&path, NOW);
    let reopened = cache(&path);
    let (_, seeds) = reopened.seeds(ACCOUNT, ConnectionMode::Direct, NOW + 1);
    assert!(matches!(
        seeds[BusinessScope::Identity as usize].material,
        Some(BusinessMaterial::Identity(StudentKind::Graduate))
    ));
    assert!(matches!(
        seeds[BusinessScope::Campus as usize].material,
        Some(BusinessMaterial::Campus(CampusArea::Hangzhou))
    ));
    assert!(matches!(
        seeds[BusinessScope::Spoc as usize].material,
        Some(BusinessMaterial::Spoc(ref value)) if value.role == "01"
    ));
    assert!(matches!(
        seeds[BusinessScope::Ygdk as usize].material,
        Some(BusinessMaterial::Ygdk(ref value)) if value.uid == 42
    ));
    assert!(matches!(
        seeds[BusinessScope::HzCgyy as usize].material,
        Some(BusinessMaterial::HzCgyy(ref value)) if value.0 == "fixture-hzsm"
    ));
    let (_, other_route) = reopened.seeds(ACCOUNT, ConnectionMode::WebVpn, NOW + 1);
    assert!(other_route.iter().all(|seed| seed.material.is_none()));
    let (_, other_account) = reopened.seeds("fixture-other", ConnectionMode::Direct, NOW + 1);
    assert!(other_account.iter().all(|seed| seed.material.is_none()));
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 三种材料按各自期限读取() {
    let path = root("ttl");
    write_materials(&path, NOW);
    for (scope, ttl) in [
        (BusinessScope::HzCgyy, 2 * 60 * 60),
        (BusinessScope::Spoc, 3 * 60 * 60),
        (BusinessScope::Ygdk, 12 * 60 * 60),
        (BusinessScope::Identity, 7 * 24 * 60 * 60),
    ] {
        let reopened = cache(&path);
        let (_, seeds) = reopened.seeds(ACCOUNT, ConnectionMode::Direct, NOW + ttl);
        assert!(seeds[scope as usize].material.is_some());
        let (_, seeds) = reopened.seeds(ACCOUNT, ConnectionMode::Direct, NOW + ttl + 1);
        assert!(seeds[scope as usize].material.is_none());
    }
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 校区材料按七天期限读取() {
    let path = root("campus-ttl");
    write_materials(&path, NOW);
    let ttl = 7 * 24 * 60 * 60;
    let reopened = cache(&path);
    let (_, seeds) = reopened.seeds(ACCOUNT, ConnectionMode::Direct, NOW + ttl);
    assert!(seeds[BusinessScope::Campus as usize].material.is_some());
    let (_, seeds) = reopened.seeds(ACCOUNT, ConnectionMode::Direct, NOW + ttl + 1);
    assert!(seeds[BusinessScope::Campus as usize].material.is_none());
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 迟到拒绝只删除仍匹配的材料() {
    let path = root("reject");
    write_materials(&path, NOW);
    let reader = cache(&path);
    let (generation, seeds) = reader.seeds(ACCOUNT, ConnectionMode::Direct, NOW);
    let old_spoc = seeds[BusinessScope::Spoc as usize]
        .material
        .clone()
        .unwrap();
    let old_ygdk = seeds[BusinessScope::Ygdk as usize]
        .material
        .clone()
        .unwrap();
    let renewed_spoc = BusinessMaterial::Spoc(SpocCredential::new(
        "fixture-spoc-renewed".into(),
        "01".into(),
    ));
    let renewed_ygdk = BusinessMaterial::Ygdk(YgdkCredential {
        uid: 42,
        token: "fixture-ygdk-renewed".into(),
    });

    // 另一客户端更新同进程的 SPOC 条目；独立缓存实例更新磁盘上的阳光打卡条目。
    reader
        .write(
            ACCOUNT,
            generation,
            ConnectionMode::Direct,
            vec![(BusinessScope::Spoc, Some(renewed_spoc.clone()))],
            NOW + 1,
            || true,
        )
        .unwrap();
    reader.lock().writer.drain();
    let peer = cache(&path);
    let (peer_generation, _) = peer.seeds(ACCOUNT, ConnectionMode::Direct, NOW + 1);
    peer.write(
        ACCOUNT,
        peer_generation,
        ConnectionMode::Direct,
        vec![(BusinessScope::Ygdk, Some(renewed_ygdk.clone()))],
        NOW + 2,
        || true,
    )
    .unwrap();
    drop(peer);

    for (scope, rejected) in [
        (BusinessScope::Spoc, old_spoc),
        (BusinessScope::Ygdk, old_ygdk),
    ] {
        assert!(reader.reject(
            ACCOUNT,
            generation,
            ConnectionMode::Direct,
            scope,
            rejected,
            true
        ));
    }
    let (_, seeds) = reader.seeds(ACCOUNT, ConnectionMode::Direct, NOW + 3);
    assert!(
        seeds[BusinessScope::Spoc as usize]
            .material
            .as_ref()
            .is_some_and(|value| value.matches(&renewed_spoc))
    );
    assert!(
        seeds[BusinessScope::Ygdk as usize]
            .material
            .as_ref()
            .is_some_and(|material| material.matches(&renewed_ygdk))
    );
    drop(reader);

    let (_, seeds) = cache(&path).seeds(ACCOUNT, ConnectionMode::Direct, NOW + 3);
    for (scope, renewed) in [
        (BusinessScope::Spoc, renewed_spoc),
        (BusinessScope::Ygdk, renewed_ygdk),
    ] {
        assert!(
            seeds[scope as usize]
                .material
                .as_ref()
                .is_some_and(|value| value.matches(&renewed))
        );
    }
    assert!(seeds[BusinessScope::Identity as usize].material.is_some());
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 第二阶段整体清理删除新业务范围() {
    let path = root("clear");
    write_materials(&path, NOW);
    let cache = cache(&path);
    cache
        .invalidate(Invalidation::SameAccountLogin(ConnectionMode::Direct))
        .unwrap();
    let (_, seeds) = cache.seeds(ACCOUNT, ConnectionMode::Direct, NOW + 1);
    assert!(seeds.iter().all(|seed| seed.material.is_none()));
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 业务令牌调试输出隐藏() {
    let value =
        BusinessMaterial::Spoc(SpocCredential::new("spoc-debug-secret".into(), "01".into()));
    let ygdk = BusinessMaterial::Ygdk(YgdkCredential {
        uid: 42,
        token: "ygdk-debug-secret".into(),
    });
    let output = format!("{value:?} {ygdk:?}");
    assert!(!output.contains("spoc-debug-secret"));
    assert!(!output.contains("ygdk-debug-secret"));
}

#[test]
fn schema1按空缓存处理并由schema2写入覆盖() {
    let path = root("schema1");
    std::fs::write(
        path.join("business_session.json"),
        r#"{"schema":1,"account":"fixture-user","routes":{"direct":{},"webvpn":{}}}"#,
    )
    .unwrap();
    let cache = cache(&path);
    let (_, seeds) = cache.seeds(ACCOUNT, ConnectionMode::Direct, NOW);
    assert!(seeds.iter().all(|seed| seed.material.is_none()));
    let (generation, _) = cache.seeds(ACCOUNT, ConnectionMode::Direct, NOW);
    cache
        .write(
            ACCOUNT,
            generation,
            ConnectionMode::Direct,
            vec![(
                BusinessScope::Identity,
                Some(BusinessMaterial::Identity(StudentKind::Undergraduate)),
            )],
            NOW,
            || true,
        )
        .unwrap();
    drop(cache);
    let content = std::fs::read_to_string(path.join("business_session.json")).unwrap();
    assert!(content.contains(r#""schema":2"#));
    assert!(!content.contains(r#""schema":1"#));
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 无校区字段的旁车仍能恢复两个学段() {
    let path = root("previous-schema2");
    let store = FileSessionStore::new(&path).unwrap();
    let content = serde_json::json!({
        "schema": 2,
        "account": ACCOUNT,
        "routes": {
            "direct": {"identity": {"saved_at": NOW, "material": {"identity": "graduate"}}},
            "webvpn": {"identity": {"saved_at": NOW, "material": {"identity": "undergraduate"}}},
        },
    });
    std::fs::write(path.join("business_session.json"), content.to_string()).unwrap();
    let cache = BusinessSessionCache::new(&store);
    for (route, kind) in [
        (ConnectionMode::Direct, StudentKind::Graduate),
        (ConnectionMode::WebVpn, StudentKind::Undergraduate),
    ] {
        let (_, seeds) = cache.seeds(ACCOUNT, route, NOW);
        assert!(matches!(
            seeds[BusinessScope::Identity as usize].material,
            Some(BusinessMaterial::Identity(actual)) if actual == kind
        ));
        assert!(seeds[BusinessScope::Campus as usize].material.is_none());
    }
}

#[test]
fn 签到与博雅凭据不进入旁车或主会话() {
    use crate::internal::route_state::{BykcCredential, SigninCredential};

    use crate::runtime::ClientRuntime;
    use std::sync::Arc;

    use crate::facade::testing::PanicTransport;

    let path = root("excluded");
    let store = FileSessionStore::new(&path).unwrap();
    let mut main =
        ClientRuntime::new(ConnectionMode::Direct, PanicTransport, store.clone()).unwrap();
    main.refresh_authentication(&mut || {}).unwrap();
    let saved_session = std::fs::read(store.path()).unwrap();
    main.remember_account_name(Some(ACCOUNT));
    *main.shared.business_sessions.write().unwrap() =
        Some(Arc::new(BusinessSessionCache::new(&store)));

    let state = main.feature_state();
    assert!(state.bykc.store_credential(
        state.bykc.generation(),
        BykcCredential {
            token: "fixture-by-kc".into(),
        }
    ));
    assert!(state.signin.store_credential(
        state.signin.generation(),
        SigninCredential {
            user_id: "fixture-i-class-user".into(),
            session_id: "fixture-i-class-session".into()
        },
    ));
    state.seed_academic_identity(Some(StudentKind::Undergraduate));
    main.persist_business_session();
    main.shared
        .business_sessions
        .read()
        .unwrap()
        .as_ref()
        .unwrap()
        .wait_for_pending_writes();
    drop(main);

    let content = std::fs::read_to_string(path.join("business_session.json")).unwrap();
    let document: serde_json::Value = serde_json::from_str(&content).unwrap();
    let entries = document["routes"]["direct"].as_object().unwrap();
    assert_eq!(entries.len(), 1);
    assert!(entries.contains_key("identity"));
    for excluded in [
        "fixture-by-kc",
        "fixture-i-class-user",
        "fixture-i-class-session",
    ] {
        assert!(!content.contains(excluded));
    }
    assert_eq!(std::fs::read(store.path()).unwrap(), saved_session);
    std::fs::remove_dir_all(path).unwrap();
}

fn synthetic_spoc_jwt(exp: i64) -> String {
    use base64::Engine as _;
    use flate2::{Compression, write::ZlibEncoder};
    use std::io::Write as _;

    let header =
        base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(br#"{"alg":"HS256","zip":"DEF"}"#);
    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::default());
    encoder
        .write_all(format!(r#"{{"iat":{},"exp":{}}}"#, exp - 18000, exp).as_bytes())
        .unwrap();
    let payload =
        base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(encoder.finish().unwrap());
    format!("{header}.{payload}.synthetic-sig")
}

#[test]
fn 内存过期凭据不会被其他请求续期写回旁车() {
    use crate::facade::testing::PanicTransport;
    use crate::runtime::ClientRuntime;
    use std::sync::atomic::{AtomicU64, Ordering};
    use std::time::{Duration, UNIX_EPOCH};

    let path = root("no-zombie-renewal");
    let store = FileSessionStore::new(&path).unwrap();
    let clock_secs = Arc::new(AtomicU64::new(NOW.cast_unsigned()));
    let mut main =
        ClientRuntime::new(ConnectionMode::Direct, PanicTransport, store.clone()).unwrap();
    {
        let clock = Arc::clone(&clock_secs);
        *main.shared.clock.write().unwrap() =
            Arc::new(move || UNIX_EPOCH + Duration::from_secs(clock.load(Ordering::Acquire)));
    }
    main.refresh_authentication(&mut || {}).unwrap();
    main.remember_account_name(Some(ACCOUNT));
    let shared_cache = Arc::new(BusinessSessionCache::new(&store));
    *main.shared.business_sessions.write().unwrap() = Some(Arc::clone(&shared_cache));

    let state = main.feature_state();
    let spoc_ttl = BusinessScope::Spoc.ttl_seconds().unwrap();
    let ygdk_ttl = BusinessScope::Ygdk.ttl_seconds().unwrap();
    assert!(state.spoc.store_credential_with_lease(
        state.spoc.generation(),
        SpocCredential::new("fixture-spoc".into(), "01".into()),
        NOW,
        NOW + spoc_ttl,
    ));
    assert!(state.ygdk.store_credential_with_lease(
        state.ygdk.generation(),
        YgdkCredential {
            uid: 42,
            token: "fixture-ygdk".into(),
        },
        NOW,
        NOW + ygdk_ttl,
    ));
    main.persist_business_session();
    shared_cache.wait_for_pending_writes();

    // 推进时钟超过 SPOC 3 小时 TTL，模拟其他无关请求成功后再次触发全量 persist。
    let after_spoc_expiry = NOW + spoc_ttl + 10;
    clock_secs.store(after_spoc_expiry.cast_unsigned(), Ordering::Release);
    state.seed_academic_identity_at(Some(StudentKind::Undergraduate), Some(after_spoc_expiry));
    main.persist_business_session();
    shared_cache.wait_for_pending_writes();

    assert!(state.spoc.credential_at(after_spoc_expiry).is_none());
    let (_, seeds) = shared_cache.seeds(ACCOUNT, ConnectionMode::Direct, after_spoc_expiry);
    assert!(seeds[BusinessScope::Spoc as usize].material.is_none());
    assert!(seeds[BusinessScope::Ygdk as usize].material.is_some());
    assert_eq!(seeds[BusinessScope::Ygdk as usize].saved_at, NOW);

    let content = std::fs::read_to_string(path.join("business_session.json")).unwrap();
    let document: serde_json::Value = serde_json::from_str(&content).unwrap();
    let direct = &document["routes"]["direct"];
    assert_eq!(direct["spoc"]["saved_at"].as_i64(), Some(NOW));
    assert_eq!(direct["ygdk"]["saved_at"].as_i64(), Some(NOW));
    assert_eq!(
        direct["identity"]["saved_at"].as_i64(),
        Some(after_spoc_expiry)
    );
    std::fs::remove_dir_all(path).unwrap();
}

#[test]
fn 已过期的spoc_jwt即使旁车保存时间未过期也立即失效() {
    let path = root("expired-spoc-jwt");
    for (exp, expected_valid) in [(NOW - 10, false), (NOW + 60, false), (NOW + 18000, true)] {
        let store_cache = cache(&path);
        let (stamp, _) = store_cache.seeds(ACCOUNT, ConnectionMode::Direct, NOW);
        store_cache
            .write(
                ACCOUNT,
                stamp,
                ConnectionMode::Direct,
                vec![(
                    BusinessScope::Spoc,
                    Some(BusinessMaterial::Spoc(SpocCredential::new(
                        synthetic_spoc_jwt(exp),
                        "01".into(),
                    ))),
                )],
                NOW,
                || true,
            )
            .unwrap();
        drop(store_cache);

        let reopened = cache(&path);
        let (_, seeds) = reopened.seeds(ACCOUNT, ConnectionMode::Direct, NOW);
        assert_eq!(
            seeds[BusinessScope::Spoc as usize].material.is_some(),
            expected_valid,
            "exp={exp} 的有效性不符合预期"
        );
    }
    std::fs::remove_dir_all(path).unwrap();
}
#[test]
fn 未来时间戳使内存种子失效() {
    let path = root("future");
    write_materials(&path, NOW);
    let reader = cache(&path);
    assert!(
        reader.seeds(ACCOUNT, ConnectionMode::Direct, NOW).1[BusinessScope::Spoc as usize]
            .material
            .is_some()
    );
    for now in [NOW - 1, NOW] {
        let (_, seeds) = reader.seeds(ACCOUNT, ConnectionMode::Direct, now);
        assert!(seeds.iter().all(|seed| seed.material.is_none()));
    }
    std::fs::remove_dir_all(path).unwrap();
}
#[test]
fn 杭州空间预约令牌调试输出不含令牌() {
    let material = BusinessMaterial::HzCgyy(HzCgyyToken("fixture-hzsm-secret".into()));
    let text = format!("{material:?}");
    assert!(!text.contains("fixture-hzsm-secret"), "{text}");
}
use crate::auth::AuthWorkflow;
use crate::domain::{LoginInput, SecretValue};
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::runtime::ClientRuntime;
use crate::session::DualSessionCoordinator;
use std::sync::Arc;

#[derive(Clone)]
struct Sso {
    account: &'static str,
    replace_on_logout: Option<Arc<dyn Fn() -> crate::error::Result<()> + Send + Sync>>,
    interactive_pending: bool,
    session_expired: bool,
    reject_spoc: bool,
    logout_entered: Option<Arc<tokio::sync::Notify>>,
}

#[async_trait::async_trait]
impl HttpTransport for Sso {
    async fn execute(&self, request: HttpRequest) -> crate::error::Result<HttpResponse> {
        let url = crate::connection::from_webvpn_url(&request.url).unwrap();
        if self.reject_spoc {
            use crate::features::spoc::{CAS_URL, CURRENT_TERM_URL};
            if url == CURRENT_TERM_URL {
                assert_eq!(
                    request.headers.get("Token").map(String::as_str),
                    Some("Inco-fixture-spoc")
                );
                return Ok(HttpResponse::new(401, request.url, Vec::new()));
            }
            if url == CAS_URL {
                return Ok(HttpResponse::new(503, request.url, Vec::new()));
            }
        }
        if url.ends_with("/logout") {
            if let Some(entered) = &self.logout_entered {
                entered.notify_one();
                std::future::pending::<()>().await;
            }
            if let Some(replace) = &self.replace_on_logout {
                replace()?;
            }
            return Ok(HttpResponse::new(200, request.url, Vec::new()));
        }
        if url == "https://d.buaa.edu.cn/" {
            return Ok(HttpResponse::new(200, request.url, Vec::new()));
        }
        if self.interactive_pending && url == crate::upstream::SSO_LOGIN_URL {
            return Ok(HttpResponse::new(
                200,
                request.url,
                br#"<input name="execution" value="fixture-flow">"#.to_vec(),
            ));
        }
        if url == crate::upstream::SSO_LOGIN_URL || url.contains("/login?") {
            let mut response = HttpResponse::new(302, &request.url, Vec::new());
            let target = if url.contains("cas_login%3Dtrue") {
                "https://d.buaa.edu.cn/".into()
            } else {
                let target = "https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp&ticket=ST-fixture";
                if url == request.url {
                    target.into()
                } else {
                    crate::connection::to_webvpn_url(target).unwrap()
                }
            };
            response.headers.insert("Location".into(), vec![target]);
            return Ok(response);
        }
        assert!(url.contains("/serviceValidate?"), "收到未登记的合成请求");
        if self.session_expired {
            return Ok(HttpResponse::new(401, request.url, Vec::new()));
        }
        let account = self.account;
        let body =
            format!(r#"{{"user":"{account}","attributes":{{"employeeNumber":["{account}"]}}}}"#);
        let mut response = HttpResponse::new(200, request.url, body.into_bytes());
        response.headers.insert(
            "Set-Cookie".into(),
            vec!["fixture_sso=refreshed; Path=/; Secure".into()],
        );
        Ok(response)
    }
}

fn transport(account: &'static str) -> Sso {
    Sso {
        account,
        replace_on_logout: None,
        interactive_pending: false,
        session_expired: false,
        reject_spoc: false,
        logout_entered: None,
    }
}

fn main_runtime_with_cache(
    store: &FileSessionStore,
    account: &'static str,
    cache: Arc<BusinessSessionCache>,
) -> ClientRuntime {
    let sessions = DualSessionCoordinator::new(store.clone())
        .unwrap()
        .with_business_cache(&cache);
    let mode = ConnectionMode::Direct;
    let http: Arc<dyn HttpTransport> = Arc::new(transport(account));
    let hub = Arc::new(crate::transport::TransportHub::from_transports(
        http.clone(),
        http.clone(),
        http,
    ));
    let state = crate::runtime::RouteSessionState::from_versioned(
        mode,
        hub,
        sessions.route_store(mode),
        Arc::new(std::time::SystemTime::now),
    )
    .unwrap();
    let runtime = ClientRuntime::from_route_state(
        Arc::new(state),
        crate::transport::RequestContext::for_read(false),
    );
    *runtime.shared.business_sessions.write().unwrap() = Some(cache);
    runtime
}

fn document(path: &Path) -> serde_json::Value {
    serde_json::from_slice(&std::fs::read(path.join("business_session.json")).unwrap()).unwrap()
}

fn material(cache: &BusinessSessionCache, route: ConnectionMode) -> Option<BusinessMaterial> {
    cache.seeds(ACCOUNT, route, NOW).1[BusinessScope::Spoc as usize]
        .material
        .clone()
}

#[cfg(feature = "test-support")]
fn write_route(cache: &BusinessSessionCache, route: ConnectionMode) {
    let (stamp, _) = cache.seeds(ACCOUNT, route, NOW);
    cache
        .write(ACCOUNT, stamp, route, materials(), NOW, || true)
        .unwrap();
    cache.lock().writer.drain();
}

#[derive(Clone, Copy, Debug)]
enum Event {
    Save,
    Login,
    ChangeAccount,
    Revoke,
    SsoRevoked,
}

async fn revoke_via_sso(store: &FileSessionStore) {
    let route = ConnectionMode::Direct;
    let mut runtime = ClientRuntime::new(
        route,
        Sso {
            session_expired: true,
            ..transport(ACCOUNT)
        },
        store.clone(),
    )
    .unwrap();
    let error = crate::auth::sso_identity::validate_status(&mut runtime, &mut || {})
        .await
        .unwrap_err();
    assert_eq!(error.code, crate::error::ErrorCode::AuthenticationRequired);
    let slots = store.load_dual().unwrap().unwrap();
    assert!(slots.direct.is_none() && slots.webvpn.is_some());
}

async fn after_precheck(event: Event, route: ConnectionMode, tombstone: bool, accepted: bool) {
    let path = root("after-precheck");
    let store = FileSessionStore::new(&path).unwrap();
    let slot = crate::session::RouteSessionSnapshot {
        cookies: Vec::new(),
        authenticated_at: NOW,
        last_activity: NOW,
    };
    store
        .save_dual(&crate::session::DualSessionSnapshot::new(
            Some(slot.clone()),
            matches!(event, Event::SsoRevoked).then_some(slot),
        ))
        .unwrap();
    let sessions = DualSessionCoordinator::new(store.clone()).unwrap();
    let revision = store.load_dual_versioned().unwrap().revision;
    let route_store = sessions.route_store(route);
    let a = cache(&path);
    let b = Arc::new(cache(&path));
    if tombstone {
        b.invalidate(Invalidation::RevokeAll).unwrap();
        assert!(document(&path)["account"].is_null());
    } else {
        assert!(!path.join("business_session.json").exists());
    }
    let (stamp, _) = a.seeds(ACCOUNT, route, NOW);
    let (wait, resume) = pause_file_job(&a);
    a.write_after_revision_check(
        ACCOUNT,
        stamp,
        route,
        materials()
            .into_iter()
            .map(|(scope, material)| (scope, material.map(|item| (item, NOW))))
            .collect(),
        (
            true,
            move || route_store.revision_matches_for_cache(revision).unwrap(),
            || true,
            None,
        ),
    )
    .unwrap();
    wait_for_file_job(&wait);

    let account = if matches!(event, Event::ChangeAccount) {
        "fixture-other"
    } else {
        ACCOUNT
    };
    let mut second = main_runtime_with_cache(&store, account, Arc::clone(&b));
    if !matches!(event, Event::ChangeAccount) {
        second.remember_account_name(Some(ACCOUNT));
    }
    match event {
        Event::Save => {
            crate::auth::sso_identity::validate_status(&mut second, &mut || {})
                .await
                .unwrap();
        }
        Event::Login | Event::ChangeAccount => {
            let mut auth = AuthWorkflow::default();
            assert_eq!(
                auth.login_automatically(
                    &mut second,
                    LoginInput {
                        username: account.into(),
                        password: SecretValue::new("fixture-input")
                    }
                )
                .await
                .unwrap()
                .school_id
                .as_deref(),
                Some(account)
            );
        }
        Event::Revoke => b.invalidate(Invalidation::RevokeAll).unwrap(),
        Event::SsoRevoked => revoke_via_sso(&store).await,
    }
    if !matches!(event, Event::Revoke) {
        assert!(store.load_dual_versioned().unwrap().revision > revision);
    }
    drop(resume);
    a.lock().writer.drain();
    assert_eq!(
        material(&cache(&path), route).is_some(),
        accepted,
        "{event:?}/{route:?}：清理前的任务处理错误"
    );
    assert!(!sessions.is_conflicted());
    std::fs::remove_dir_all(path).unwrap();
}

#[tokio::test]
async fn 外部同账号核验只保存主会话不阻止已预检写回() {
    after_precheck(Event::Save, ConnectionMode::Direct, false, true).await;
}

#[tokio::test]
async fn 同账号单路线登录只拦目标路线的在途写回() {
    after_precheck(Event::Login, ConnectionMode::Direct, true, false).await;
    after_precheck(Event::Login, ConnectionMode::WebVpn, true, true).await;
}

#[tokio::test]
async fn 先前账号未知时换号拦两条路线含无文件及墓碑() {
    for tombstone in [false, true] {
        for route in [ConnectionMode::WebVpn, ConnectionMode::Direct] {
            after_precheck(Event::ChangeAccount, route, tombstone, false).await;
        }
    }
}

#[tokio::test]
async fn 全量清理拦两条路线的在途写回() {
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        after_precheck(Event::Revoke, route, false, false).await;
    }
}

#[tokio::test]
async fn sso撤销只阻止该路线已通过预检的写回() {
    after_precheck(Event::SsoRevoked, ConnectionMode::WebVpn, true, true).await;
    after_precheck(Event::SsoRevoked, ConnectionMode::Direct, true, false).await;
}

#[cfg(feature = "test-support")]
mod accounts {
    use super::*;
    use crate::facade::UbaaClient;

    fn client(store: &FileSessionStore, mock: Sso) -> UbaaClient {
        UbaaClient::with_transports(mock.clone(), mock, store.clone()).unwrap()
    }

    fn signed_in(path: &Path) -> FileSessionStore {
        let store = FileSessionStore::new(path).unwrap();
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            let mut runtime = ClientRuntime::new(route, transport(ACCOUNT), store.clone()).unwrap();
            runtime.refresh_authentication(&mut || {}).unwrap();
        }
        store
    }

    #[tokio::test]
    async fn 首个远端注销请求处取消时墓碑已生效() {
        let path = root("logout-cancel");
        let store = signed_in(&path);
        let b = cache(&path);
        write_route(&b, ConnectionMode::Direct);
        write_route(&b, ConnectionMode::WebVpn);
        let before = document(&path);
        let entered = Arc::new(tokio::sync::Notify::new());
        let a = client(
            &store,
            Sso {
                logout_entered: Some(Arc::clone(&entered)),
                ..transport(ACCOUNT)
            },
        );
        {
            a.runtime_for(ConnectionMode::Direct)
                .set_scoped_cookie(
                    "fixture=logout; Path=/; Secure",
                    crate::upstream::SSO_LOGOUT_URL,
                )
                .unwrap();
            let request = std::pin::pin!(a.logout_and_wait());
            tokio::select! {
                result = request => panic!("注销不应先结束：{result:?}"),
                result = tokio::time::timeout(crate::facade::testing::TEST_HANG_TIMEOUT, entered.notified()) => result.unwrap(),
            }
        }
        let after = document(&path);
        assert!(after["account"].is_null() && after["routes"].is_null());
        for route in ["direct", "webvpn"] {
            assert_ne!(after["clear_nonces"][route], before["clear_nonces"][route]);
        }
        std::fs::remove_dir_all(path).unwrap();
    }
    pub(super) fn prepared(path: &Path) -> (FileSessionStore, BusinessSessionCache) {
        let store = signed_in(path);
        let observer = cache(path);
        observer.invalidate(Invalidation::RevokeAll).unwrap();
        for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
            write_route(&observer, route);
        }
        (store, observer)
    }
    fn input() -> LoginInput {
        LoginInput {
            username: ACCOUNT.into(),
            password: SecretValue::new("fixture-password"),
        }
    }
    #[tokio::test]
    async fn 同账号补登冷启动网关保留直连持久业务材料() {
        let path = root("same-account-second-route");
        let store = signed_in(&path);
        let client = client(&store, transport(ACCOUNT));
        client
            .login_required_route(ConnectionMode::Direct, input())
            .await
            .unwrap();
        let cache = cache(&path);
        write_route(&cache, ConnectionMode::Direct);
        assert!(material(&cache, ConnectionMode::Direct).is_some());
        let before = document(&path);
        client
            .login_required_route(ConnectionMode::WebVpn, input())
            .await
            .unwrap();
        assert!(material(&cache, ConnectionMode::Direct).is_some());
        let after = document(&path);
        assert_eq!(
            after["clear_nonces"]["direct"],
            before["clear_nonces"]["direct"]
        );
        assert_eq!(
            client.active_routes(),
            [ConnectionMode::Direct, ConnectionMode::WebVpn]
        );
    }
    use crate::session::file_store::try_file_lock;
    use std::{fs::OpenOptions, sync::mpsc, time::Duration};

    fn assert_main_session_locked(path: &Path) {
        let probe = OpenOptions::new()
            .read(true)
            .write(true)
            .open(path.join(".session.lock"))
            .unwrap();
        assert!(
            !try_file_lock(&probe).expect("无法非阻塞探测主会话锁"),
            "旁车轮换入口未持有主会话锁"
        );
    }
    #[tokio::test]
    async fn 轮换完成前另一实例看不到新主会话() {
        let path = root("revoke-before-main-session-publish");
        let (store, cache) = prepared(&path);
        let cache = Arc::new(cache);
        let mut runtime = main_runtime_with_cache(&store, ACCOUNT, Arc::clone(&cache));
        let (arrived, wait) = mpsc::channel();
        let (resume, paused) = mpsc::channel();
        cache.lock().before_revocation = Some(Box::new(move || {
            arrived.send(()).unwrap();
            let _ = paused.recv();
        }));
        let session_file = path.join("session.json");
        let before = std::fs::read(&session_file).unwrap();
        let old_revision = store.load_dual_versioned().unwrap().revision;
        let observing_path = path.to_path_buf();
        let observer = std::thread::spawn(move || {
            wait.recv_timeout(Duration::from_secs(5)).unwrap();
            let visible = std::fs::read(&session_file).unwrap();
            assert_main_session_locked(&observing_path);
            resume.send(()).unwrap();
            let other = FileSessionStore::new(observing_path).unwrap();
            (visible, other.load_dual_versioned().unwrap().revision)
        });
        let mut auth = AuthWorkflow::default();
        auth.prepare_login(&mut runtime).await.unwrap();
        let (visible, observed_revision) = observer.join().unwrap();
        assert!(visible == before, "旁车轮换前已发布新主会话");
        assert!(observed_revision > old_revision);
        assert!(material(&cache, ConnectionMode::Direct).is_none());
        std::fs::remove_dir_all(path).unwrap();
    }

    #[tokio::test]
    async fn 无快照登录准备遇到修订冲突时旁车字节不变() {
        let path = root("revoke-without-snapshot-conflict");
        let (store, owner) = prepared(&path);
        let owner = Arc::new(owner);
        let mut runtime = main_runtime_with_cache(&store, ACCOUNT, Arc::clone(&owner));
        AuthWorkflow::default()
            .prepare_login(&mut runtime)
            .await
            .unwrap();
        let other = FileSessionStore::new(&path).unwrap();
        let old_revision = other.load_dual_versioned().unwrap().revision;
        let probe_path = path.to_path_buf();
        let (arrived, wait) = mpsc::channel();
        owner.lock().before_revocation = Some(Box::new(move || {
            assert_main_session_locked(&probe_path);
            arrived.send(()).unwrap();
        }));
        AuthWorkflow::default()
            .prepare_login(&mut runtime)
            .await
            .unwrap();
        wait.try_recv().expect("无快照登录准备未进入旁车轮换");
        assert_eq!(other.load_dual_versioned().unwrap().revision, old_revision);

        let new_owner_path = path.to_path_buf();
        let (published, new_sidecar) = mpsc::channel();
        *runtime.shared.before_login_revocation.lock().unwrap() = Some(Box::new(move || {
            let snapshot = other.load_dual_versioned().unwrap().snapshot.unwrap();
            other.save_dual(&snapshot).unwrap();
            let new_owner = cache(&new_owner_path);
            new_owner.invalidate(Invalidation::RevokeAll).unwrap();
            write_route(&new_owner, ConnectionMode::Direct);
            published
                .send(std::fs::read(new_owner_path.join("business_session.json")).unwrap())
                .unwrap();
        }));
        let result = AuthWorkflow::default().prepare_login(&mut runtime).await;
        let expected = new_sidecar.recv_timeout(Duration::from_secs(1)).unwrap();
        assert!(std::fs::read(path.join("business_session.json")).unwrap() == expected);
        assert!(result.unwrap_err().is_session_conflict());
        assert_eq!(
            store.load_dual_versioned().unwrap().revision,
            old_revision + 1
        );
        std::fs::remove_dir_all(path).unwrap();
    }
}

#[test]
fn 令牌续期写回后旧版本的拒绝不能清除新租期() {
    let path = root("lease-renewal");
    let store = FileSessionStore::new(&path).unwrap();
    let route = ConnectionMode::Direct;
    let scope = BusinessScope::Ygdk;
    let cache_handle = Arc::new(BusinessSessionCache::new(&store));
    let mut runtime =
        ClientRuntime::new(route, crate::facade::testing::PanicTransport, store).unwrap();
    runtime.refresh_authentication(&mut || {}).unwrap();
    runtime.remember_account_name(Some(ACCOUNT));
    *runtime.shared.business_sessions.write().unwrap() = Some(cache_handle.clone());
    let now = crate::runtime::now_seconds_at(runtime.now()).unwrap();
    let state = runtime.feature_state();
    let credential = YgdkCredential {
        uid: 42,
        token: "fixture".into(),
    };
    let save = |runtime: &mut ClientRuntime, issued_at| {
        assert!(state.ygdk.store_credential_with_lease(
            state.ygdk.generation(),
            credential.clone(),
            issued_at,
            issued_at + scope.ttl_seconds().unwrap()
        ));
        runtime.persist_business_session();
        cache_handle.wait_for_pending_writes();
    };
    save(&mut runtime, now - 1);
    let old = runtime.business_rejection_stamp().unwrap();
    save(&mut runtime, now);
    let rejected = BusinessMaterial::Ygdk(credential.clone());
    runtime.reject_business_material(Some(old), scope, rejected.clone());
    cache_handle.wait_for_pending_writes();
    let (current, seeds) = cache_handle.seeds(ACCOUNT, route, now);
    assert_eq!(seeds[scope as usize].saved_at, now);
    assert!(
        cache(&path).seeds(ACCOUNT, route, now).1[scope as usize]
            .material
            .is_some()
    );
    let peer = cache(&path);
    let (peer_stamp, _) = peer.seeds(ACCOUNT, route, now);
    peer.write(
        ACCOUNT,
        peer_stamp,
        route,
        vec![(
            BusinessScope::Identity,
            Some(BusinessMaterial::Identity(StudentKind::Undergraduate)),
        )],
        now,
        || true,
    )
    .unwrap();
    peer.wait_for_pending_writes();
    let _ = cache_handle.seeds(ACCOUNT, route, now);
    assert!(cache_handle.reject(ACCOUNT, current, route, scope, rejected, true));
    cache_handle.wait_for_pending_writes();
    assert!(
        cache(&path).seeds(ACCOUNT, route, now).1[scope as usize]
            .material
            .is_none()
    );
}
