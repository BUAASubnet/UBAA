#[path = "common/login.rs"]
pub(crate) mod login;
use async_trait::async_trait;
use std::sync::{Arc, Mutex};
use ubaa_cli::command::{Cli, CommandControl, execute_attempt, prepare_input};
use ubaa_core::facade::{ConnectionMode, DualLoginInput, SecretValue, UbaaClient, UbaaError};
use ubaa_test_support::{
    FileSessionStore, HttpRequest, HttpResponse, HttpTransport, from_webvpn_url,
};
pub(crate) fn assert_cli_schema(value: &serde_json::Value) {
    let schema: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../docs/contracts/cli-json.schema.json"
    ))
    .unwrap();
    let validator = jsonschema::validator_for(&schema).unwrap();
    assert!(validator.is_valid(value), "invalid CLI envelope: {value}");
}

pub(crate) async fn run_command(
    cli: Cli,
    client: &UbaaClient,
    stdout: &mut impl std::io::Write,
    stderr: &mut impl std::io::Write,
) -> i32 {
    run_command_with_input(cli, client, &mut std::io::empty(), stdout, stderr).await
}

pub(crate) async fn run_command_with_input(
    cli: Cli,
    client: &UbaaClient,
    input: &mut impl std::io::BufRead,
    stdout: &mut impl std::io::Write,
    stderr: &mut impl std::io::Write,
) -> i32 {
    let control = CommandControl::default();
    let (json, feature) = (cli.json, cli.feature());
    let prepared = match prepare_input(cli.into(), input, &control) {
        Ok(prepared) => prepared,
        Err(error) => {
            return ubaa_cli::command::render_startup_error(json, feature, error, stdout, stderr);
        }
    };
    execute_attempt(&prepared, client, &control, &Mutex::new(None))
        .await
        .into_result()
        .render(&control, stdout, stderr)
}

#[derive(Clone)]
pub(crate) struct 合成传输 {
    pub faults: Arc<Mutex<std::collections::VecDeque<UbaaError>>>,
    pub calls: Arc<std::sync::atomic::AtomicUsize>,
    pub mode: Arc<Mutex<Option<&'static str>>>,
    pub checks: Arc<Mutex<Vec<ConnectionMode>>>,
    pub cancel: Arc<Mutex<Option<CommandControl>>>,
}
struct 禁止探测;
impl ubaa_test_support::GatewayProbe for 禁止探测 {
    fn probe(&self, _: std::time::Duration) -> ubaa_core::facade::NetworkState {
        panic!("固定路线不得调用真实探测");
    }
}
#[async_trait]
impl HttpTransport for 合成传输 {
    async fn execute(&self, req: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&req) {
            return Ok(response);
        }
        let url = from_webvpn_url(&req.url).unwrap_or_else(|_| req.url.clone());
        if url.contains("/api/uc/userinfo") || url.contains("booking.lib.buaa.edu.cn") {
            self.calls.fetch_add(1, std::sync::atomic::Ordering::SeqCst);
            if let Some(error) = self.faults.lock().unwrap().pop_front() {
                return Err(error);
            }
        }
        let mode = *self.mode.lock().unwrap();
        if url.contains("/captcha?") {
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                200,
                req.url,
                vec![
                    137, 80, 78, 71, 13, 10, 26, 10, 0, 0, 0, 13, 73, 72, 68, 82, 0, 0, 0, 2, 0, 0,
                    0, 1, 8, 6, 0, 0, 0, 244, 34, 127, 138, 0, 0, 0, 14, 73, 68, 65, 84, 120, 156,
                    99, 16, 12, 158, 250, 31, 132, 1, 14, 181, 3, 241, 180, 57, 214, 207, 0, 0, 0,
                    0, 73, 69, 78, 68, 174, 66, 96, 130,
                ],
            ));
        }
        if url.ends_with("/login") && url.contains("sso.buaa.edu.cn") {
            if mode == Some("challenge") {
                return Ok(ubaa_core::facade::testing::sso_fixture_response(200, req.url, br#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution-1"></form><script>config.captcha = { type: 'image', id: 'synthetic-captcha-1' }</script>"#.to_vec()));
            }
            if mode == Some("failure") {
                return Ok(ubaa_core::facade::testing::sso_fixture_response(
                    503,
                    req.url,
                    Vec::new(),
                ));
            }
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                302,
                req.url,
                Vec::new(),
            ));
        }
        if url.contains("/serviceValidate?") || url.contains("/api/uc/userinfo") {
            if url.contains("/serviceValidate?") {
                self.checks.lock().unwrap().push(if url == req.url {
                    ConnectionMode::Direct
                } else {
                    ConnectionMode::WebVpn
                });
                let cancel = self.cancel.lock().unwrap().take();
                if let Some(control) = cancel {
                    control.cancel();
                    return std::future::pending().await;
                }
            }
            return Ok(match *self.mode.lock().unwrap() {
                Some("transient") => ubaa_core::facade::testing::sso_fixture_response(503, req.url, Vec::new()),
                Some(id) => ubaa_core::facade::testing::sso_fixture_response(200, req.url, serde_json::to_vec(&serde_json::json!({"code":0,"data":{"schoolid":id,"username":id,"name":"Fixture User","phone":"PHONE-FIXTURE-VALUE","idCardNumber":"TEST-ID-0001"}})).unwrap()),
                None => ubaa_core::facade::testing::sso_fixture_response(401, req.url, Vec::new()),
            });
        }
        if url.contains("/api/login")
            || url.contains("/wengine-vpn/cookie")
            || url.ends_with("/logout")
        {
            return Ok(ubaa_core::facade::testing::sso_fixture_response(
                200,
                req.url,
                Vec::new(),
            ));
        }
        panic!("合成传输收到未登记路径");
    }
}
pub(crate) async fn 客户端() -> (ubaa_test_support::TestTempDir, UbaaClient, 合成传输) {
    let temp = ubaa_test_support::test_temp_dir("ubaa_cli_command_identity").unwrap();
    let root = temp.path();
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        std::fs::set_permissions(root, std::fs::Permissions::from_mode(0o700)).unwrap();
    }
    let transport = 合成传输 {
        mode: Arc::new(Mutex::new(Some("fixture-a"))),
        calls: Arc::default(),
        faults: Arc::default(),
        checks: Arc::default(),
        cancel: Arc::default(),
    };
    let client = UbaaClient::with_routing(
        transport.clone(),
        transport.clone(),
        FileSessionStore::new(root).unwrap(),
        Some(ubaa_core::facade::ConnectionMode::Direct),
        禁止探测,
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
    transport.checks.lock().unwrap().clear();
    transport
        .calls
        .store(0, std::sync::atomic::Ordering::SeqCst);
    (temp, client, transport)
}
