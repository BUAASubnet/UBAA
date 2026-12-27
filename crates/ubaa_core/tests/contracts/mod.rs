use ubaa_core::facade::testing::{HttpRequest, HttpResponse, StoredCookie};
use ubaa_core::facade::{
    AuthStatus, ErrorCode, ErrorKind, LoginInput, SecretValue, UbaaError, UserInfoResponse,
    UserProfile,
};

#[test]
fn secret_value_never_serializes_or_formats_plaintext() {
    let secret = SecretValue::new("do-not-leak");

    assert_eq!(format!("{secret}"), "[REDACTED]");
    assert_eq!(format!("{secret:?}"), "SecretValue([REDACTED])");
    assert_eq!(serde_json::to_string(&secret).unwrap(), "\"[REDACTED]\"");
    assert_eq!(secret.expose_secret(), "do-not-leak");
}

#[test]
fn debug_formatting_redacts_sensitive_request_response_and_domain_values() {
    let request = HttpRequest::post(
        "https://example.invalid/login?token=REQUEST-SENTINEL",
        b"body-REQUEST-SENTINEL".to_vec(),
    )
    .with_header("Cookie", "SESSION=REQUEST-SENTINEL");
    let response = HttpResponse {
        status: 200,
        final_url: "https://example.invalid/response?token=RESPONSE-SENTINEL".into(),
        headers: std::collections::BTreeMap::from([(
            "Set-Cookie".into(),
            vec!["SESSION=RESPONSE-SENTINEL".into()],
        )]),
        body: b"body-RESPONSE-SENTINEL".to_vec(),
    };
    let login_input = LoginInput {
        username: "USERNAME-SENTINEL".into(),
        password: SecretValue::new("PASSWORD-SENTINEL"),
    };
    let profile = sensitive_profile();
    let cookie = sensitive_cookie();
    let snapshot = ubaa_core::facade::testing::DualSessionSnapshot::new(
        Some(ubaa_core::facade::testing::RouteSessionSnapshot {
            cookies: vec![cookie.clone()],
            authenticated_at: 111,
            last_activity: 222,
        }),
        None,
    );
    let versioned = ubaa_core::facade::testing::VersionedDualSession {
        snapshot: Some(snapshot.clone()),
        revision: 7,
    };
    let error = UbaaError::new(
        ErrorCode::InvalidInput,
        ErrorKind::Input,
        false,
        "ERROR-MESSAGE-SENTINEL",
    );
    let response_wrapper = UserInfoResponse {
        code: 0,
        data: Some(profile.clone()),
    };
    let status = AuthStatus {
        user: profile.clone(),
        authenticated_at: 333,
        last_activity: 444,
    };
    let formatted = format!(
        "{request:?} {response:?} {login_input:?} {profile:?} {response_wrapper:?} \
         {status:?} {cookie:?} {snapshot:?} {versioned:?} {error:?}"
    );

    assert_debug_redacts(
        &formatted,
        &[
            "REQUEST-SENTINEL",
            "RESPONSE-SENTINEL",
            "USERNAME-SENTINEL",
            "PASSWORD-SENTINEL",
            "ID-TYPE-SENTINEL",
            "ID-TYPE-NAME-SENTINEL",
            "NAME-SENTINEL",
            "SCHOOL-SENTINEL",
            "PHONE-SENTINEL",
            "ID-SENTINEL",
            "EMAIL-SENTINEL",
            "COOKIE-SENTINEL",
            "COOKIE-VALUE-SENTINEL",
            "DOMAIN-SENTINEL",
            "PATH-SENTINEL",
        ],
    );
    assert!(formatted.contains("ERROR-MESSAGE-SENTINEL"));
    assert!(formatted.contains(&format!("{}:", file!().replace('\\', "/"))));
}

#[tokio::test]
async fn 传输夹具的调试输出和请求不匹配错误隐藏网址参数() {
    use ubaa_core::facade::testing::{ExpectedRequest, HttpMethod, HttpTransport, MockTransport};
    let secret = "fixture-token-sentinel";
    let url = format!("https://example.invalid/expected?token={secret}");
    let expected =
        ExpectedRequest::new(HttpMethod::Get, &url, HttpResponse::new(200, &url, vec![]));
    assert_debug_redacts(&format!("{expected:?}"), &[secret]);
    let transport = MockTransport::new([expected]);
    assert_debug_redacts(&format!("{transport:?}"), &[secret]);
    let error = transport
        .execute(HttpRequest::get(format!(
            "https://example.invalid/actual?token={secret}"
        )))
        .await
        .unwrap_err();
    assert_debug_redacts(&error.to_string(), &[secret]);
    assert_eq!(error.message, "unexpected request method/url mismatch");
}

#[test]
fn 认证和只读文本夹具不含凭据或个人数字标识() {
    let root = std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../fixtures");
    for group in ["auth", "readonly"] {
        for entry in std::fs::read_dir(root.join(group)).unwrap() {
            let path = entry.unwrap().path();
            if !matches!(
                path.extension().and_then(|ext| ext.to_str()),
                Some("json" | "html")
            ) {
                continue;
            }
            let body = std::fs::read_to_string(path).unwrap().to_ascii_lowercase();
            for marker in [
                "set-cookie:",
                "cookie:",
                "authorization:",
                "ubaa_test_password",
                "-----begin private key-----",
            ] {
                assert!(!body.contains(marker));
            }
            assert!(
                body.split(|character: char| !character.is_ascii_digit())
                    .all(|digits| digits.len() < 8)
            );
        }
    }
}

fn sensitive_profile() -> UserProfile {
    UserProfile {
        id_card_type: Some("ID-TYPE-SENTINEL".into()),
        id_card_type_name: Some("ID-TYPE-NAME-SENTINEL".into()),
        phone: Some("PHONE-SENTINEL".into()),
        school_id: Some("SCHOOL-SENTINEL".into()),
        name: Some("NAME-SENTINEL".into()),
        id_card_number: Some("ID-SENTINEL".into()),
        email: Some("EMAIL-SENTINEL".into()),
        username: Some("USERNAME-SENTINEL".into()),
    }
}

fn sensitive_cookie() -> StoredCookie {
    StoredCookie {
        name: "COOKIE-SENTINEL".into(),
        value: "COOKIE-VALUE-SENTINEL".into(),
        domain: "DOMAIN-SENTINEL.invalid".into(),
        host_only: true,
        path: "/PATH-SENTINEL".into(),
        secure: true,
        expires_at: Some(123),
        created_at: 456,
        max_age: Some(789),
    }
}

fn assert_debug_redacts(formatted: &str, sentinels: &[&str]) {
    for sentinel in sentinels {
        assert!(
            !formatted.contains(sentinel),
            "leaked {sentinel} in {formatted}"
        );
    }
}
