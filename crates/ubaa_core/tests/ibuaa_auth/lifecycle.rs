//! 账号作用域与登录操作控制的回归。

use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

use ubaa_core::facade::testing::FileSessionStore;
use ubaa_core::facade::{
    AccountFence, CacheKey, ConnectionMode, CoreEvent, ErrorCode, ErrorKind, ReadonlyFeature,
    RoutePolicy, UbaaError, with_operation_control,
};

use super::{ACCOUNT, Fixture, NATIVE_LOGIN, seed_ticket};

#[tokio::test]
async fn 并行静默登录只作一次失败的原生密码认证() {
    let fixture = Fixture::new();
    fixture.native.reject_password();
    let client = fixture.client_for(RoutePolicy::Auto);
    let scope = client
        .interactive_login_cancellation()
        .begin(ACCOUNT)
        .unwrap();
    client.prepare_quiet_login_for(&scope).await.unwrap();
    client
        .submit_quiet_login(&scope, Fixture::dual_input())
        .await
        .unwrap();
    assert_eq!(fixture.native.commands(), [5006]);
    assert_eq!(fixture.sso.password_posts(), 2);
}

#[tokio::test]
async fn 同账号重绑及新代次保留原生会话和密钥() {
    let fixture = Fixture::new();
    let mut client = fixture.client();
    let guard = AccountFence::new(1);

    client.bind_account_fence_with_diagnostics(Some(guard.clone()), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    let ticket = std::fs::read(fixture.ticket()).unwrap();

    client.bind_account_fence_with_diagnostics(Some(guard), Some(ACCOUNT.to_ascii_uppercase()));
    let mut input = Fixture::input();
    input.username.make_ascii_uppercase();
    client
        .login_required_route(ConnectionMode::WebVpn, input)
        .await
        .unwrap();
    assert_eq!(&fixture.native.commands()[NATIVE_LOGIN.len()..], [131]);
    assert_eq!(std::fs::read(fixture.ticket()).unwrap(), ticket);

    let next = AccountFence::new(2);
    client.bind_account_fence_with_diagnostics(Some(next), Some(ACCOUNT.into()));
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(&fixture.native.commands()[NATIVE_LOGIN.len() + 1..], [131]);
    assert_eq!(std::fs::read(fixture.ticket()).unwrap(), ticket);
}

#[tokio::test]
async fn 原地交互重认证失败及取消保留旧会话_成功发出认证事件() {
    let fixture = Fixture::new();
    let mut client = fixture.client();
    client.bind_account_fence_with_diagnostics(Some(AccountFence::new(1)), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    let cancelled = client
        .interactive_login_cancellation()
        .begin(ACCOUNT)
        .unwrap();
    client.prepare_quiet_login_for(&cancelled).await.unwrap();
    assert_eq!(client.active_routes(), [ConnectionMode::Direct]);
    client.interactive_login_cancellation().cancel();
    assert_eq!(client.active_routes(), [ConnectionMode::Direct]);

    let ready = client
        .interactive_login_cancellation()
        .begin(ACCOUNT)
        .unwrap();
    client.prepare_quiet_login_for(&ready).await.unwrap();
    let mut events = client.subscribe_events();
    let prepared = client
        .submit_quiet_login(&ready, Fixture::dual_input())
        .await
        .unwrap();
    assert!(
        prepared
            .routes
            .iter()
            .any(|route| route.state == ubaa_core::facade::InteractiveRouteState::Ready)
    );
    client
        .continue_interactive_login(&ready, ConnectionMode::Direct, false)
        .await
        .unwrap();
    assert_eq!(
        events.try_recv(),
        Some(CoreEvent::SessionChanged {
            route: None,
            authenticated: true
        })
    );

    client.bind_account_fence_with_diagnostics(Some(AccountFence::new(2)), Some(ACCOUNT.into()));
    fixture.native.reject_password();
    fixture.sso.reject_password();
    let failed = client
        .interactive_login_cancellation()
        .begin(ACCOUNT)
        .unwrap();
    client.prepare_quiet_login_for(&failed).await.unwrap();
    let result = client
        .submit_quiet_login(&failed, Fixture::dual_input())
        .await;
    assert!(
        result.is_err()
            || result.unwrap().readiness == ubaa_core::facade::LoginReadiness::NoneReady
    );
    assert_eq!(client.active_routes(), [ConnectionMode::Direct]);
    let before = fixture.native.commands().len();
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(&fixture.native.commands()[before..], [131]);
}

#[tokio::test]
async fn 首次认领只保留已验票的同账号原生票据() {
    for username in [ACCOUNT.to_ascii_uppercase(), "other-account".to_string()] {
        let fixture = Fixture::new();
        let mut client = fixture.client();
        client
            .login_required_route(ConnectionMode::Direct, Fixture::input())
            .await
            .unwrap();
        assert!(!fixture.ticket().exists());

        let guard = AccountFence::new(1);
        let same_account = username.eq_ignore_ascii_case(ACCOUNT);
        client.bind_account_fence_with_diagnostics(Some(guard.clone()), Some(username));
        Fixture::bind(&mut client);
        assert_eq!(fixture.ticket().exists(), same_account);
        if same_account {
            drop(client);
            let mut reopened = fixture.client();
            reopened.bind_account_fence_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
            Fixture::bind(&mut reopened);
            reopened
                .login_required_route(ConnectionMode::Direct, Fixture::input())
                .await
                .unwrap();
            assert_eq!(
                &fixture.native.commands()[NATIVE_LOGIN.len()..],
                [3004, 10, 2251, 131]
            );
        }
    }
}

#[tokio::test]
async fn 命令用验票学号登记后可在新实例复用按用户名取得的票据() {
    let fixture = Fixture::new();
    let school_id = "synthetic-school-id";
    fixture.sso.set_school_id(school_id);
    let mut first = fixture.client();
    first.login(Fixture::dual_input()).await.unwrap();
    let identity = first.take_verified_login_identity().unwrap();
    let registered = first.validate_login_identity(&identity).unwrap().clone();
    assert_eq!(registered, school_id);
    first.consume_login_identity(&identity).unwrap();

    let guard = AccountFence::new(1);
    let bind = |client: &mut ubaa_core::facade::UbaaClient| {
        client.bind_account_fence_with_diagnostics(Some(guard.clone()), Some(registered.clone()));
        client
            .bind_ibuaa_ticket_key(Some(registered.clone()), Some(CacheKey::new([17; 32])))
            .unwrap();
    };
    bind(&mut first);
    assert!(fixture.ticket().exists());
    let before = fixture.native.commands().len();
    drop(first);

    let mut reopened = fixture.client();
    bind(&mut reopened);
    let mut input = Fixture::input();
    input.username = school_id.to_owned();
    reopened
        .login_required_route(ConnectionMode::Direct, input)
        .await
        .unwrap();
    assert_eq!(&fixture.native.commands()[before..], [3004, 10, 2251, 131]);
}

#[tokio::test]
async fn 同账号发布新代次后使用续期替换的票据并拒绝过时清理() {
    let fixture = Fixture::new();
    let mut client = fixture.client();
    let guard = AccountFence::new(1);
    client.bind_account_fence_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    fixture.native.reject_authorizations(1);
    fixture.native.reject_renewal(ErrorCode::BusinessRejected);
    client
        .login_required_route(ConnectionMode::WebVpn, Fixture::input())
        .await
        .unwrap();
    let ticket = std::fs::read(fixture.ticket()).unwrap();

    client.account_fence().unwrap().revoke();
    let guard = AccountFence::new(2);
    assert!(
        client
            .bind_ibuaa_ticket_key(Some(ACCOUNT.into()), Some(CacheKey::new([2; 32])))
            .unwrap_err()
            .is_shared_account_conflict()
    );
    assert_eq!(std::fs::read(fixture.ticket()).unwrap(), ticket);

    client.bind_account_fence_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    let before = fixture.native.commands().len();
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(&fixture.native.commands()[before..], [131]);
    drop(client);
    let mut reopened = fixture.client();
    reopened.bind_account_fence_with_diagnostics(Some(AccountFence::new(2)), Some(ACCOUNT.into()));
    Fixture::bind(&mut reopened);
    reopened
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(
        fixture.native.seen_tickets().last().unwrap(),
        b"synthetic-tgt-2"
    );
}

#[tokio::test]
async fn 未绑定共享归属的客户端释放时也撤销原生会话和密钥() {
    let fixture = Fixture::new();
    let mut client = fixture.client();
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    let ticket = std::fs::read(fixture.ticket()).unwrap();

    client.bind_account_fence(None);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();

    assert_eq!(
        &fixture.native.commands()[NATIVE_LOGIN.len()..],
        NATIVE_LOGIN
    );
    assert_eq!(std::fs::read(fixture.ticket()).unwrap(), ticket);
}

#[tokio::test]
async fn 同账号收紧会话保留策略会删除票据且保留已登录会话() {
    let fixture = Fixture::new();
    let mut client = fixture.client();
    client.bind_account_fence_with_diagnostics(Some(AccountFence::new(1)), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert!(fixture.ticket().exists());

    client.bind_account_fence_with_diagnostics(
        Some(AccountFence::new(2).with_session_retention(false)),
        Some(ACCOUNT.into()),
    );
    assert!(!fixture.ticket().exists());
    assert_eq!(client.active_routes(), vec![ConnectionMode::Direct]);
    Fixture::bind(&mut client);
    assert!(!fixture.ticket().exists());
}

async fn 仅保留原生票据(fixture: &Fixture) {
    seed_ticket(fixture).await;
    let store = FileSessionStore::new(&fixture.root).unwrap();
    let revision = store.load_dual_versioned().unwrap().revision;
    store.compare_exchange_dual(revision, None).unwrap();
}

#[tokio::test]
async fn 冷启动所需路线无密码时可用本机原生票据恢复() {
    let fixture = Fixture::new();
    仅保留原生票据(&fixture).await;
    let mut reopened = fixture.client();
    let guard = AccountFence::new(1);
    reopened.bind_account_fence_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
    Fixture::bind(&mut reopened);

    let recovered = reopened
        .recover_required_session(ReadonlyFeature::Schedule)
        .await
        .unwrap();

    assert!(recovered.resolution.auth_recovered);
    assert_eq!(recovered.data.user.school_id.as_deref(), Some(ACCOUNT));
    assert_eq!(
        &fixture.native.commands()[NATIVE_LOGIN.len()..],
        [3004, 10, 2251, 131]
    );
    assert_eq!(fixture.sso.password_posts(), 0);
}

#[tokio::test]
async fn 无恢复许可密钥或票据时所需路线恢复没有原生请求() {
    for (retain_session, has_ticket, has_key) in [
        (false, true, true),
        (true, false, true),
        (true, true, false),
    ] {
        let fixture = Fixture::new();
        if has_ticket {
            仅保留原生票据(&fixture).await;
        }
        let mut reopened = fixture.client();
        let guard = AccountFence::new(1).with_session_retention(retain_session);
        reopened.bind_account_fence_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
        if has_key {
            Fixture::bind(&mut reopened);
        }
        let before = fixture.native.commands().len();

        let error = reopened
            .recover_required_session(ReadonlyFeature::Schedule)
            .await
            .unwrap_err();

        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
        assert_eq!(fixture.native.commands().len(), before);
    }
}

#[tokio::test]
async fn 无密码恢复区分票据拒绝和传输超时() {
    for (failure, expected) in [
        (
            ErrorCode::BusinessRejected,
            ErrorCode::AuthenticationRequired,
        ),
        (ErrorCode::Timeout, ErrorCode::Timeout),
    ] {
        let fixture = Fixture::new();
        仅保留原生票据(&fixture).await;
        let original = std::fs::read(fixture.ticket()).unwrap();
        fixture.native.reject_renewal(failure);
        let mut reopened = fixture.client();
        let guard = AccountFence::new(1);
        reopened.bind_account_fence_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
        Fixture::bind(&mut reopened);

        let error = reopened
            .recover_required_session(ReadonlyFeature::Schedule)
            .await
            .unwrap_err();

        assert_eq!(error.error.code, expected);
        assert_eq!(&fixture.native.commands()[NATIVE_LOGIN.len()..], [3004]);
        assert_eq!(fixture.sso.password_posts(), 0);
        assert_eq!(std::fs::read(fixture.ticket()).unwrap(), original);
    }
}

#[tokio::test]
async fn 授权时已返回的操作控制错误不进入普通认证() {
    let fixture = Fixture::new();
    let client = fixture.client();
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    fixture.native.reject_authorizations(1);
    let stop = Arc::new(AtomicBool::new(false));
    let stop_in_transport = stop.clone();
    fixture.native.hook(move |command| {
        if command == 131 {
            stop_in_transport.store(true, Ordering::Release);
        }
    });

    let result = with_operation_control(
        move || {
            if stop.swap(false, Ordering::AcqRel) {
                return Err(UbaaError::new(
                    ErrorCode::Timeout,
                    ErrorKind::Network,
                    true,
                    "合成操作超时",
                ));
            }
            Ok(())
        },
        Box::pin(client.login_required_route(ConnectionMode::WebVpn, Fixture::input())),
    )
    .await;

    assert_eq!(result.unwrap_err().code, ErrorCode::Timeout);
    assert_eq!(&fixture.native.commands()[NATIVE_LOGIN.len()..], [131]);
    assert_eq!(fixture.sso.password_posts(), 0);
}

#[tokio::test]
async fn 显式登录遵守操作控制与消费者关闭() {
    for close in [false, true] {
        let fixture = Fixture::new();
        let client = fixture.client();
        let control = client.close_control();
        let stop = Arc::new(AtomicBool::new(false));
        let stop_in_transport = stop.clone();
        fixture.native.hook(move |command| {
            if command == 5006 {
                if close {
                    control.close();
                } else {
                    stop_in_transport.store(true, Ordering::Release);
                }
            }
        });

        let result = with_operation_control(
            move || {
                if stop.load(Ordering::Acquire) {
                    return Err(UbaaError::invalid_input("合成操作取消"));
                }
                Ok(())
            },
            Box::pin(client.login(Fixture::dual_input())),
        )
        .await;
        assert!(result.is_err());
        assert_eq!(fixture.native.commands(), [5006]);
        assert_eq!(fixture.sso.requests(), []);
    }
}

#[tokio::test]
async fn 票据恢复遇到桥接超时直接返回且不进入密码登录() {
    use ubaa_core::facade::testing::FnTransport;
    let fixture = Fixture::new();
    仅保留原生票据(&fixture).await;
    let mut client = fixture.client_with_transport(
        RoutePolicy::Direct,
        FnTransport(|_| {
            Err(UbaaError::new(
                ErrorCode::Timeout,
                ErrorKind::Network,
                true,
                "合成桥接超时",
            ))
        }),
    );
    client.bind_account_fence_with_diagnostics(Some(AccountFence::new(1)), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    let failure = client
        .recover_required_session(ReadonlyFeature::Schedule)
        .await
        .unwrap_err();
    assert_eq!(failure.error.code, ErrorCode::Timeout);
    assert_eq!(
        &fixture.native.commands()[NATIVE_LOGIN.len()..],
        [3004, 10, 2251]
    );
}

#[tokio::test]
async fn 完整补跑仅在本轮刷新主会话时标记恢复() {
    use ubaa_core::facade::{RecoveryTarget, Routed, RoutedError, read_with_recovery};

    let fixture = Fixture::new();
    仅保留原生票据(&fixture).await;
    let mut client = fixture.client();
    client.bind_account_fence_with_diagnostics(Some(AccountFence::new(1)), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    for refreshed in [true, false] {
        let resolution = client
            .resolve_route_for_feature(ReadonlyFeature::Schedule)
            .await;
        let mut first = true;
        let result = read_with_recovery(&client, Some(RecoveryTarget::Schedule), || {
            let expired = std::mem::take(&mut first);
            async move {
                if expired {
                    Err(RoutedError {
                        error: UbaaError::authentication_required("合成会话失效"),
                        resolution: Some(resolution),
                    })
                } else {
                    Ok(Routed {
                        data: (),
                        resolution,
                    })
                }
            }
        })
        .await
        .unwrap();
        assert_eq!(result.resolution.auth_recovered, refreshed);
    }
}

#[tokio::test]
async fn 只读恢复不会重复执行已失败的票据桥接() {
    use std::sync::atomic::AtomicUsize;
    use ubaa_core::facade::testing::{FnTransport, HttpRequest, HttpResponse};
    use ubaa_core::facade::{RecoveryTarget, read_with_recovery};

    let fixture = Fixture::new();
    仅保留原生票据(&fixture).await;
    let requests = Arc::new(AtomicUsize::new(0));
    let count = requests.clone();
    let mut client = fixture.client_with_transport(
        RoutePolicy::Direct,
        FnTransport(move |request: HttpRequest| {
            count.fetch_add(1, Ordering::Relaxed);
            Ok(HttpResponse::new(401, request.url, Vec::new()))
        }),
    );
    client.bind_account_fence_with_diagnostics(Some(AccountFence::new(1)), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    let failure = read_with_recovery(&client, Some(RecoveryTarget::User), || {
        client.get_user_info()
    })
    .await
    .unwrap_err();
    assert_eq!(failure.error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(requests.load(Ordering::Relaxed), 1);
}

#[tokio::test]
async fn 校外直连未建连时一次恢复磁盘过期网关会话() {
    for status in [401, 302] {
        恢复过期网关(status).await;
    }
}

async fn 恢复过期网关(status: u16) {
    use std::sync::Mutex;
    use ubaa_core::facade::testing::{
        HttpRequest, HttpResponse, HttpTransport, from_webvpn_url, zero_byte_connect_error,
    };

    #[derive(Clone)]
    struct ExpiredGateway<T> {
        status: u16,
        sso: T,
        expired: Arc<AtomicBool>,
        visits: Arc<Mutex<Vec<ConnectionMode>>>,
    }

    #[async_trait::async_trait]
    impl<T: HttpTransport> HttpTransport for ExpiredGateway<T> {
        async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
            let direct = from_webvpn_url(&request.url).unwrap();
            let wrapped = direct != request.url;
            if direct.contains("/personal/frontend/data/info") {
                if !wrapped {
                    self.visits.lock().unwrap().push(ConnectionMode::Direct);
                    return Err(zero_byte_connect_error("合成直连未建连"));
                }
                self.visits.lock().unwrap().push(ConnectionMode::WebVpn);
                return Ok(HttpResponse::new(
                    200,
                    request.url,
                    include_bytes!("../../../../fixtures/readonly/campus/profile.json").to_vec(),
                ));
            }
            if wrapped
                && direct.contains("/login?service=")
                && self.expired.swap(false, Ordering::SeqCst)
            {
                let mut response = HttpResponse::new(self.status, request.url, Vec::new());
                if self.status == 302 {
                    response.headers.insert(
                        "Location".into(),
                        vec!["https://d.buaa.edu.cn/login".into()],
                    );
                }
                return Ok(response);
            }
            self.sso.execute(request).await
        }
    }

    let fixture = Fixture::new();
    let mut first = fixture.client_for(RoutePolicy::Auto);
    Fixture::bind(&mut first);
    first.login(Fixture::dual_input()).await.unwrap();
    drop(first);

    let before = fixture.native.commands().len();
    let transport = ExpiredGateway {
        status,
        sso: fixture.sso.clone(),
        expired: Arc::new(AtomicBool::new(true)),
        visits: Arc::default(),
    };
    let mut client = fixture.client_with_transport(RoutePolicy::Auto, transport.clone());
    client.bind_account_fence_with_diagnostics(Some(AccountFence::new(1)), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    assert!(client.active_routes().contains(&ConnectionMode::WebVpn));
    let read = client.portal_profile().await.unwrap();
    assert!(read.resolution.diagnostic.used_fallback);
    assert!(read.resolution.switched_fallback);
    assert!(read.resolution.auth_recovered);
    assert_eq!(read.resolution.mode, ConnectionMode::WebVpn);
    assert!(!transport.expired.load(Ordering::SeqCst));
    assert_eq!(
        *transport.visits.lock().unwrap(),
        [ConnectionMode::Direct, ConnectionMode::WebVpn]
    );
    assert_eq!(&fixture.native.commands()[before..], [3004, 10, 2251, 131]);
    assert_eq!(fixture.sso.password_posts(), 0);
}
