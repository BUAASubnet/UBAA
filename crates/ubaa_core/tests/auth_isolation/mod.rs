use std::sync::Arc;
use std::sync::atomic::Ordering;
use std::time::Duration;

use tokio::sync::Notify;
use ubaa_core::facade::{ConnectionMode, CoreEvent, ErrorCode, NetworkState};

use crate::network_fixture::{V2MockState, make_client};
use crate::network_fixture::{login_input, test_root};

#[tokio::test]
async fn probe_2_l0b_decline_and_concurrent_l1_direct_vs_webvpn_isolation() {
    let root = test_root("p2_l0b_decline_isolation");
    let state = V2MockState::default();
    let (client, _probe, _store) = make_client(&root, state.clone(), NetworkState::Campus);

    // Seed Direct & WebVPN sessions
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();
    client
        .login_required_route(ConnectionMode::WebVpn, login_input())
        .await
        .unwrap();

    // Test L0b decline immediately wakes waiter without 5s wait and enters cooldown.
    state.direct_valid.store(false, Ordering::SeqCst);
    client.enable_interactive_l0b();
    let mut rx = client.subscribe_events();
    let client = Arc::new(client);
    let c2 = Arc::clone(&client);
    let responder = tokio::spawn(async move {
        while let Some(ev) = rx.recv().await {
            if let CoreEvent::RequestL0bCredential { request_id } = ev {
                assert!(c2.decline_l0b_credential(request_id));
                break;
            }
        }
    });
    let started = std::time::Instant::now();
    let err = client.get_user_info().await.unwrap_err();
    assert_eq!(err.error.code, ErrorCode::AuthenticationRequired);
    assert!(
        started.elapsed() < Duration::from_secs(2),
        "decline_l0b_credential must wake immediately, elapsed={:?}",
        started.elapsed()
    );
    responder.await.unwrap();

    // Test concurrent L1 Direct vs WebVPN isolation: block Direct SSO while WebVPN login runs.
    let entered = Arc::new(Notify::new());
    let release = Arc::new(Notify::new());
    *state.block_direct_notify.lock().unwrap() = Some((Arc::clone(&entered), Arc::clone(&release)));

    let c_direct = Arc::clone(&client);
    let direct_login = tokio::spawn(async move {
        c_direct
            .login_required_route(ConnectionMode::Direct, login_input())
            .await
    });
    entered.notified().await;

    // WebVPN login must complete immediately without being blocked by Direct's L1 lock!
    let vpn_res = tokio::time::timeout(
        Duration::from_secs(2),
        client.login_required_route(ConnectionMode::WebVpn, login_input()),
    )
    .await
    .expect("WebVPN L1 login must not be blocked by concurrent Direct L1 login")
    .unwrap();
    assert_eq!(vpn_res.pinned_route, ConnectionMode::WebVpn);

    release.notify_one();
    direct_login.await.unwrap().unwrap();
    drop(root);
}

#[tokio::test]
async fn 注销唤醒在途认证请求和凭据等待且不恢复旧会话() {
    for wait_password in [false, true] {
        let root = test_root("logout_cancel");
        let state = V2MockState::default();
        let (client, _, store) = make_client(&root, state.clone(), NetworkState::Campus);
        client
            .login_required_route(ConnectionMode::Direct, login_input())
            .await
            .unwrap();
        state.direct_valid.store(false, Ordering::SeqCst);
        client.enable_interactive_l0b();
        let mut events = client.subscribe_events();
        let entered = Arc::new(Notify::new());
        if !wait_password {
            *state.block_direct_notify.lock().unwrap() =
                Some((entered.clone(), Arc::new(Notify::new())));
        }
        let client = Arc::new(client);
        let worker = Arc::clone(&client);
        let mut read = tokio::spawn(async move { worker.get_user_info().await });
        let started = async {
            if wait_password {
                while let Some(event) = events.recv().await {
                    if matches!(event, CoreEvent::RequestL0bCredential { .. }) {
                        return;
                    }
                }
                panic!("凭据通道提前关闭");
            }
            entered.notified().await;
        };
        tokio::select! {
            () = started => {},
            _ = &mut read => panic!("读取应保持在途"),
        }
        tokio::time::timeout(Duration::from_millis(200), async {
            client.logout().await.unwrap();
            assert!(read.await.unwrap().is_err());
        })
        .await
        .expect("注销和在途读取均应立即结束");
        assert_eq!(client.pending_l0b_requests(), [] as [u64; 0]);
        assert!(client.l0_cooldown_reason().is_none());
        assert_eq!(client.active_routes(), []);
        assert!(store.load_dual().unwrap().is_none());
    }
}

