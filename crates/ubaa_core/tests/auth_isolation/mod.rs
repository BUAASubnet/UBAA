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
