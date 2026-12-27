use serde_json::Value;

use super::auth::extract_login_token;
use super::calendar::normalize_datetime;
use super::crypto::encrypt_param;
use super::list::AssignmentPageRequest;
use super::parser::{
    AssignmentPage, DetailRaw, SubmissionRaw, map_submission_status, merge_detail, normalize_score,
    parse_envelope, resolve_role_code, summary,
};
use crate::domain::SpocSubmissionStatus;

#[test]
fn 文件提交资格取决于方式小组和实际次数上限() {
    for (modes, kind, limit, allowed) in [
        ("1,5", "1", "9999", true),
        ("5", "1", "3", true),
        ("1", "1", "3", false),
        ("5", "2", "3", false),
        ("5", "1", "2", false),
    ] {
        let raw = serde_json::from_value(serde_json::json!({"id":"a","zymc":"练习","sskcid":"c","bhtjlx":modes,"zylx":kind,"xztjcs":limit,"xzwjlx":".PDF"})).unwrap();
        let base = summary(
            "a".into(),
            "c".into(),
            "课程".into(),
            "练习".into(),
            None,
            None,
        );
        let record = serde_json::from_value(serde_json::json!({"ytjcs":"2"})).unwrap();
        let detail = merge_detail("a", &base, &raw, Some(&record)).unwrap();
        assert_eq!(detail.submit_action.is_some(), allowed);
        assert_eq!(detail.submit_unavailable_reason.is_some(), !allowed);
    }
}

#[test]
fn 末片吸收余数且不产生空片() {
    for (size, count, last) in [
        (1, 1, 1),
        (2_048_000, 1, 2_048_000),
        (4_095_999, 1, 4_095_999),
        (4_096_000, 2, 2_048_000),
        (104_857_600, 51, 2_457_600),
    ] {
        assert_eq!(super::submit::chunk_count(size), count);
        assert_eq!(super::submit::chunk_len(size, count), last);
    }
}

#[test]
fn 非法时区前缀按冻结失败回退而非解释为有效时间() {
    assert_eq!(
        normalize_datetime(Some("2026-03-31T15:59:59junkZ")).as_deref(),
        Some("2026-03-31 15:59:59junkZ")
    );
}

#[test]
fn 标准时区转换跨年闰日与兼容文本保持冻结语义() {
    for (input, expected) in [
        ("2025-12-31T20:00:00Z", "2026-01-01 04:00:00"),
        ("2024-02-29T20:00:00-04:00", "2024-03-01 08:00:00"),
        ("2026-03-31T15:59:59.123+08:00", "2026-03-31 15:59:59"),
        (
            "2026-03-31T15:59:59.123garbage+08:00",
            "2026-03-31 15:59:59",
        ),
        ("2026-02-30T15:59:59Z", "2026-02-30 15:59:59Z"),
        ("2026-03-31T23:59:60Z", "2026-03-31 23:59:60Z"),
        ("2026-03-31 15:59:59Z", "2026-03-31 15:59:59Z"),
        ("  upstream-fixture  ", "upstream-fixture"),
    ] {
        assert_eq!(normalize_datetime(Some(input)).as_deref(), Some(expected));
    }
    assert_eq!(normalize_datetime(None), None);
    assert_eq!(normalize_datetime(Some("  ")), None);
}

#[test]
fn 带符号前导零的十位年份仍按普通年份规范化() {
    assert_eq!(
        normalize_datetime(Some("+0000002026-03-31T00:00:00Z")).as_deref(),
        Some("2026-03-31 08:00:00")
    );
    for raw in [
        "+00000002026-03-31T00:00:00Z",
        "+2000002026-03-31T00:00:00Z",
        "+2026-03-31T00:00:00Z",
        "+1000000000-03-31T00:00:00Z",
    ] {
        assert_eq!(normalize_datetime(Some(raw)), Some(raw.replace('T', " ")));
    }
}

#[test]
fn 冻结_instant支持短偏移秒偏移小写分隔并拒绝超界偏移() {
    for (input, expected) in [
        ("2026-03-31t15:59:59z", "2026-03-31 23:59:59"),
        ("2026-03-31T15:59:59+01", "2026-03-31 22:59:59"),
        ("2026-03-31T15:59:59+03:30:20", "2026-03-31 20:29:39"),
        ("2026-03-31T15:59:59+18:01", "2026-03-31 15:59:59+18:01"),
        ("1990-07-01T00:00:00Z", "1990-07-01 09:00:00"),
    ] {
        assert_eq!(normalize_datetime(Some(input)).as_deref(), Some(expected));
    }
}

