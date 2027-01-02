use std::sync::{Arc, Mutex};
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, FnTransport, HttpRequest, TestProbe, from_webvpn_url,
    sso_fixture_response, sso_fixture_ticket,
};
use ubaa_core::facade::{ConnectionMode, DualLoginInput, SecretValue, UbaaClient};
use ubaa_test_support::{TestTempDir, test_temp_dir};

async fn 客户端() -> (TestTempDir, UbaaClient, Arc<Mutex<Option<&'static str>>>) {
    let root = test_temp_dir("identity_lifecycle").unwrap();
    let mode = Arc::new(Mutex::new(Some("fixture-a")));
    let state = mode.clone();
    let transport = FnTransport(move |request: HttpRequest| {
        if let Some(response) = sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let url = from_webvpn_url(&request.url).unwrap_or_else(|_| request.url.clone());
        let mode = *state.lock().unwrap();
        let (status, body) = match url::Url::parse(&url).unwrap().path() {
            "/captcha" => (200, include_bytes!("../../../../fixtures/auth/captcha_synthetic.png").to_vec()),
            "/login" if url.contains("sso.buaa.edu.cn") => match mode {
                Some("challenge") => (200, br#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution-1"></form><script>config.captcha = { type: 'image', id: 'synthetic-captcha-1' }</script>"#.to_vec()),
                Some("failure") => (503, vec![]),
                _ => (302, vec![]),
            },
            "/serviceValidate" | "/api/uc/userinfo" => match mode {
                Some(id) => (200, serde_json::to_vec(&serde_json::json!({"code":0,"data":{"schoolid":id,"username":id,"name":"Fixture User"}})).unwrap()),
                None => (401, vec![]),
            },
            "/api/login" | "/wengine-vpn/cookie" | "/logout" => (200, vec![]),
            _ => panic!("未登记的身份请求"),
        };
        Ok(sso_fixture_response(status, request.url, body))
    });
    let client = UbaaClient::with_routing(
        transport.clone(),
        transport,
        EncryptedFileSessionStore::fixture(&root).unwrap(),
        Some(ConnectionMode::Direct),
        TestProbe::Never,
    )
    .unwrap();
    let result = client
        .login(DualLoginInput {
            username: "fixture-a".into(),
            password: SecretValue::new("synthetic-only"),
        })
        .await
        .unwrap();
    assert_eq!(
        result.readiness,
        ubaa_core::facade::LoginReadiness::AllReady
    );
    (root, client, mode)
}

#[tokio::test]
async fn 交互式换号必须撤销旧能力() {
    let (_temp, client, transport) = 客户端().await;
    let old = client.take_verified_login_identity().unwrap();
    *transport.lock().unwrap() = Some("fixture-b");
    let prepared = client
        .prepare_interactive_login("fixture-b".into())
        .await
        .unwrap();
    assert!(
        prepared
            .routes
            .iter()
            .all(|r| r.state == ubaa_core::facade::InteractiveRouteState::Ready)
    );
    assert!(
        client.validate_login_identity(&old).is_err(),
        "交互式换号成功后，A 的票据仍可核实"
    );
}
#[tokio::test]
async fn 交互式换号不得取出旧身份() {
    let (_temp, client, transport) = 客户端().await;
    *transport.lock().unwrap() = Some("fixture-b");
    client
        .prepare_interactive_login("fixture-b".into())
        .await
        .unwrap();
    assert!(
        client.take_verified_login_identity().is_err(),
        "交互式登录后仍可取出普通旧登录 A 的能力"
    );
}
#[tokio::test]
async fn 准备失败与等待验证码均撤销已取出和未取出的旧能力() {
    for mode in ["failure", "challenge"] {
        for taken in [false, true] {
            let (_temp, client, transport) = 客户端().await;
            let old = taken.then(|| client.take_verified_login_identity().unwrap());
            *transport.lock().unwrap() = Some(mode);
            let prepared = client
                .prepare_interactive_login("fixture-b".into())
                .await
                .unwrap();
            let expected = if mode == "challenge" {
                ubaa_core::facade::InteractiveRouteState::CaptchaRequired
            } else {
                ubaa_core::facade::InteractiveRouteState::Failed
            };
            assert!(prepared.routes.iter().all(|r| r.state == expected));
            assert!(client.take_verified_login_identity().is_err());
            if let Some(old) = old {
                assert!(client.validate_login_identity(&old).is_err());
            }
            if mode == "challenge" {
                assert!(prepared.login.is_active());
                assert!(
                    client
                        .refresh_interactive_captcha(
                            &prepared.login,
                            ubaa_core::facade::ConnectionMode::Direct
                        )
                        .await
                        .is_ok()
                );
            }
        }
    }
}
#[tokio::test]
async fn 资料读取确认失效也撤销未取出的能力() {
    let (_temp, client, transport) = 客户端().await;
    *transport.lock().unwrap() = None;
    assert!(client.get_user_info().await.is_err());
    assert!(client.take_verified_login_identity().is_err());
}
#[tokio::test]
async fn 单路线恢复确认失效必须撤销旧能力() {
    let (_temp, client, transport) = 客户端().await;
    let old = client.take_verified_login_identity().unwrap();
    *transport.lock().unwrap() = None;
    assert!(
        client
            .recover_required_session(ubaa_core::facade::ReadonlyFeature::Schedule)
            .await
            .is_err()
    );
    assert!(
        client.validate_login_identity(&old).is_err(),
        "确认认证失效后，旧票据仍可核实"
    );
}
