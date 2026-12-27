use crate::session::{Snapshot, state::AccountState};

use ubaa_core::facade::testing::{
    FileSessionStore, FnTransport, HttpRequest, HttpResponse, from_webvpn_url,
};
use ubaa_core::facade::{
    self as core, DualLoginInput, SecretValue, UbaaClient,
    testing::{sso_fixture_response, sso_fixture_ticket},
};
use ubaa_test_support::test_temp_dir;
use zeroize::Zeroizing;

use ubaa_core::facade::testing::TestProbe;
fn login_response(req: HttpRequest) -> HttpResponse {
    if let Some(response) = sso_fixture_ticket(&req) {
        return response;
    }
    let url = from_webvpn_url(&req.url).unwrap_or_else(|_| req.url.clone());
    let (status, body) = if url.ends_with("/login") && url.contains("sso.buaa.edu.cn") {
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
    sso_fixture_response(status, req.url, body)
}

#[tokio::test]
async fn 合成登录一次性身份激活缓存且退出停用旧库() {
    let root = test_temp_dir("runtime_login").unwrap();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(root.path(), std::fs::Permissions::from_mode(0o700)).unwrap();
    }
    let client = UbaaClient::with_routing(
        FnTransport(|request| Ok(login_response(request))),
        FnTransport(|request| Ok(login_response(request))),
        FileSessionStore::new(root.path()).unwrap(),
        Some(ubaa_core::facade::ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    assert!(client.take_verified_login_identity().is_err());
    Box::pin(client.login(DualLoginInput {
        username: "fixture-a".into(),
        password: SecretValue::new("synthetic-only"),
    }))
    .await
    .unwrap();
    let identity = client.take_verified_login_identity().unwrap();
    let username = client.validate_login_identity(&identity).unwrap();
    client.consume_login_identity(&identity).unwrap();
    assert!(client.consume_login_identity(&identity).is_err());
    let mut index = AccountState::default();
    index.retain(&username).unwrap();
    let snapshot = Snapshot::new(&index);
    let key = Zeroizing::new([8; 32]);
    let cache = snapshot.attach(root.path(), &client, &key, true).unwrap();
    assert_eq!(
        client.known_account_username().as_deref(),
        Some("fixture-a")
    );
    assert!(client.account_fence().unwrap().check().is_ok());
    index.revoke().unwrap();
    snapshot.guard.revoke();
    assert!(cache.activate().is_err());
    let revoked = Snapshot::new(&index);
    let dormant = revoked.open_cache(&root, &key).unwrap();
    dormant.deactivate().unwrap();
    assert!(matches!(
        revoked.attach(root.path(), &client, &key, false),
        Err(crate::session::Error::Cache(core::CacheError::Inactive))
    ));
}
