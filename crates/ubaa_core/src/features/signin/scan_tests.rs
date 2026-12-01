use image::{DynamicImage, ImageFormat};
use std::io::Cursor;

use super::{
    decode_qr_image, parse_scan_qr,
    scan::{parse_scan_action_response, scan_signature},
};
use crate::error::ErrorCode;

const QR_PATH: &str = "app/course/stu_scan_sign.action";
const QR_QUERY: &str = "courseSchedId=class-fixture&timestamp=1796083200000";

#[test]
fn parses_known_qr_forms_without_using_the_source_as_a_request_target() {
    for prefix in [
        "",
        "/",
        "http://iclass.buaa.edu.cn:8081/eschool/",
        "https://iclass.buaa.edu.cn:8346/",
        "https://iclass.buaa.edu.cn:8347/",
        "https://iclass.buaa.edu.cn/",
    ] {
        let parsed = parse_scan_qr(&format!("{prefix}{QR_PATH}?{QR_QUERY}")).unwrap();
        assert_eq!(parsed.course_id, "class-fixture");
        assert_eq!(parsed.timestamp, "1796083200000");
    }
}

#[test]
fn rejects_invalid_qr_authorities_paths_and_parameters() {
    let authorities = [
        "https://evil.example/",
        "https://iclass.buaa.edu.cn.evil.example/",
        "http://127.0.0.1/",
        "https://u@iclass.buaa.edu.cn/",
        "https://@iclass.buaa.edu.cn/",
        "https://iclass.buaa.edu.cn:8181/",
        "//iclass.buaa.edu.cn/",
        "file:///",
        "https:\\\\iclass.buaa.edu.cn\\",
        "https:iclass.buaa.edu.cn/",
    ];
    for prefix in authorities {
        let error = parse_scan_qr(&format!("{prefix}{QR_PATH}?{QR_QUERY}")).unwrap_err();
        assert_eq!(error.code, ErrorCode::InvalidInput);
    }
    for query in [
        "courseSchedId=class-fixture",
        "timestamp=1796083200000",
        "courseSchedId=&timestamp=1796083200000",
        "courseSchedId=class%0Afixture&timestamp=1796083200000",
        "courseSchedId=class%26other&timestamp=1796083200000",
        "courseSchedId=class-fixture&timestamp=",
        "courseSchedId=class-fixture&timestamp=1e12",
        "courseSchedId=class-fixture&timestamp=-1",
        "courseSchedId=class-fixture&timestamp=1796083200000&timestamp=2",
        "courseSchedId=one&courseSchedId=two&timestamp=1796083200000",
    ] {
        let error = parse_scan_qr(&format!("{QR_PATH}?{query}")).unwrap_err();
        assert_eq!(error.code, ErrorCode::InvalidInput);
    }
    assert!(parse_scan_qr(&format!("{QR_PATH}.txt?{QR_QUERY}")).is_err());
}

#[test]
fn decodes_a_synthetic_png_and_rejects_invalid_or_oversized_images() {
    let png = include_bytes!("../../../../../fixtures/signin/scan-qr.png");
    assert_eq!(
        decode_qr_image(png).unwrap(),
        format!("{QR_PATH}?{QR_QUERY}")
    );

    let mut oversized_dimensions = Cursor::new(Vec::new());
    DynamicImage::new_luma8(10_000, 1)
        .write_to(&mut oversized_dimensions, ImageFormat::Png)
        .unwrap();
    for bytes in [
        b"damaged image".as_slice(),
        &png[..30],
        &vec![0; 17 * 1024 * 1024],
        oversized_dimensions.get_ref(),
    ] {
        assert_eq!(
            decode_qr_image(bytes).unwrap_err().code,
            ErrorCode::InvalidInput
        );
    }
}

#[test]
fn matches_jydsign_hmac_sha256_vector() {
    let signature = scan_signature("0123456789abcdef0123456789abcdef", "task-1", "aZ0bc123");
    assert_eq!(
        signature.as_str(),
        "91ff81e82b0518c9a5b70bd9de327c1e8b548798a51d9d2692b031bc03382f2d",
    );
}

#[test]
fn distinguishes_explicit_rejection_from_unreadable_write_results() {
    for body in [
        r#"{"STATUS":0}"#,
        r#"{"STATUS":"0","result":{"stuSignStatus":"1"}}"#,
        r#"{"STATUS":200}"#,
        r#"{"STATUS":"200","result":{"stuSignStatus":2}}"#,
        r#"{"STATUS":"success"}"#,
    ] {
        assert!(parse_scan_action_response(body.as_bytes()).unwrap().success);
    }
    for body in [
        r#"{"STATUS":2,"ERRMSG":"上游返回文本"}"#,
        r#"{"STATUS":"0","result":{"stuSignStatus":0}}"#,
    ] {
        let result = parse_scan_action_response(body.as_bytes()).unwrap();
        assert!(!result.success);
        assert_eq!(result.message, "上课未完成");
    }
    for body in [
        "{}",
        r#"{"STATUS":[]}"#,
        r#"{"STATUS":0,"result":{"stuSignStatus":null}}"#,
    ] {
        assert_eq!(
            parse_scan_action_response(body.as_bytes())
                .unwrap_err()
                .code,
            ErrorCode::OutcomeUnknown,
        );
    }
}
