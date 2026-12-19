use crate::desktop::{Snapshot, index::AccountState};
use async_trait::async_trait;
use ubaa_core::facade::{
    self as core, DualLoginInput, SecretValue, UbaaClient,
    testing::{sso_fixture_response, sso_fixture_ticket},
};
use ubaa_test_support::{
    FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport, RouteConfig,
    from_webvpn_url, test_temp_dir,
};
use zeroize::Zeroizing;

struct Fixture;
impl GatewayProbe for Fixture {
    fn probe(&self, _: std::time::Duration) -> core::NetworkState {
        panic!("合成登录不允许探测")
    }
}
#[async_trait]
impl HttpTransport for Fixture {
    async fn execute(&self, req: HttpRequest) -> core::Result<HttpResponse> {
        if let Some(response) = sso_fixture_ticket(&req) {
            return Ok(response);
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
        Ok(sso_fixture_response(status, req.url, body))
    }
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
        Fixture,
        Fixture,
        FileSessionStore::new(root.path()).unwrap(),
        RouteConfig::parse("[route]\ndefault = \"direct\"\n").unwrap(),
        Fixture,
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
    std::fs::File::create(root.join("materials.lock")).unwrap();
    std::fs::write(root.join("transaction.v1"), "UBAA1:C").unwrap();
    std::fs::write(root.join("account-generation.v1"), "UBAA1:1").unwrap();
    let snapshot = Snapshot::new(root.path(), &index).unwrap();
    let key = Zeroizing::new([8; 32]);
    let cache = snapshot.attach(root.path(), &client, &key, true).unwrap();
    assert_eq!(
        client.known_account_username().as_deref(),
        Some("fixture-a")
    );
    assert!(client.shared_account_guard().unwrap().check().is_ok());
    index.revoke().unwrap();
    std::fs::write(root.join("account-generation.v1"), "UBAA1:2").unwrap();
    assert!(cache.activate().is_err());
    let revoked = Snapshot::new(root.path(), &index).unwrap();
    let dormant = revoked.open_cache(&root, &key).unwrap();
    dormant.deactivate().unwrap();
    assert!(matches!(
        revoked.attach(root.path(), &client, &key, false),
        Err(crate::desktop::Error::Cache(core::CacheError::Inactive))
    ));
}
