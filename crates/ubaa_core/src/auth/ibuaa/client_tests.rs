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

    let root = ubaa_test_support::test_temp_dir("ubaa_core_ibuaa_business_oauth").unwrap();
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

struct DifferentUserTransport {
    private_key: rsa::PrivateKey,
}

#[async_trait::async_trait]
impl HttpTransport for DifferentUserTransport {
    async fn execute(&self, request: HttpRequest) -> crate::error::Result<HttpResponse> {
        use crate::auth::ibuaa::{crypto::aes_encrypt, wire::ENCRYPTED};
        use rsa::{Pkcs1v15Encrypt, pkcs8::EncodePublicKey as _};

        if request.url.contains("client_corp_conf") {
            let der = self
                .private_key
                .to_public_key()
                .to_public_key_der()
                .unwrap();
            let cert = serde_json::json!({
                "content": format!("kind=synthetic&corprsa={}", STANDARD.encode(der))
            });
            let config = serde_json::json!({
                "corp_id": "59",
                "login_type": {"certificateinfo": cert.to_string()}
            });
            return Ok(HttpResponse::new(
                200,
                request.url,
                config.to_string().into_bytes(),
            ));
        }
        let frame = Frame::decode(&request.body).unwrap();
        let (command, clear_body) = if frame.marker == ENCRYPTED {
            let decrypted_header = aes_decrypt(&[4_u8; 16], frame.header).unwrap();
            let header = message(&decrypted_header).unwrap();
            let command = header.required_uint(5).unwrap();
            let body = aes_decrypt(&[3_u8; 16], frame.body).unwrap();
            (command, body.to_vec())
        } else {
            let header = message(frame.header).unwrap();
            let command = header.required_uint(5).unwrap();
            (command, frame.body.to_vec())
        };
        let reply = match command {
            5006 => {
                let req = message(&clear_body).unwrap();
                let clear: Vec<u8> = req
                    .required_blob(1)
                    .unwrap()
                    .chunks(256)
                    .flat_map(|part| self.private_key.decrypt(Pkcs1v15Encrypt, part).unwrap())
                    .collect();
                let fields = message(&clear).unwrap();
                let response_key: &[u8; 16] = fields.required_blob(4).unwrap().try_into().unwrap();
                let account = [uint(1, 999), blob(2, b"new-tgt"), blob(3, [5_u8; 16])].concat();
                let encrypted = aes_encrypt(response_key, &blob(1, account)).unwrap();
                let reply_header = uint(5, 5006);
                let reply_body = [blob(1, uint(1, 0)), blob(2, blob(1, encrypted))].concat();
                Frame {
                    marker: PLAIN,
                    header: &reply_header,
                    body: &reply_body,
                }
                .encode()
            }
            3004 => {
                let st_reply =
                    [blob(1, [3_u8; 16]), blob(2, b"synthetic-st"), blob(3, b"")].concat();
                let encrypted = aes_encrypt(&[5_u8; 16], &st_reply).unwrap();
                let reply_header = uint(5, 3004);
                let reply_body = [blob(1, uint(1, 0)), blob(2, blob(1, encrypted))].concat();
                Frame {
                    marker: PLAIN,
                    header: &reply_header,
                    body: &reply_body,
                }
                .encode()
            }
            10 => {
                let req = message(&clear_body).unwrap();
                let plain = aes_decrypt(&[3_u8; 16], req.required_blob(2).unwrap()).unwrap();
                let challenge = message(&plain).unwrap().required_uint(2).unwrap();
                let hkey_reply = [uint(1, challenge + 1), blob(3, [4_u8; 16])].concat();
                let encrypted = aes_encrypt(&[3_u8; 16], &hkey_reply).unwrap();
                let reply_header = uint(5, 10);
                let reply_body = [blob(1, uint(1, 0)), blob(2, blob(1, encrypted))].concat();
                Frame {
                    marker: PLAIN,
                    header: &reply_header,
                    body: &reply_body,
                }
                .encode()
            }
            2251 => {
                let reply_header =
                    aes_encrypt(&[4_u8; 16], &[uint(5, 2251), uint(7, 0)].concat()).unwrap();
                let reply_body = aes_encrypt(&[3_u8; 16], &blob(1, uint(1, 0))).unwrap();
                Frame {
                    marker: ENCRYPTED,
                    header: &reply_header,
                    body: &reply_body,
                }
                .encode()
            }
            other => panic!("unexpected command {other}"),
        };
        Ok(HttpResponse::new(200, request.url, reply))
    }
}

#[tokio::test]
async fn 原生重认证返回不同用户标识时拒绝覆盖状态与票据() {
    use crate::auth::ibuaa::{Account, IbuaaCoordinator};
    use crate::domain::{ConnectionMode, LoginInput, SecretValue};
    use crate::error::ErrorCode;

    let root = ubaa_test_support::test_temp_dir("ubaa_core_ibuaa_reauth_mismatch").unwrap();
    let private_key = rsa::PrivateKey::new(&mut rand::rng(), 2048).unwrap();
    let transport = Arc::new(DifferentUserTransport { private_key });
    let mut runtime = ClientRuntime::new(
        ConnectionMode::Direct,
        OAuthTransport::default(),
        crate::session::FileSessionStore::new(&root).unwrap(),
    )
    .unwrap();
    runtime.remember_account_name(Some("synthetic-account"));
    let coordinator = IbuaaCoordinator::new(transport, &root);
    let original_ticket = Arc::new(
        Ticket::new(
            Device {
                user_id: 7,
                corp_id: 59,
                id: Uuid::new_v4(),
            },
            b"original-ticket",
            &[2; 16],
        )
        .unwrap(),
    );
    coordinator.state.lock().unwrap().account = Some(Account {
        id: "SYNTHETIC-ACCOUNT".into(),
        ticket: original_ticket.clone(),
        session: None,
        verified: true,
        alias: None,
    });

    let error = coordinator
        .reauthenticate_with_password(
            &runtime,
            "synthetic-account",
            &LoginInput {
                username: "synthetic-account".into(),
                password: SecretValue::new("synthetic-password"),
            },
        )
        .await
        .unwrap_err();
    assert_eq!(error.code, ErrorCode::AuthenticationRequired);
    assert_eq!(
        error.diagnostic().reason.as_deref(),
        Some("identity_mismatch")
    );
    let state = coordinator.state.lock().unwrap();
    assert!(Arc::ptr_eq(
        &state.account.as_ref().unwrap().ticket,
        &original_ticket
    ));
}