#[test]
fn frozen_crypto_and_mapping_vectors_are_preserved() {
    let plain = r#"{"pageSize":15,"pageNum":1,"sqlid":"1713252980496efac7d5d9985e81693116d3e8a52ebf2b","xnxq":"2025-20262","kcid":"","yzwz":""}"#;
    let encrypted = "hkJ9jAFVEMFUgJEjbOLv4eRZqXHIsmF+WbYaG1ipT1L1N+BbxRXtBj6Gcjri4Mo+y6q22/FkNm/isiC2+B+/hNejBx2cQJfNp9zoxorVJBa86sID0ROtPQ/2V07JCmVC3qsgIWBokL7EYyiPfilw+0ryJ6e61jRnLn90sQFosew=";

    assert_eq!(encrypt_param(plain), encrypted);
    assert_eq!(
        normalize_datetime(Some("2026-03-31T15:59:59.000+00:00")).as_deref(),
        Some("2026-03-31 23:59:59")
    );
    assert_eq!(
        normalize_datetime(Some("2026-03-24 16:00:00")).as_deref(),
        Some("2026-03-24 16:00:00")
    );
    assert_eq!(normalize_score(Some("Pass")).as_deref(), Some("Pass"));
    assert_eq!(
        normalize_datetime(Some("upstream-fixture")).as_deref(),
        Some("upstream-fixture")
    );
    let unknown = summary(
        "assignment-1".into(),
        "course-1".into(),
        "Fixture Course".into(),
        "Fixture Assignment".into(),
        Some("9"),
        None,
    );
    assert_eq!(unknown.submission_status_text, "未知状态(9)");
    assert_eq!(
        map_submission_status(Some("已提交"), true),
        SpocSubmissionStatus::Submitted
    );
    assert_eq!(
        map_submission_status(Some("未提交"), true),
        SpocSubmissionStatus::Unsubmitted
    );
}

