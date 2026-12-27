use crate::facade::testing::FnTransport;
use std::sync::atomic::AtomicU64;
use std::time::Duration;

use super::*;
use crate::auth::sso_identity;
use crate::session::{DualSessionCoordinator, FileSessionStore, StoredCookie};

struct SharedProfile(std::path::PathBuf);

impl SharedProfile {
    fn new(max_age: Option<i64>) -> Self {
        let root = Self(
            std::env::temp_dir().join(format!("ubaa-shared-profile-{}", uuid::Uuid::new_v4())),
        );
        let coordinator = DualSessionCoordinator::new(root.store()).unwrap();
        let route = coordinator.route_store(ConnectionMode::Direct);
        route
            .compare_exchange(
                0,
                Some(&crate::session::RouteSessionSnapshot {
                    cookies: vec![StoredCookie {
                        max_age,
                        ..StoredCookie::fixture("SESSION", "fixture")
                    }],
                    authenticated_at: 1_000,
                    last_activity: 1_010,
                }),
            )
            .unwrap();
        root
    }

    fn store(&self) -> FileSessionStore {
        FileSessionStore::new(&self.0).unwrap()
    }

    fn client(
        &self,
        time: &Arc<AtomicU64>,
        cookie: Option<&'static str>,
    ) -> (DualSessionCoordinator, ClientRuntime) {
        let coordinator = DualSessionCoordinator::new(self.store()).unwrap();
        let mode = ConnectionMode::Direct;
        let coordinated = coordinator.route_store(mode);
        let time = Arc::clone(time);
        let transport: Arc<dyn HttpTransport> = Arc::new(identity_transport(cookie));
        let hub = Arc::new(TransportHub::from_transports(
            transport.clone(),
            transport.clone(),
            transport,
        ));
        let state = RouteSessionState::from_versioned(
            mode,
            hub,
            coordinated,
            Arc::new(move || UNIX_EPOCH + Duration::from_secs(time.load(Ordering::Relaxed))),
        )
        .unwrap();
        let runtime =
            ClientRuntime::from_route_state(Arc::new(state), RequestContext::for_read(false));
        (coordinator, runtime)
    }
}

impl Drop for SharedProfile {
    fn drop(&mut self) {
        let _ = std::fs::remove_dir_all(&self.0);
    }
}

fn identity_transport(cookie: Option<&'static str>) -> impl HttpTransport + Clone {
    FnTransport(move |request: HttpRequest| {
        if request.url.starts_with("https://sso.buaa.edu.cn/login?") {
            let mut response = HttpResponse::new(302, request.url, Vec::new());
            response.headers.insert("Location".into(), vec!["https://byxt.buaa.edu.cn/jwapp/sys/homeapp/index.do?contextPath=/jwapp&ticket=fixture".into()]);
            if let Some(cookie) = cookie {
                response
                    .headers
                    .insert("Set-Cookie".into(), vec![cookie.into()]);
            }
            return Ok(response);
        }
        assert!(
            request
                .url
                .starts_with("https://sso.buaa.edu.cn/serviceValidate?")
        );
        Ok(HttpResponse::new(
            200,
            request.url,
            br#"{"user":"fixture","attributes":{"employeeNumber":["fixture"]}}"#.to_vec(),
        ))
    })
}

#[tokio::test]
async fn shared_profile_cookie_unchanged_read_keeps_other_client_current() {
    for cookie in [None, Some("SESSION=fixture; Path=/; Secure")] {
        let profile = SharedProfile::new(None);
        let now = Arc::new(AtomicU64::new(1_011));
        let (first, reader_a) = profile.client(&now, None);
        let (_, mut reader_b) = profile.client(&now, cookie);

        let status = sso_identity::validate_status(&mut reader_b, &mut || {})
            .await
            .unwrap();

        reader_a
            .ensure_session_revision()
            .expect("无变化的只读校验不应使另一实例失去会话所有权");
        assert!(!first.is_conflicted());
        assert_eq!(status.last_activity, 1_011);
        assert_eq!(
            reader_b.shared.meta.read().unwrap().last_activity,
            Some(1_011)
        );
        assert_eq!(
            profile
                .store()
                .load_dual_versioned()
                .unwrap()
                .snapshot
                .unwrap()
                .sessions
                .direct
                .unwrap()
                .last_activity,
            1_010
        );
    }
}

