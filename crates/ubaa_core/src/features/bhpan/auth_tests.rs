use super::{auth, wire};
use crate::domain::{ConnectionMode, SecretValue};
use crate::facade::testing::{FakeBhpanTransport, HttpMethod, HttpResponse, bhpan::Step};
use crate::runtime::ClientRuntime;
use crate::session::FileSessionStore;
impl FakeBhpanTransport {
    fn redirect(
        &self,
        url: &'static str,
        status: u16,
        location: Option<&str>,
        cookie: Option<&str>,
    ) {
        let mut response = HttpResponse::new(status, url, Vec::new());
        if let Some(location) = location {
            response
                .headers
                .insert("Location".into(), vec![location.into()]);
        }
        if let Some(cookie) = cookie {
            response
                .headers
                .insert("Set-Cookie".into(), vec![cookie.into()]);
        }
        self.push_step(Step {
            method: HttpMethod::Get,
            path: url,
            body: None,
            token: None,
            secondary: None,
            response: Ok(response),
        });
    }
}
fn runtime(n: FakeBhpanTransport) -> (ClientRuntime, ubaa_test_support::TestTempDir) {
    let root = ubaa_test_support::test_temp_dir("ubaa_core_features_bhpan_auth").unwrap();
    let runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        n,
        FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    (runtime, root)
}
fn run(f: impl std::future::Future<Output = ()>) {
    tokio::runtime::Builder::new_current_thread()
        .enable_all()
        .build()
        .unwrap()
        .block_on(f);
}
#[test]
fn 云盘认证使用编码service并在回调后清理临时challenge() {
    run(async {
        let n = FakeBhpanTransport::default();
        n.redirect(
            "https://bhpan.buaa.edu.cn/anyshare/oauth2/login?redirect=%2Fanyshare%2Fzh-cn%2Fportal",
            303,
            Some("/oauth2/signin?login_challenge=fixture-challenge&ignored=fixture"),
            None,
        );
        n.redirect("https://bhpan.buaa.edu.cn/oauth2/signin?login_challenge=fixture-challenge&ignored=fixture",200,None,None);
        n.redirect("https://sso.buaa.edu.cn/login?service=https%3A%2F%2Fbhpan.buaa.edu.cn%2Foauth2%2Fsignin",302,Some("https://bhpan.buaa.edu.cn/anyshare/oauth2/login/callback"),None);
        n.redirect(
            "https://bhpan.buaa.edu.cn/anyshare/oauth2/login/callback",
            200,
            None,
            Some("client.oauth2_token=fixture-token; Path=/; Secure"),
        );
        let (mut runtime, root) = runtime(n.clone());
        let token: SecretValue = auth::login(&mut runtime).await.unwrap();
        assert!(
            n.calls
                .lock()
                .unwrap()
                .last()
                .unwrap()
                .headers
                .get("Cookie")
                .is_some_and(|value| value.contains("login_challenge=fixture-challenge"))
        );
        assert_eq!(token.expose_secret(), "fixture-token");
        assert!(!format!("{token:?}").contains("fixture-token"));
        assert!(
            runtime
                .cookie_value("login_challenge", wire::ORIGIN)
                .unwrap()
                .is_none()
        );
        assert_eq!(n.steps.lock().unwrap().len(), 0);
        drop(runtime);
        std::fs::remove_dir_all(root).unwrap();
    });
}
#[test]
fn 跨域回调和缺token立即失败且不重试() {
    run(async {
        for external in [true, false] {
            let n = FakeBhpanTransport::default();
            n.redirect("https://bhpan.buaa.edu.cn/anyshare/oauth2/login?redirect=%2Fanyshare%2Fzh-cn%2Fportal",302,Some(if external {"https://example.test/anyshare/oauth2/login/callback"}else{"/anyshare/oauth2/login/callback"}),None);
            if !external {
                n.redirect(
                    "https://bhpan.buaa.edu.cn/anyshare/oauth2/login/callback",
                    200,
                    None,
                    None,
                );
                n.redirect(
                    "https://bhpan.buaa.edu.cn/anyshare/oauth2/login/refreshToken",
                    200,
                    None,
                    None,
                );
            }
            let (mut runtime, root) = runtime(n.clone());
            assert!(auth::login(&mut runtime).await.is_err());
            assert_eq!(n.steps.lock().unwrap().len(), 0);
            assert!(
                runtime
                    .cookie_value("login_challenge", wire::ORIGIN)
                    .unwrap()
                    .is_none()
            );
            drop(runtime);
            std::fs::remove_dir_all(root).unwrap();
        }
    });
}
