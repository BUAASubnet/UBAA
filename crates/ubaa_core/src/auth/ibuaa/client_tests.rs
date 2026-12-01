use super::*;

#[test]
fn 企业公钥保留字面量加号() {
    let certificate = r#"{"content":"a=b&corprsa=+w==&x=y"}"#;
    assert_eq!(certificate_der(certificate).unwrap(), [251]);
}

#[test]
fn 原生错误码按有符号整型读取() {
    for encoded in [0xffff_f82a, 0xffff_ffff_ffff_f82a] {
        let bytes = uint(1, encoded);
        assert!(matches!(
            check_result(&message(&bytes).unwrap(), 1),
            Err(NativeError::Rejected(-2006))
        ));
    }
}

#[test]
fn 未知完整性密钥和错误随机数被拒绝() {
    let mut data = blob(1003, b"synthetic");
    data.extend(blob(1, [42; 16]));
    assert!(matches!(
        check_st(&message(&data).unwrap()),
        Err(NativeError::UnsupportedIntegrity)
    ));
    let data = uint(1, 18);
    assert!(check_challenge(&message(&data).unwrap(), 18).is_err());
    assert!(check_challenge(&message(&data).unwrap(), 17).is_ok());
}

#[derive(Default)]
struct OAuthTransport(std::sync::atomic::AtomicUsize);

#[async_trait::async_trait]
impl HttpTransport for OAuthTransport {
    async fn execute(&self, request: HttpRequest) -> crate::error::Result<HttpResponse> {
        self.0.fetch_add(1, std::sync::atomic::Ordering::Relaxed);
        assert_eq!(
            request.url,
            "https://qywx.buaa.edu.cn/cgi-bin/?inputf=pb&outputf=pb"
        );
        assert_eq!(request.headers["cgi_name"], "check_oauth2");
        let header = uint(5, 131);
        let body = [
            blob(1, uint(1, 0)),
            blob(2, [blob(1, CALLBACK), uint(2, 1)].concat()),
        ]
        .concat();
        let frame = Frame {
            marker: PLAIN,
            header: &header,
            body: &body,
        };
        Ok(HttpResponse::new(200, request.url, frame.encode()))
    }
}

const CALLBACK: &str = "https://iclass.buaa.edu.cn:8346/?code=synthetic-code";

#[tokio::test]
async fn 业务授权仅复用当前路线同账号的已核验原生会话() {
    use crate::auth::ibuaa::{Account, IbuaaCoordinator};
    use crate::domain::ConnectionMode;
    use crate::error::ErrorCode;
    use std::sync::atomic::Ordering::Relaxed;
    use url::Url;

    let root = crate::test_tmp::test_temp_dir("ubaa_core_ibuaa_business_oauth").unwrap();
    let transport = Arc::new(OAuthTransport::default());
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        OAuthTransport::default(),
        crate::session::FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    let coordinator = IbuaaCoordinator::new(transport.clone(), &root);
    let ticket = Arc::new(
        Ticket::new(
            Device {
                user_id: 7,
                corp_id: 8,
                id: Uuid::new_v4(),
            },
            b"synthetic-ticket",
            &[2; 16],
        )
        .unwrap(),
    );
    coordinator.state.lock().unwrap().account = Some(Account {
        id: "synthetic-login".into(),
        ticket: ticket.clone(),
        session: Some(Arc::new(IbuaaSession {
            ticket,
            session_key: Key::from_slice(&[3; 16]).unwrap(),
            hkey: Key::from_slice(&[4; 16]).unwrap(),
            session_ticket: Zeroizing::default(),
            sequence: AtomicU64::new(1),
        })),
        verified: false,
        alias: Some("synthetic-school-id".into()),
    });
    let url =
        Url::parse("https://open.weixin.qq.com/connect/oauth2/authorize?agentid=1000191").unwrap();
    runtime.remember_account_name(Some("synthetic-school-id"));
    let error = coordinator
        .authorize_oauth_url(&runtime, &url)
        .await
        .unwrap_err();
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);

    coordinator
        .state
        .lock()
        .unwrap()
        .account
        .as_mut()
        .unwrap()
        .verified = true;
    runtime.remember_account_name(Some("other-school-id"));
    let error = coordinator
        .authorize_oauth_url(&runtime, &url)
        .await
        .unwrap_err();
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(transport.0.load(Relaxed), 0);

    runtime.remember_account_name(Some("synthetic-school-id"));
    assert_eq!(
        coordinator
            .authorize_oauth_url(&runtime, &url)
            .await
            .unwrap()
            .as_str(),
        CALLBACK
    );
    assert_eq!(transport.0.load(Relaxed), 1);
}