#[tokio::test]
async fn shared_profile_cookie_change_keeps_external_conflict_terminal() {
    for (header, expected_value, max_age) in [
        ("SESSION=changed; Path=/; Secure", "changed", None),
        (
            "SESSION=fixture; Path=/; Secure; Max-Age=120",
            "fixture",
            Some(120),
        ),
    ] {
        let profile = SharedProfile::new(max_age);
        let now = Arc::new(AtomicU64::new(1_011));
        let (first, mut reader_a) = profile.client(&now, None);
        let (_, mut reader_b) = profile.client(&now, Some(header));
        let before = profile.store().load_dual_versioned().unwrap().revision;

        sso_identity::validate_status(&mut reader_b, &mut || {})
            .await
            .unwrap();

        let persisted = profile.store().load_dual_versioned().unwrap();
        assert_eq!(persisted.revision, before + 1);
        let snapshot = persisted.snapshot.unwrap().sessions.direct.unwrap();
        assert_eq!(
            (
                snapshot.cookies[0].value.as_str(),
                snapshot.cookies[0].max_age
            ),
            (expected_value, max_age)
        );
        assert_eq!(snapshot.cookies[0].created_at, 1_011);
        let mut cleared = false;
        let error = sso_identity::validate_status(&mut reader_a, &mut || cleared = true)
            .await
            .unwrap_err();
        assert!(error.is_session_conflict());
        assert!(cleared);
        assert!(!reader_a.has_local_session());
        assert_eq!(
            reader_a.ensure_session_revision().unwrap_err().code,
            ErrorCode::InternalError
        );
        assert!(first.is_conflicted());
        let _ = reader_a.clear_with(|| {});
        assert_eq!(
            profile.store().load_dual_versioned().unwrap().revision,
            before + 1
        );
    }
}

#[tokio::test]
async fn shared_profile_activity_is_saved_at_interval_since_last_write() {
    let profile = SharedProfile::new(None);
    let now = Arc::new(AtomicU64::new(1_069));
    let (_, mut reader) = profile.client(&now, None);
    let before = profile.store().load_dual_versioned().unwrap();

    sso_identity::validate_status(&mut reader, &mut || {})
        .await
        .unwrap();
    assert_eq!(
        profile.store().load_dual_versioned().unwrap().revision,
        before.revision
    );

    now.store(1_070, Ordering::Relaxed);
    sso_identity::validate_status(&mut reader, &mut || {})
        .await
        .unwrap();
    let persisted = profile.store().load_dual_versioned().unwrap();
    assert_eq!(persisted.revision, before.revision + 1);
    assert_eq!(
        persisted
            .snapshot
            .unwrap()
            .sessions
            .direct
            .unwrap()
            .last_activity,
        1_070
    );
}

#[tokio::test]
async fn 旧会话修订清理不清除新认证槽位() {
    let profile = SharedProfile::new(None);
    let (_, mut runtime) = profile.client(&Arc::new(AtomicU64::new(1_010)), None);
    let old_session = runtime.session_stamp();
    runtime.renew_authentication_generation();
    runtime.refresh_authentication(&mut || {}).unwrap();
    let mut cleared = false;
    runtime
        .clear_with_session(old_session, || cleared = true)
        .unwrap();
    assert!(!cleared);
    assert!(runtime.has_local_session());
    assert!(
        profile
            .store()
            .load_dual_versioned()
            .unwrap()
            .snapshot
            .unwrap()
            .direct()
            .is_some()
    );
}