#[tokio::test]
async fn 同轮失效的读取不能越过注销在新会话重放() {
    let root = test_root("logout_before_replay");
    let state = V2MockState::default();
    let (client, _, _) = make_client(&root, state.clone(), NetworkState::Campus);
    let login = || client.login_required_route(ConnectionMode::Direct, login_input());
    login().await.unwrap();
    state.direct_valid.store(false, Ordering::SeqCst);
    let entered = Arc::new(Notify::new());
    let release = Arc::new(Notify::new());
    *state.block_direct_notify.lock().unwrap() = Some((entered.clone(), release.clone()));
    let old = client.get_user_info();
    tokio::pin!(old);
    tokio::select! {
        () = entered.notified() => {},
        _ = &mut old => panic!("首个读取应保持在途"),
    }
    // 第二个读取确认 SSO 已失效，直到同号重新登录后才继续轮询首个读取。
    assert!(client.get_user_info().await.is_err());
    assert_eq!(client.active_routes(), []);
    client.logout().await.unwrap();
    login().await.unwrap();
    let calls = state.uc_userinfo_calls.load(Ordering::SeqCst);
    release.notify_one();
    assert!(old.await.is_err());
    assert_eq!(state.uc_userinfo_calls.load(Ordering::SeqCst), calls);
    assert!(client.get_user_info().await.is_ok());
}

#[tokio::test]
async fn 在途原生请求响应账号撤销关闭和登录取消() {
    use ubaa_core::facade::AccountFence;
    use ubaa_core::facade::testing::{HttpRequest, HttpResponse, HttpTransport};

    struct Blocked(Arc<Notify>);
    #[async_trait::async_trait]
    impl HttpTransport for Blocked {
        async fn execute(&self, _: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
            self.0.notify_one();
            std::future::pending().await
        }
    }

    for stop in ["撤销", "关闭", "取消", "注销"] {
        let root = test_root("ibuaa_cancel");
        let (client, _, store) = make_client(&root, V2MockState::default(), NetworkState::Campus);
        let entered = Arc::new(Notify::new());
        let client = client.with_ibuaa_transport(Blocked(entered.clone()));
        let fence = AccountFence::new(1);
        client.bind_account_fence(Some(fence.clone()));
        let control = client.interactive_login_cancellation();
        let login = control.begin(&login_input().username).unwrap();
        let client = Arc::new(client);
        let worker = Arc::clone(&client);
        let mut pending = tokio::spawn(async move {
            worker
                .login_required_route_for(&login, ConnectionMode::Direct, login_input())
                .await
        });
        tokio::select! {
            () = entered.notified() => {},
            _ = &mut pending => panic!("原生请求应保持在途"),
        }
        tokio::time::timeout(Duration::from_millis(200), async {
            match stop {
                "撤销" => fence.revoke(),
                "关闭" => client.close_control().close(),
                "取消" => control.cancel(),
                _ => {
                    client.logout().await.unwrap();
                    assert!(fence.check().is_err());
                }
            }
            assert!(pending.await.unwrap().is_err());
        })
        .await
        .unwrap();
        assert!(store.load_dual().unwrap().is_none());
    }
}
