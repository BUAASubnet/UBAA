use super::*;
use crate::api::write::BridgeSigninPerformRequest;
use ubaa_core::facade::testing::HttpRequest;

const USER_ID: &str = "user-safe";
const SCHEDULE_ID: &str = "schedule-safe";
const SESSION_ID: &str = "session-safe";

#[tokio::test]
async fn signin_prepare_reads_typed_authority_and_builds_safe_target_summary() {
    let root = test_root("prepare-signin");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, false);
    let direct = MockTransport::new([
        signin_entry_request(),
        signin_login_request(),
        signin_today_request(SCHEDULE_ID, Some(0)),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        MockTransport::new([]),
    )
    .await;

    let intent = client
        .prepare_signin_perform(BridgeSigninPerformRequest {
            course_id: SCHEDULE_ID.into(),
        })
        .await
        .expect("允许目标应签发意图");

    assert_eq!(intent.resolved_route, BridgeConnectionMode::Direct);
    for expected in ["脱敏课堂", SCHEDULE_ID, "08:00", "09:40", "可上课"] {
        assert!(
            intent.target_summary.contains(expected),
            "摘要缺少 {expected}"
        );
    }
    direct
        .assert_exhausted()
        .expect("prepare 只完成一轮只读复核");
    assert_eq!(direct.requests().expect("读取请求").len(), 3);
    client.dispose().await.expect("销毁 bridge");
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn signin_prepare_normalizes_public_target_before_preflight_and_storage() {
    let root = test_root("prepare-signin-normalized");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, false);
    let direct = MockTransport::new([
        signin_entry_request(),
        signin_login_request(),
        signin_today_request(SCHEDULE_ID, Some(0)),
        signin_today_request(SCHEDULE_ID, Some(0)),
        signin_write_request(r#"{"STATUS":0,"ERRMSG":"ok","result":{"stuSignStatus":1}}"#),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        MockTransport::new([]),
    )
    .await;

    let intent = client
        .prepare_signin_perform(BridgeSigninPerformRequest {
            course_id: format!("  {SCHEDULE_ID}  "),
        })
        .await
        .expect("Bridge 应在权威复核前规范化公开目标");
    let result = client
        .commit_write(intent.intent_id)
        .await
        .expect("规范化目标应原样保存到一次性意图");

    assert!(result.success);
    direct
        .assert_exhausted()
        .expect("不得使用带空白的第二个目标");
    client.dispose().await.expect("销毁 bridge");
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn signin_prepare_sanitizes_each_untrusted_summary_field() {
    let root = test_root("prepare-signin-summary");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, false);
    let schedule_id = "schedule-safe\ncontinued";
    let direct = MockTransport::new([
        signin_entry_request(),
        signin_login_request(),
        signin_today_request_with_fields(schedule_id, Some(0), "脱敏\n课堂", "08:00\r", "09:40\t"),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        MockTransport::new([]),
    )
    .await;

    let intent = client
        .prepare_signin_perform(BridgeSigninPerformRequest {
            course_id: schedule_id.into(),
        })
        .await
        .expect("控制字符不得破坏安全摘要");

    assert!(intent.target_summary.contains("脱敏课堂"));
    assert!(intent.target_summary.contains("schedule-safecontinued"));
    assert!(intent.target_summary.contains("08:00"));
    assert!(intent.target_summary.contains("09:40"));
    assert!(!intent.target_summary.chars().any(char::is_control));
    direct.assert_exhausted().expect("prepare 只完成只读复核");
    client.dispose().await.expect("销毁 bridge");
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn signin_prepare_rejects_denied_unknown_and_missing_action_without_write() {
    for (label, status) in [("denied", Some(1)), ("unknown", Some(2)), ("missing", None)] {
        let root = test_root(label);
        let _ = std::fs::remove_dir_all(&root);
        let store = seed_sessions(&root, true, false);
        let direct = MockTransport::new([
            signin_entry_request(),
            signin_login_request(),
            signin_today_request(SCHEDULE_ID, status),
        ]);
        let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
        install_core(
            &client,
            store,
            "[route]\ndefault = \"direct\"\n",
            direct.clone(),
            MockTransport::new([]),
        )
        .await;

        let error = client
            .prepare_signin_perform(BridgeSigninPerformRequest {
                course_id: SCHEDULE_ID.into(),
            })
            .await
            .expect_err("非允许资格必须拒绝");
        assert!(matches!(
            error.code,
            BridgeErrorCode::InvalidInput | BridgeErrorCode::UpstreamChanged
        ));
        assert_eq!(client.write_intents.lock().await.len(), 0);
        direct.assert_exhausted().expect("不得访问时间戳或写端点");
        assert_eq!(direct.requests().expect("读取请求").len(), 3);
        client.dispose().await.expect("销毁 bridge");
        let _ = std::fs::remove_dir_all(root);
    }
}

#[tokio::test]
async fn signin_commit_rechecks_fresh_authority_and_preserves_business_false() {
    let root = test_root("commit-signin-false");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, false);
    let direct = MockTransport::new([
        signin_entry_request(),
        signin_login_request(),
        signin_today_request(SCHEDULE_ID, Some(0)),
        signin_today_request(SCHEDULE_ID, Some(0)),
        signin_write_request(
            r#"{"STATUS":0,"ERRMSG":"当前尚不可签到","result":{"stuSignStatus":0}}"#,
        ),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        MockTransport::new([]),
    )
    .await;
    let intent = client
        .prepare_signin_perform(BridgeSigninPerformRequest {
            course_id: SCHEDULE_ID.into(),
        })
        .await
        .expect("准备签到");

    let result = client
        .commit_write(intent.intent_id.clone())
        .await
        .expect("明确业务 false 应作为确定结果返回");

    assert!(!result.success);
    assert_eq!(result.message, "上课失败");
    assert!(!result.message.contains("当前尚不可签到"));
    assert!(!result.outcome_unknown);
    direct.assert_exhausted().expect("最终写请求必须恰好一次");
    assert_eq!(direct.requests().expect("读取请求").len(), 5);
    let reused = client
        .commit_write(intent.intent_id)
        .await
        .expect_err("业务拒绝也必须消费一次性意图");
    assert_eq!(reused.code, BridgeErrorCode::IntentExpired);
    assert_eq!(direct.requests().expect("读取请求").len(), 5);
    client.dispose().await.expect("销毁 bridge");
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn signin_commit_rejects_eligibility_drift_before_timestamp_or_write() {
    let root = test_root("commit-signin-drift");
    let _ = std::fs::remove_dir_all(&root);
    let store = seed_sessions(&root, true, false);
    let direct = MockTransport::new([
        signin_entry_request(),
        signin_login_request(),
        signin_today_request(SCHEDULE_ID, Some(0)),
        signin_today_request(SCHEDULE_ID, Some(1)),
    ]);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).expect("打开 bridge");
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        MockTransport::new([]),
    )
    .await;
    let intent = client
        .prepare_signin_perform(BridgeSigninPerformRequest {
            course_id: SCHEDULE_ID.into(),
        })
        .await
        .expect("准备签到");

    let error = client
        .commit_write(intent.intent_id)
        .await
        .expect_err("提交前资格漂移必须拒绝");
    assert_eq!(error.code, BridgeErrorCode::OperationConflict);
    assert!(error.retryable);
    direct
        .assert_exhausted()
        .expect("漂移后不得请求时间戳或写端点");
    assert_eq!(direct.requests().expect("读取请求").len(), 4);
    client.dispose().await.expect("销毁 bridge");
    let _ = std::fs::remove_dir_all(root);
}

fn signin_entry_request() -> ExpectedRequest {
    let url = "https://iclass.buaa.edu.cn:8346/?type=jumpMyCenter";
    ExpectedRequest::new(
        HttpMethod::Get,
        url,
        HttpResponse::new(
            200,
            "https://iclass.buaa.edu.cn:8346/?loginName=login-safe",
            Vec::new(),
        ),
    )
}

fn signin_login_request() -> ExpectedRequest {
    let url = "https://iclass.buaa.edu.cn:8347/app/user/login.action?password=&phone=login-safe&userLevel=1&verificationType=2&verificationUrl=";
    ExpectedRequest::new(
        HttpMethod::Get,
        url,
        HttpResponse::new(
            200,
            url,
            format!(r#"{{"STATUS":"0","result":{{"id":"{USER_ID}","sessionId":"{SESSION_ID}"}}}}"#)
                .into_bytes(),
        ),
    )
}

fn signin_today_request(schedule_id: &str, status: Option<i32>) -> ExpectedRequest {
    signin_today_request_with_fields(schedule_id, status, "脱敏课堂", "08:00", "09:40")
}

fn signin_today_request_with_fields(
    schedule_id: &str,
    status: Option<i32>,
    course_name: &str,
    begin: &str,
    end: &str,
) -> ExpectedRequest {
    let url = format!(
        "https://iclass.buaa.edu.cn:8347/app/course/get_stu_course_sched.action?id={USER_ID}&dateStr={}",
        shanghai_date(),
    );
    let status = status.map_or_default(|value| format!(r#","signStatus":{value}"#));
    let body = format!(
        r#"{{"STATUS":"0","result":[{{"id":"{}","courseName":"{}","classBeginTime":"{}","classEndTime":"{}"{status}}}]}}"#,
        json_escape(schedule_id),
        json_escape(course_name),
        json_escape(begin),
        json_escape(end),
    );
    ExpectedRequest::new(
        HttpMethod::Get,
        &url,
        HttpResponse::new(200, &url, body.into_bytes()),
    )
}

fn json_escape(value: &str) -> String {
    value
        .replace('\\', r"\\")
        .replace('"', r#"\""#)
        .replace('\n', r"\n")
        .replace('\r', r"\r")
        .replace('\t', r"\t")
}

fn signin_write_request(body: &'static str) -> ExpectedRequest {
    let url = "https://iclass.buaa.edu.cn:8181/app/course/stu_auto_sign.action";
    ExpectedRequest::new(
        HttpMethod::Post,
        url,
        HttpResponse::new(200, url, body.as_bytes().to_vec()),
    )
}

fn shanghai_date() -> String {
    let seconds = std::time::SystemTime::now()
        .duration_since(std::time::UNIX_EPOCH)
        .map_or(0, |value| value.as_secs())
        + 8 * 60 * 60;
    let days = i64::try_from(seconds / 86_400).unwrap_or(i64::MAX);
    let z = days + 719_468;
    let era = if z >= 0 { z } else { z - 146_096 } / 146_097;
    let doe = z - era * 146_097;
    let yoe = (doe - doe / 1_460 + doe / 36_524 - doe / 146_096) / 365;
    let year = yoe + era * 400;
    let doy = doe - (365 * yoe + yoe / 4 - yoe / 100);
    let mp = (5 * doy + 2) / 153;
    let day = doy - (153 * mp + 2) / 5 + 1;
    let month = mp + if mp < 10 { 3 } else { -9 };
    let year = year + i64::from(month <= 2);
    format!("{year:04}{month:02}{day:02}")
}

const QR_CONTENT: &str =
    "app/course/stu_scan_sign.action?courseSchedId=class-fixture&timestamp=1796083200000";
const QR_PNG: &[u8] = include_bytes!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../../fixtures/signin/scan-qr.png"
));

#[tokio::test]
async fn 本地解码与解析投影签到目标并返回稳定输入错误() {
    let decoded = BridgeClient::decode_qr_image(QR_PNG.to_vec())
        .await
        .unwrap();
    assert_eq!(decoded, QR_CONTENT);
    let qr = BridgeClient::parse_signin_scan_qr(decoded).unwrap();
    assert_eq!(qr.course_id, "class-fixture");
    assert_eq!(qr.timestamp, "1796083200000");

    let image_error = BridgeClient::decode_qr_image(vec![0; 16])
        .await
        .unwrap_err();
    assert_eq!(image_error.code, BridgeErrorCode::InvalidInput);
    let qr_error = BridgeClient::parse_signin_scan_qr("无效签到码".into()).unwrap_err();
    assert_eq!(qr_error.code, BridgeErrorCode::InvalidInput);
}

#[tokio::test]
async fn 扫码签到保留所需路线认证错误与销毁状态() {
    let root = test_root("signin-scan");
    let store = seed_sessions(&root, true, false);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    let direct = MockTransport::new([]);
    let webvpn = MockTransport::new([]);
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        direct.clone(),
        webvpn.clone(),
    )
    .await;

    let error = client.prepare_signin_scan().await.unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::AuthenticationRequired);
    assert_eq!(error.resolved_route, Some(BridgeConnectionMode::Direct));

    let write_lock = client.inner.lock().await;
    let mut pending = std::pin::pin!(client.prepare_signin_scan());
    assert!(futures_util::poll!(&mut pending).is_pending());
    let mut dispose = std::pin::pin!(client.dispose());
    assert!(futures_util::poll!(&mut dispose).is_pending());
    drop(write_lock);
    let error = pending.await.unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::ClientDisposed);
    dispose.await.unwrap();
    assert_eq!(direct.requests().unwrap(), [] as [HttpRequest; 0]);
    assert_eq!(webvpn.requests().unwrap(), [] as [HttpRequest; 0]);
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 扫码准备和提交在读取组持锁时仍可推进() {
    use crate::api::read_pool::ReadGroup;

    let root = test_root("signin-scan-read-groups");
    let store = seed_sessions(&root, true, false);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        MockTransport::new([]),
        MockTransport::new([]),
    )
    .await;
    let cancelled = super::super::signin::BridgeSigninScanPreparation::cancelled_for_test();
    for group in [
        ReadGroup::Academic,
        ReadGroup::Signin,
        ReadGroup::Spoc,
        ReadGroup::Judge,
        ReadGroup::Ygdk,
        ReadGroup::Bykc,
        ReadGroup::Cgyy,
        ReadGroup::Profile,
        ReadGroup::Exam,
    ] {
        let reader = client.inner.read(Some(group)).await.unwrap();
        let mut prepare = std::pin::pin!(client.prepare_signin_scan());
        let std::task::Poll::Ready(result) = futures_util::poll!(&mut prepare) else {
            panic!("扫码准备等待了读取组");
        };
        assert_eq!(
            result.unwrap_err().code,
            BridgeErrorCode::AuthenticationRequired
        );
        let mut commit = std::pin::pin!(client.commit_signin_scan(&cancelled, QR_CONTENT.into()));
        let std::task::Poll::Ready(result) = futures_util::poll!(&mut commit) else {
            panic!("扫码提交等待了读取组");
        };
        assert_eq!(result.unwrap_err().code, BridgeErrorCode::InvalidInput);
        let mut reauth = std::pin::pin!(
            client.reauthenticate_ibuaa("fixture-user".into(), "synthetic-password".into())
        );
        let std::task::Poll::Ready(result) = futures_util::poll!(&mut reauth) else {
            panic!("原生重认证等待了读取组");
        };
        assert_eq!(
            result.unwrap_err().code,
            BridgeErrorCode::AuthenticationRequired
        );
        drop(reader);
    }
    let _ = std::fs::remove_dir_all(root);
}

#[tokio::test]
async fn 扫码准备透传原生会话不可用诊断() {
    let root = test_root("signin-scan-native-diag");
    let store = seed_sessions(&root, true, false);
    let client = BridgeClient::open(root.to_string_lossy().into_owned()).unwrap();
    install_core(
        &client,
        store,
        "[route]\ndefault = \"direct\"\n",
        MockTransport::new([]),
        MockTransport::new([]),
    )
    .await;

    let error = client.prepare_signin_scan().await.unwrap_err();
    assert_eq!(error.code, BridgeErrorCode::AuthenticationRequired);
    let diagnostic = ubaa_core::facade::ErrorDiagnostic::from_json(
        error.diagnostic_json.as_deref().expect("应包含诊断"),
    )
    .expect("诊断格式有效");
    assert_eq!(diagnostic.stage.as_deref(), Some("ibuaa_native"));
    assert_eq!(
        diagnostic.reason.as_deref(),
        Some("native_session_unavailable")
    );
    client.dispose().await.unwrap();
    let _ = std::fs::remove_dir_all(root);
}