#[tokio::test]
async fn 主会话持久化与加载过滤研讨室业务cookie() {
    let profile = SharedProfile::new(None);
    let now = Arc::new(AtomicU64::new(1_100));
    let (_, mut runtime) = profile.client(&now, None);
    runtime
        .set_scoped_cookie(
            "JSESSIONID=cgyy-jsid; Path=/venue-zhjs-server; HttpOnly",
            "https://cgyy.buaa.edu.cn/venue-zhjs-server/sso/manageLogin",
        )
        .unwrap();
    runtime
        .set_scoped_cookie(
            "sso_buaa_zhjs_token=cgyy-sso; Domain=buaa.edu.cn; Path=/",
            "https://cgyy.buaa.edu.cn/venue-zhjs-server/sso/manageLogin",
        )
        .unwrap();
    runtime.refresh_authentication(&mut || {}).unwrap();

    let loaded = profile.store().load_dual_versioned().unwrap();
    let persisted = loaded
        .snapshot
        .as_ref()
        .unwrap()
        .direct()
        .unwrap()
        .cookies
        .clone();
    assert!(
        persisted
            .iter()
            .all(|cookie| cookie.name != "sso_buaa_zhjs_token"
                && !cookie.domain.eq_ignore_ascii_case("cgyy.buaa.edu.cn")),
        "cgyy 业务 Cookie 不应持久化进 session.json"
    );

    // 兼容历史 session.json 已落盘的 cgyy Cookie：重新加载时必须过滤掉。
    let mut legacy_cookies = persisted;
    let mut legacy_jsid = StoredCookie::fixture("JSESSIONID", "legacy-jsid");
    legacy_jsid.domain = "cgyy.buaa.edu.cn".into();
    legacy_jsid.path = "/venue-zhjs-server".into();
    let mut legacy_sso = StoredCookie::fixture("sso_buaa_zhjs_token", "legacy-sso");
    legacy_sso.domain = "buaa.edu.cn".into();
    legacy_sso.host_only = false;
    legacy_cookies.push(legacy_jsid);
    legacy_cookies.push(legacy_sso);
    let coordinator = DualSessionCoordinator::new(profile.store()).unwrap();
    let route = coordinator.route_store(ConnectionMode::Direct);
    route
        .compare_exchange(
            loaded.revision,
            Some(&crate::session::RouteSessionSnapshot {
                cookies: legacy_cookies,
                authenticated_at: 1_000,
                last_activity: 1_100,
            }),
        )
        .unwrap();

    let (_, mut reopened) = profile.client(&now, None);
    assert_eq!(
        reopened
            .cookie_value(
                "sso_buaa_zhjs_token",
                "https://cgyy.buaa.edu.cn/venue-zhjs-server/sso/manageLogin"
            )
            .unwrap(),
        None
    );
    assert_eq!(
        reopened
            .cookie_value(
                "JSESSIONID",
                "https://cgyy.buaa.edu.cn/venue-zhjs-server/sso/manageLogin"
            )
            .unwrap(),
        None
    );
}

#[test]
fn 主会话排除课堂业务_cookie_并在保存间隔内清理旧快照() {
    let profile = SharedProfile::new(None);
    let now = Arc::new(AtomicU64::new(1_100));
    let (_, mut runtime) = profile.client(&now, None);
    let sso = StoredCookie::fixture("SESSION", "fixture");
    let cookies = vec![
        sso.clone(),
        StoredCookie {
            domain: "iclass.buaa.edu.cn".into(),
            ..StoredCookie::fixture("JSESSIONID", "old")
        },
        StoredCookie {
            domain: ".iclass.buaa.edu.cn".into(),
            host_only: false,
            ..StoredCookie::fixture("JSESSIONID", "legacy")
        },
    ];
    runtime.with_jar_write(|jar| jar.replace(cookies.clone()));
    runtime.refresh_authentication(&mut || {}).unwrap();

    let coordinator = DualSessionCoordinator::new(profile.store()).unwrap();
    let route = coordinator.route_store(ConnectionMode::Direct);
    let (revision, saved) = route.load_versioned().unwrap();
    let mut snapshot = saved.unwrap();
    assert_eq!(snapshot.cookies, std::slice::from_ref(&sso));
    snapshot.cookies = cookies;
    assert!(matches!(
        route.compare_exchange(revision, Some(&snapshot)).unwrap(),
        crate::session::DualSessionMutation::Applied { .. }
    ));

    let (_, mut reopened) = profile.client(&now, None);
    reopened.with_jar_read(|jar| assert_eq!(jar.cookies(), std::slice::from_ref(&sso)));
    reopened.refresh_authentication(&mut || {}).unwrap();
    let saved = profile
        .store()
        .load_dual_versioned()
        .unwrap()
        .snapshot
        .unwrap();
    assert_eq!(saved.direct().unwrap().cookies, [sso]);
}
