//! 账号作用域与登录操作控制的回归。

use std::sync::{
    Arc,
    atomic::{AtomicBool, Ordering},
};

use ubaa_core::facade::testing::FileSessionStore;
use ubaa_core::facade::{
    CacheKey, ConnectionMode, CoreEvent, ErrorCode, ErrorKind, ReadonlyFeature,
    RequiredRecoveryControl, RoutePolicy, SharedAccountGuard, UbaaError, with_operation_control,
};

use super::{ACCOUNT, Fixture, NATIVE_LOGIN, seed_ticket};

fn account_generation(fixture: &Fixture, generation: u64) -> SharedAccountGuard {
    std::fs::write(fixture.root.join("materials.lock"), "").unwrap();
    std::fs::write(fixture.root.join("transaction.v1"), "UBAA1:C").unwrap();
    std::fs::write(
        fixture.root.join("account-generation.v1"),
        format!("UBAA1:{generation}"),
    )
    .unwrap();
    SharedAccountGuard::new(&fixture.root, generation).unwrap()
}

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
    let guard = account_generation(&fixture, 1);

    client.bind_shared_account_with_diagnostics(Some(guard.clone()), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    let ticket = std::fs::read(fixture.ticket()).unwrap();

    client.bind_shared_account_with_diagnostics(Some(guard), Some(ACCOUNT.to_ascii_uppercase()));
    let mut input = Fixture::input();
    input.username.make_ascii_uppercase();
    client
        .login_required_route(ConnectionMode::WebVpn, input)
        .await
        .unwrap();
    assert_eq!(&fixture.native.commands()[NATIVE_LOGIN.len()..], [131]);
    assert_eq!(std::fs::read(fixture.ticket()).unwrap(), ticket);

    let next = account_generation(&fixture, 2);
    client.bind_shared_account_with_diagnostics(Some(next), Some(ACCOUNT.into()));
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(&fixture.native.commands()[NATIVE_LOGIN.len() + 1..], [131]);
    assert_eq!(std::fs::read(fixture.ticket()).unwrap(), ticket);
    client.clear_ibuaa_ticket().unwrap();
    assert!(!fixture.ticket().exists());
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert!(!fixture.ticket().exists());
}

#[tokio::test]
async fn 原地交互重认证失败及取消保留旧会话_成功发出认证事件() {
    let fixture = Fixture::new();
    let mut client = fixture.client();
    client.bind_shared_account_with_diagnostics(
        Some(account_generation(&fixture, 1)),
        Some(ACCOUNT.into()),
    );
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
    assert!(client.has_saved_session());
    client.interactive_login_cancellation().cancel();
    assert!(client.has_saved_session());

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

    client.bind_shared_account_with_diagnostics(
        Some(account_generation(&fixture, 2)),
        Some(ACCOUNT.into()),
    );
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
    assert!(client.has_saved_session());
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

        let guard = account_generation(&fixture, 1);
        let same_account = username.eq_ignore_ascii_case(ACCOUNT);
        client.bind_shared_account_with_diagnostics(Some(guard.clone()), Some(username));
        Fixture::bind(&mut client);
        assert_eq!(fixture.ticket().exists(), same_account);
        if same_account {
            drop(client);
            let mut reopened = fixture.client();
            reopened.bind_shared_account_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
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

    let guard = account_generation(&fixture, 1);
    let bind = |client: &mut ubaa_core::facade::UbaaClient| {
        client.bind_shared_account_with_diagnostics(Some(guard.clone()), Some(registered.clone()));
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
    let guard = account_generation(&fixture, 1);
    client.bind_shared_account_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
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

    let guard = account_generation(&fixture, 2);
    assert!(
        client
            .clear_ibuaa_ticket()
            .unwrap_err()
            .is_shared_account_conflict()
    );
    assert_eq!(std::fs::read(fixture.ticket()).unwrap(), ticket);

    client.bind_shared_account_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
    Fixture::bind(&mut client);
    let before = fixture.native.commands().len();
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert_eq!(&fixture.native.commands()[before..], [131]);
    drop(client);
    let mut reopened = fixture.client();
    reopened.bind_shared_account_with_diagnostics(
        Some(account_generation(&fixture, 2)),
        Some(ACCOUNT.into()),
    );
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

    client.bind_shared_account(None);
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
    client.bind_shared_account_with_diagnostics(
        Some(account_generation(&fixture, 1)),
        Some(ACCOUNT.into()),
    );
    Fixture::bind(&mut client);
    client
        .login_required_route(ConnectionMode::Direct, Fixture::input())
        .await
        .unwrap();
    assert!(fixture.ticket().exists());

    client.bind_shared_account_with_diagnostics(
        Some(account_generation(&fixture, 2).with_session_retention(false)),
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
    let guard = account_generation(&fixture, 1);
    reopened.bind_shared_account_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
    Fixture::bind(&mut reopened);

    let control = RequiredRecoveryControl::new(std::time::Duration::from_secs(5)).unwrap();
    let recovered = reopened
        .recover_required_session_controlled(ReadonlyFeature::Schedule, control.claim().unwrap())
        .await
        .unwrap();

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
        let guard = account_generation(&fixture, 1).with_session_retention(retain_session);
        reopened.bind_shared_account_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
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
async fn 无密码恢复遇到票据拒绝或传输失败时返回原认证错误() {
    for failure in [ErrorCode::BusinessRejected, ErrorCode::Timeout] {
        let fixture = Fixture::new();
        仅保留原生票据(&fixture).await;
        let original = std::fs::read(fixture.ticket()).unwrap();
        fixture.native.reject_renewal(failure);
        let mut reopened = fixture.client();
        let guard = account_generation(&fixture, 1);
        reopened.bind_shared_account_with_diagnostics(Some(guard), Some(ACCOUNT.into()));
        Fixture::bind(&mut reopened);

        let error = reopened
            .recover_required_session(ReadonlyFeature::Schedule)
            .await
            .unwrap_err();

        assert_eq!(error.error.code, ErrorCode::AuthenticationRequired);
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
        client.login_required_route(ConnectionMode::WebVpn, Fixture::input()),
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
            client.login(Fixture::dual_input()),
        )
        .await;
        assert!(result.is_err());
        assert_eq!(fixture.native.commands(), [5006]);
        assert_eq!(fixture.sso.requests(), []);
    }
}
