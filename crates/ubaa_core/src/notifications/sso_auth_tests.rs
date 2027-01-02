use super::*;

struct AliasCredentials;

impl crate::facade::CredentialProvider for AliasCredentials {
    fn password(&self, username: &str) -> Option<zeroize::Zeroizing<String>> {
        (username == "synthetic").then(|| zeroize::Zeroizing::new("fixture".into()))
    }

    fn allows_ocr(&self) -> bool {
        false
    }
}

fn isolated_options() -> ClientOptions {
    ClientOptions {
        mode: RuntimeMode::BackgroundIsolated,
        credentials: Some(Arc::new(AliasCredentials)),
        enable_ibuaa: false,
        route_pin: Some(ConnectionMode::Direct),
        ..Default::default()
    }
}

#[tokio::test]
async fn 后台显式和静默登录均遵守禁用识别() {
    use crate::facade::{DualLoginInput, SecretValue};
    for quiet in [true, false] {
        let cas = Cas::new(Page::Image);
        let client = cas.client(isolated_options()).unwrap();
        let input = DualLoginInput {
            username: "synthetic".into(),
            password: SecretValue::new("fixture"),
        };
        if quiet {
            let login = client
                .interactive_login_cancellation()
                .begin(&input.username)
                .unwrap();
            client.prepare_quiet_login_for(&login).await.unwrap();
            assert!(
                client
                    .submit_quiet_login(&login, input)
                    .await
                    .is_err_and(|e| e.is_captcha_required())
            );
        } else {
            assert_eq!(
                client.login(input).await.unwrap().readiness,
                crate::facade::LoginReadiness::NoneReady
            );
        }
        assert_eq!(cas.images.load(Ordering::Relaxed), 0);
        assert_eq!(cas.posts.load(Ordering::Relaxed), 0);
    }
}

#[tokio::test]
async fn 后台别名登录直连后能用同一凭据恢复网关路线() {
    use crate::facade::testing::{set_route_pin, sso_fixture_response, sso_fixture_ticket};
    let posts = Arc::new(AtomicUsize::new(0));
    let counter = posts.clone();
    let transport = FnTransport(move |request: HttpRequest| {
        if let Some(response) = sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let url = url::Url::parse(&from_webvpn_url(&request.url).unwrap()).unwrap();
        let body = match (request.method, url.path()) {
            (HttpMethod::Get, "/login") => {
                r#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution"></form>"#
            }
            (HttpMethod::Post, "/login") => {
                counter.fetch_add(1, Ordering::Relaxed);
                "synthetic-authenticated"
            }
            (_, "/api/login") => "",
            (_, "/serviceValidate" | "/api/uc/userinfo") => {
                r#"{"code":0,"data":{"username":"synthetic","schoolid":"synthetic-id","name":"合成用户"}}"#
            }
            _ => panic!("未预期的认证请求"),
        };
        Ok(sso_fixture_response(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
    });
    let client = UbaaClient::with_test_options(
        transport.clone(),
        transport,
        TestProbe::Never,
        isolated_options(),
    )
    .unwrap();
    client.remember_account_username("synthetic");
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        set_route_pin(&client, Some(route));
        let status = client
            .recover_required_session(crate::domain::ReadonlyFeature::Judge)
            .await
            .unwrap();
        assert_eq!(status.resolution.mode, route);
        assert_eq!(status.data.user.school_id.as_deref(), Some("synthetic-id"));
    }
    assert_eq!(posts.load(Ordering::Relaxed), 2);
}