#[test]
fn only_code_200_is_a_success_envelope() {
    let error = parse_envelope::<Value>(r#"{"code":0,"content":{}}"#)
        .expect_err("the frozen implementation accepts only code 200");

    assert_eq!(error.code, crate::error::ErrorCode::BusinessRejected);
}

#[test]
fn malformed_json_is_never_classified_from_token_text() {
    let error = parse_envelope::<Value>(r#"{"code":200,"content":"token""#)
        .expect_err("malformed JSON must remain a parser failure");

    assert_eq!(error.code, crate::error::ErrorCode::ParseError);
}

#[test]
fn assignment_page_strictly_types_frozen_metadata_and_assignment_term() {
    for body in [
        r#"{"code":200,"content":{"total":"0","pageNum":1,"pageSize":15,"pages":1,"hasNextPage":false,"list":[]}}"#,
        r#"{"code":200,"content":{"total":0,"pageNum":"1","pageSize":15,"pages":1,"hasNextPage":false,"list":[]}}"#,
        r#"{"code":200,"content":{"total":0,"pageNum":1,"pageSize":"15","pages":1,"hasNextPage":false,"list":[]}}"#,
        r#"{"code":200,"content":{"total":1,"pageNum":1,"pageSize":15,"pages":1,"hasNextPage":false,"list":[{"zyid":"a1","zymc":"Fixture","xnxq":7}]}}"#,
    ] {
        let error = parse_envelope::<AssignmentPage>(body)
            .expect_err("mistyped frozen page fields must not be ignored");
        assert_eq!(error.code, crate::error::ErrorCode::UpstreamChanged);
    }
}

#[test]
fn assignment_page_uses_the_complete_frozen_defaults() {
    let page = parse_envelope::<AssignmentPage>(r#"{"code":200,"content":{}}"#)
        .expect("the frozen page DTO supplies defaults for every pagination field");

    assert_eq!(page.total, 0);
    assert_eq!(page.page_num, 1);
    assert_eq!(page.page_size, 15);
    assert_eq!(page.pages, 1);
    assert!(!page.has_next_page);
    assert_eq!(page.list.len(), 0);
}

#[test]
fn detail_requires_title_and_strict_optional_course_id() {
    for body in [
        r#"{"code":200,"content":{"id":"a1"}}"#,
        r#"{"code":200,"content":{"id":"a1","zymc":7}}"#,
        r#"{"code":200,"content":{"id":"a1","zymc":"Fixture","sskcid":7}}"#,
    ] {
        let error = parse_envelope::<DetailRaw>(body)
            .expect_err("frozen detail identity fields must be strictly typed");
        assert_eq!(error.code, crate::error::ErrorCode::UpstreamChanged);
    }
}

#[test]
fn cas_token_requires_the_exact_landing_path() {
    assert_eq!(
        extract_login_token(
            "https://spoc.buaa.edu.cn/spocnew/cas?token=fixture-token",
            crate::domain::ConnectionMode::Direct,
        )
        .as_deref(),
        Some("fixture-token")
    );
    assert!(
        extract_login_token(
            "https://spoc.buaa.edu.cn/not-spocnew/cas?token=fixture-token",
            crate::domain::ConnectionMode::Direct,
        )
        .is_none()
    );
    assert!(
        extract_login_token(
            "https://spoc.buaa.edu.cn/spocnew/cas-extra?token=fixture-token",
            crate::domain::ConnectionMode::Direct,
        )
        .is_none()
    );
}

#[test]
fn cas_token_is_bound_to_the_expected_host_and_route() {
    let direct = "https://spoc.buaa.edu.cn/spocnew/cas?token=fixture-token";
    let gateway = crate::connection::to_webvpn_url(direct).unwrap();
    let evil = "https://evil.example/spocnew/cas?token=fixture-token";
    let gateway_evil = crate::connection::to_webvpn_url(evil).unwrap();

    assert!(
        extract_login_token(evil, crate::domain::ConnectionMode::Direct).is_none(),
        "the path alone must not authorize a terminal host"
    );
    assert!(
        extract_login_token(&gateway, crate::domain::ConnectionMode::Direct).is_none(),
        "Direct must not consume a gateway-routed terminal"
    );
    assert!(
        extract_login_token(direct, crate::domain::ConnectionMode::WebVpn).is_none(),
        "WebVPN must not consume a direct terminal"
    );
    assert_eq!(
        extract_login_token(&gateway, crate::domain::ConnectionMode::WebVpn).as_deref(),
        Some("fixture-token")
    );
    assert!(extract_login_token(&gateway_evil, crate::domain::ConnectionMode::WebVpn).is_none());
}

#[test]
fn cas_token拒绝用户信息和非默认端口的认证落点() {
    for candidate in [
        "https://user@spoc.buaa.edu.cn/spocnew/cas?token=fixture-token",
        "https://spoc.buaa.edu.cn:8443/spocnew/cas?token=fixture-token",
        "http://d.buaa.edu.cn/spocnew/cas?token=fixture-token",
        "https://D.BUAA.EDU.CN:8443/spocnew/cas?token=fixture-token",
    ] {
        assert!(
            extract_login_token(candidate, crate::domain::ConnectionMode::WebVpn).is_none(),
            "不应从非法认证落点提取 SPOC token: {candidate}"
        );
    }
}

#[test]
fn role_code_accepts_primitive_and_array_shapes() {
    for (body, expected) in [
        (r#"{"jsdm":"01"}"#, "01"),
        (r#"{"rolecode":"02"}"#, "02"),
        (r#"{"rolecode":["", "03"]}"#, "03"),
        (r#"{"jsdmList":"04"}"#, "04"),
        (r#"{"jsdmList":["05"]}"#, "05"),
        (r#"{"rolecode":6}"#, "6"),
        (r#"{"jsdmList":[false]}"#, "false"),
    ] {
        let value: Value = serde_json::from_str(body).unwrap();
        assert_eq!(resolve_role_code(&value).as_deref(), Some(expected));
    }
}

#[test]
fn global_page_plaintext_has_the_frozen_field_order_and_empty_filters() {
    let request = AssignmentPageRequest::new("2025-20262", 1);

    assert_eq!(
        serde_json::to_string(&request).unwrap(),
        r#"{"pageSize":15,"pageNum":1,"sqlid":"1713252980496efac7d5d9985e81693116d3e8a52ebf2b","xnxq":"2025-20262","kcid":"","yzwz":""}"#
    );
}

#[test]
fn aligned_plaintext_uses_the_frozen_no_extra_block_zero_padding() {
    assert_eq!(
        encrypt_param("1234567890abcdef"),
        "Df9tLndii11SqqHdmdu/fg=="
    );
}

#[test]
fn detail_requires_its_upstream_id() {
    let error = parse_envelope::<DetailRaw>(
        r#"{"code":200,"content":{"zymc":"Fixture","zynr":"<p>safe</p>"}}"#,
    )
    .expect_err("a detail without its frozen id field is not valid");

    assert_eq!(error.code, crate::error::ErrorCode::UpstreamChanged);
}

#[test]
fn public_detail_serialization_contains_plain_text_only() {
    let base = summary(
        "assignment-1".into(),
        "course-1".into(),
        "Fixture Course".into(),
        "Fixture Assignment".into(),
        None,
        Some("100"),
    );
    let value = serde_json::to_value(super::detail(
        &base,
        Some("<p>Fixture <strong>content</strong></p>"),
    ))
    .unwrap();

    assert_eq!(value["contentPlainText"], "Fixture content");
    assert!(value.get("contentHtml").is_none());
}

#[test]
fn empty_submission_is_unknown_and_detail_fields_fall_back_to_summary() {
    let mut base = summary(
        "assignment-1".into(),
        "course-1".into(),
        "Fixture Course".into(),
        "Fixture Assignment".into(),
        Some("未做"),
        Some("80"),
    );
    base.start_time = Some("2026-03-01 08:00:00".into());
    base.due_time = Some("2026-03-31 23:59:59".into());
    let raw: DetailRaw = serde_json::from_value(serde_json::json!({"id":"assignment-1","zymc":"Fixture Assignment","zynr":"<p>Fixture</p>","sskcid":"course-1"})).unwrap();
    let empty_submission: SubmissionRaw = serde_json::from_str("{}").unwrap();

    let detail = merge_detail("assignment-1", &base, &raw, Some(&empty_submission)).unwrap();

    assert_eq!(
        detail.submission_status,
        crate::domain::SpocSubmissionStatus::Unknown
    );
    assert_eq!(detail.submission_status_text, "未知状态");
    assert!(detail.attachment.is_none() && detail.submitted_file.is_none());
    assert_eq!(detail.score.as_deref(), Some("80"));
    assert_eq!(detail.start_time.as_deref(), Some("2026-03-01 08:00:00"));
    assert_eq!(detail.due_time.as_deref(), Some("2026-03-31 23:59:59"));
}

#[test]
fn blank_list_status_and_blank_detail_score_follow_frozen_fallbacks() {
    let mut base = summary(
        "assignment-1".into(),
        "course-1".into(),
        "Fixture Course".into(),
        "Fixture Assignment".into(),
        Some("  "),
        Some("80"),
    );
    assert_eq!(
        base.submission_status,
        crate::domain::SpocSubmissionStatus::Unsubmitted
    );
    let raw: DetailRaw = serde_json::from_value(serde_json::json!({"id":"assignment-1","zymc":"Fixture Assignment","zyfs":"  ","sskcid":"course-1"})).unwrap();
    base.score = Some("80".into());

    let detail = merge_detail("assignment-1", &base, &raw, None).unwrap();

    assert_eq!(detail.score.as_deref(), Some("80"));
}

#[test]
fn detail_enrichment_cannot_replace_summary_identity_fields() {
    let base = summary(
        "assignment-1".into(),
        "summary-course".into(),
        "Fixture Course".into(),
        "Summary title".into(),
        None,
        None,
    );
    let raw: DetailRaw = serde_json::from_value(
        serde_json::json!({"id":"assignment-1","zymc":"Detail title","sskcid":"detail-course"}),
    )
    .unwrap();

    let detail = merge_detail("assignment-1", &base, &raw, None).unwrap();

    assert_eq!(detail.assignment_id, "assignment-1");
    assert_eq!(detail.course_id, "summary-course");
    assert_eq!(detail.title, "Summary title");
}

#[test]
fn envelope_auth_marker_outside_message_is_still_retryable_authentication() {
    let error = parse_envelope::<Value>(r#"{"code":401,"content":{"reason":"token expired"}}"#)
        .expect_err("the frozen classifier scans the complete response body");

    assert_eq!(error.code, crate::error::ErrorCode::AuthenticationRequired);
}

#[test]
fn invalidated_login_generation_cannot_repopulate_route_credentials() {
    let state = crate::features::state::RouteFeatureState::default();
    let generation = state.spoc.generation();
    state.clear();

    let stored = state.spoc.store_credential(
        generation,
        super::SpocCredential {
            token: "stale-token".into(),
            role: "01".into(),
        },
    );

    assert!(!stored);
    assert!(state.spoc.credential().is_none());
}

#[test]
fn 纯文本解码命名与数字实体() {
    assert_eq!(
        super::to_plain_text(
            "<p>&ldquo;通知&rdquo; &rarr; 第一步&mdash;完成&hellip; A&middot;B &#x4E2D;&#25991; &amp;</p>"
        )
        .as_deref(),
        Some("“通知” → 第一步—完成… A·B 中文 &")
    );
}

#[test]
fn 纯文本以块级边界分行且不留空行() {
    let html = "<div>  第一段  </div>\n<p>第二段<br/>第三行</p>\
                <ul><li>甲</li><li>乙</li></ul><p>&nbsp;</p><p><br></p><p>结尾</p>";
    assert_eq!(
        super::to_plain_text(html).as_deref(),
        Some("第一段\n第二段\n第三行\n甲\n乙\n结尾")
    );
}

#[test]
fn 纯文本保留原有换行且行内标签不插入空格() {
    assert_eq!(
        super::to_plain_text("第一行\r\n\r\n  北<strong>航</strong>  ").as_deref(),
        Some("第一行\n北航")
    );
    assert_eq!(
        super::to_plain_text("<style>p{}</style><script>x()</script>正文").as_deref(),
        Some("正文")
    );
    assert_eq!(super::to_plain_text("<p>&nbsp;</p>\n<br>"), None);
}

#[test]
fn diagnostics_contract_spoc失败内容不使用成功详情类型解码() {
    let error = parse_envelope::<Vec<Value>>(
        r#"{"code":12,"msg":"synthetic-private","content":"failure"}"#,
    )
    .unwrap_err();
    assert_eq!(
        serde_json::to_value(error.code).unwrap(),
        "business_rejected"
    );
    assert_eq!(error.diagnostic().upstream_code, Some(12));
    assert!(
        !error
            .diagnostic()
            .to_json()
            .unwrap()
            .contains("synthetic-private")
    );
}

#[test]
fn diagnostics_contract_spoc区分无效json和有效json中的错误类型() {
    use crate::error::ErrorCode;
    let error =
        parse_envelope::<Vec<Value>>(r#"{"code":200,"content":"not-an-array"}"#).unwrap_err();
    assert_eq!(error.code, ErrorCode::UpstreamChanged);
    assert_eq!(
        error
            .diagnostic()
            .json_types
            .get("content")
            .map(String::as_str),
        Some("string")
    );
    let error = parse_envelope::<Vec<Value>>(r#"{"code":"#).unwrap_err();
    assert_eq!(error.code, ErrorCode::ParseError);
}

fn synthetic_spoc_jwt(exp: i64) -> String {
    use base64::Engine as _;
    use flate2::{Compression, write::ZlibEncoder};
    use std::io::Write as _;

    let header =
        base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(br#"{"alg":"HS256","zip":"DEF"}"#);
    let mut encoder = ZlibEncoder::new(Vec::new(), Compression::default());
    encoder
        .write_all(format!(r#"{{"iat":{},"exp":{}}}"#, exp - 18000, exp).as_bytes())
        .unwrap();
    let payload =
        base64::engine::general_purpose::URL_SAFE_NO_PAD.encode(encoder.finish().unwrap());
    format!("{header}.{payload}.synthetic-sig")
}

#[tokio::test]
async fn 缓存spoc凭据遇到querykclb_500_json自动淘汰并刷新重试成功() {
    use crate::domain::ConnectionMode;
    use crate::facade::testing::FnTransport;
    use crate::ports::{HttpRequest, HttpResponse};
    use crate::runtime::ClientRuntime;
    use crate::session::FileSessionStore;
    use crate::session::business_cache::{BusinessMaterial, BusinessScope, BusinessSessionCache};
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    let dir = ubaa_test_support::test_temp_dir("spoc-500-recover").unwrap();
    let store = FileSessionStore::new(&dir).unwrap();
    let cas_calls = Arc::new(AtomicUsize::new(0));
    let cas_calls_clone = Arc::clone(&cas_calls);
    let transport = FnTransport(move |request: HttpRequest| {
        let url = url::Url::parse(&request.url).unwrap();
        match url.path() {
            "/spocnewht/cas" => {
                cas_calls_clone.fetch_add(1, Ordering::SeqCst);
                let mut resp = HttpResponse::new(302, request.url, Vec::new());
                resp.headers.insert(
                    "Location".into(),
                    vec!["https://spoc.buaa.edu.cn/spocnew/cas?token=fresh-token".into()],
                );
                Ok(resp)
            }
            "/spocnewht/sys/casLogin" => Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"code":200,"content":{"jsdm":"01"}}"#.to_vec(),
            )),
            "/spocnewht/jxkj/queryKclb" => {
                if request.headers.get("Token").map(String::as_str) == Some("Inco-stale-token") {
                    Ok(HttpResponse::new(
                        500,
                        request.url,
                        r#"{"code":0,"msg":"未知异常错误","msg_en":null,"content":null}"#
                            .as_bytes()
                            .to_vec(),
                    ))
                } else {
                    Ok(HttpResponse::new(
                        200,
                        request.url,
                        r#"{"code":200,"msg":"操作成功","content":[{"kcid":"c1","kcmc":"课程一","skjs":"教师","jw_kcdm":"CS01"}]}"#
                            .as_bytes()
                            .to_vec(),
                    ))
                }
            }
            other => panic!("意外请求路径: {other}"),
        }
    });

    let mut runtime = ClientRuntime::new(ConnectionMode::Direct, transport, store.clone()).unwrap();
    runtime.refresh_authentication(&mut || {}).unwrap();
    runtime.remember_account_name(Some("fixture-user"));
    let cache = Arc::new(BusinessSessionCache::new(&store));
    *runtime.shared.business_sessions.write().unwrap() = Some(Arc::clone(&cache));

    let cached_cred = super::SpocCredential::new("stale-token".into(), "01".into());
    let now = crate::runtime::now_seconds_at(runtime.now()).unwrap();
    let state = runtime.feature_state();
    assert!(state.spoc.store_credential_with_lease(
        state.spoc.generation(),
        cached_cred.clone(),
        now,
        now + 3600,
    ));
    runtime.persist_business_session();
    cache.wait_for_pending_writes();

    let courses = super::scan::courses(&mut runtime, "2026-20271")
        .await
        .expect("缓存凭据遇 500 JSON 应自动刷新并成功读取课程");
    assert_eq!(courses.0.len(), 1);
    assert_eq!(cas_calls.load(Ordering::SeqCst), 1);
    assert_eq!(
        runtime.feature_state().spoc.credential().unwrap().token,
        "fresh-token"
    );

    cache.wait_for_pending_writes();
    let (_, seeds) = cache.seeds("fixture-user", ConnectionMode::Direct, now + 1);
    assert!(
        !matches!(
            seeds[BusinessScope::Spoc as usize].material,
            Some(BusinessMaterial::Spoc(ref value)) if value == &cached_cred
        ),
        "旁车中的失效凭据应已被淘汰"
    );
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn 新签发spoc凭据仍遇500_json不重复登录不伤主会话且定位调用行() {
    use crate::domain::ConnectionMode;
    use crate::error::ErrorCode;
    use crate::facade::testing::FnTransport;
    use crate::ports::{HttpRequest, HttpResponse};
    use crate::runtime::ClientRuntime;
    use crate::session::FileSessionStore;
    use std::sync::{
        Arc,
        atomic::{AtomicUsize, Ordering},
    };

    let dir = ubaa_test_support::test_temp_dir("spoc-500-fresh-no-retry").unwrap();
    let store = FileSessionStore::new(&dir).unwrap();
    let cas_calls = Arc::new(AtomicUsize::new(0));
    let cas_calls_clone = Arc::clone(&cas_calls);
    let transport = FnTransport(move |request: HttpRequest| {
        let url = url::Url::parse(&request.url).unwrap();
        match url.path() {
            "/spocnewht/cas" => {
                cas_calls_clone.fetch_add(1, Ordering::SeqCst);
                let mut resp = HttpResponse::new(302, request.url, Vec::new());
                resp.headers.insert(
                    "Location".into(),
                    vec!["https://spoc.buaa.edu.cn/spocnew/cas?token=fresh-token".into()],
                );
                Ok(resp)
            }
            "/spocnewht/sys/casLogin" => Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"code":200,"content":{"jsdm":"01"}}"#.to_vec(),
            )),
            "/spocnewht/jxkj/queryKclb" => Ok(HttpResponse::new(
                500,
                request.url,
                r#"{"code":0,"msg":"未知异常错误","msg_en":null,"content":null}"#
                    .as_bytes()
                    .to_vec(),
            )),
            other => panic!("不应触发额外请求（含 UC 校验）: {other}"),
        }
    });

    let mut runtime = ClientRuntime::new(ConnectionMode::Direct, transport, store).unwrap();
    runtime.refresh_authentication(&mut || {}).unwrap();

    let error = super::scan::courses(&mut runtime, "2026-20271")
        .await
        .err()
        .expect("真实上游 500 应返回 UpstreamUnavailable");
    assert_eq!(error.code, ErrorCode::UpstreamUnavailable);
    assert_eq!(cas_calls.load(Ordering::SeqCst), 1);
    assert!(runtime.has_local_session());
    assert!(
        error
            .diagnostic()
            .source
            .starts_with("crates/ubaa_core/src/features/spoc/list.rs:"),
        "source 应指向具体调用点，实际: {}",
        error.diagnostic().source
    );
    std::fs::remove_dir_all(dir).unwrap();
}

#[tokio::test]
async fn 内存已过期spoc_jwt直接重新登录而不发送旧令牌() {
    use crate::domain::ConnectionMode;
    use crate::facade::testing::FnTransport;
    use crate::ports::{HttpRequest, HttpResponse};
    use crate::runtime::ClientRuntime;
    use crate::session::FileSessionStore;

    let dir = ubaa_test_support::test_temp_dir("spoc-expired-jwt-skip").unwrap();
    let store = FileSessionStore::new(&dir).unwrap();
    let now = chrono::Utc::now().timestamp();
    let expired_jwt = synthetic_spoc_jwt(now - 60);
    let fresh_jwt = synthetic_spoc_jwt(now + 18000);
    let expired_header = format!("Inco-{expired_jwt}");
    let fresh_location = format!("https://spoc.buaa.edu.cn/spocnew/cas?token={fresh_jwt}");

    let transport = FnTransport(move |request: HttpRequest| {
        let url = url::Url::parse(&request.url).unwrap();
        match url.path() {
            "/spocnewht/cas" => {
                let mut resp = HttpResponse::new(302, request.url, Vec::new());
                resp.headers
                    .insert("Location".into(), vec![fresh_location.clone()]);
                Ok(resp)
            }
            "/spocnewht/sys/casLogin" => Ok(HttpResponse::new(
                200,
                request.url,
                br#"{"code":200,"content":{"jsdm":"01"}}"#.to_vec(),
            )),
            "/spocnewht/jxkj/queryKclb" => {
                assert_ne!(
                    request.headers.get("Token").map(String::as_str),
                    Some(expired_header.as_str()),
                    "不应使用已过期的 JWT 发送业务请求"
                );
                Ok(HttpResponse::new(
                    200,
                    request.url,
                    r#"{"code":200,"msg":"操作成功","content":[{"kcid":"c1","kcmc":"课程一","skjs":"教师","jw_kcdm":"CS01"}]}"#
                        .as_bytes()
                        .to_vec(),
                ))
            }
            other => panic!("意外请求路径: {other}"),
        }
    });

    let mut runtime = ClientRuntime::new(ConnectionMode::Direct, transport, store).unwrap();
    runtime.refresh_authentication(&mut || {}).unwrap();
    let state = runtime.feature_state();
    assert!(state.spoc.store_credential(
        state.spoc.generation(),
        super::SpocCredential::new(expired_jwt, "01".into()),
    ));

    let courses = super::scan::courses(&mut runtime, "2026-20271")
        .await
        .expect("过期 JWT 应直接刷新并成功");
    assert_eq!(courses.0.len(), 1);
    std::fs::remove_dir_all(dir).unwrap();
}
