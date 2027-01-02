use super::{BusinessMaterial, BusinessScope, HzCgyyToken, Invalidation, SessionCoordinator};
use crate::domain::{CampusArea, ConnectionMode};
use crate::internal::route_state::{SpocCredential, StudentKind, YgdkCredential};
use crate::session::EncryptedFileSessionStore;
use std::path::Path;

const ACCOUNT: &str = "fixture-user";
const NOW: i64 = 1_700_000_000;

fn root(name: &str) -> ubaa_test_support::TestTempDir {
    ubaa_test_support::test_temp_dir(name).unwrap()
}

fn cache(path: &Path) -> SessionCoordinator {
    SessionCoordinator::new(std::sync::Arc::new(
        EncryptedFileSessionStore::fixture(path).unwrap(),
    ))
    .unwrap()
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
        .write_business(
            ACCOUNT,
            generation,
            ConnectionMode::Direct,
            materials()
                .into_iter()
                .map(|(scope, v)| (scope, v.map(|m| (m, saved_at))))
                .collect(),
            None,
        )
        .unwrap();
    drop(cache);
}

#[test]
fn 重开会话按账号和路线恢复对应材料() {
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
fn 单路线撤销清除该路线的业务范围() {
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
fn 签到与博雅凭据不进入会话或主会话() {
    use crate::internal::route_state::{BykcCredential, SigninCredential};

    use crate::runtime::ClientRuntime;

    use crate::facade::testing::PanicTransport;

    let path = root("excluded");
    let store = EncryptedFileSessionStore::fixture(&path).unwrap();
    let mut main =
        ClientRuntime::new(ConnectionMode::Direct, PanicTransport, store.clone()).unwrap();
    main.refresh_authentication(&mut || {}).unwrap();

    main.remember_account_name(Some(ACCOUNT));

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
    let reopened = cache(&path);
    let (_, seeds) = reopened.seeds(
        ACCOUNT,
        ConnectionMode::Direct,
        crate::runtime::now_seconds_at(main.now()).unwrap(),
    );
    assert_eq!(seeds.iter().filter(|s| s.material.is_some()).count(), 1);
    let content = serde_json::to_string(&reopened.lock().unwrap().snapshot).unwrap();
    for excluded in [
        "fixture-by-kc",
        "fixture-i-class-user",
        "fixture-i-class-session",
    ] {
        assert!(!content.contains(excluded));
    }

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
fn 已过期的spoc_jwt即使会话保存时间未过期也立即失效() {
    let path = root("expired-spoc-jwt");
    for (exp, expected_valid) in [(NOW - 10, false), (NOW + 60, false), (NOW + 18000, true)] {
        let store_cache = cache(&path);
        let (stamp, _) = store_cache.seeds(ACCOUNT, ConnectionMode::Direct, NOW);
        store_cache
            .write_business(
                ACCOUNT,
                stamp,
                ConnectionMode::Direct,
                vec![(
                    BusinessScope::Spoc,
                    Some((
                        BusinessMaterial::Spoc(SpocCredential::new(
                            synthetic_spoc_jwt(exp),
                            "01".into(),
                        )),
                        NOW,
                    )),
                )],
                None,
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
