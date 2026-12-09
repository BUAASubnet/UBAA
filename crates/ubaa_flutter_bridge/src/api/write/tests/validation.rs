use super::*;

#[test]
fn bridge签到坐标成对且两端包含在允许范围() {
    use crate::api::write::validation::validate_bykc_sign_request;
    for (lat, lng, kind, allowed) in [
        (None, None, 1, true),
        (Some(-90.0), Some(-180.0), 1, true),
        (Some(90.0), Some(180.0), 2, true),
        (Some(90.001), Some(180.0), 2, false),
        (Some(-90.0), Some(-180.001), 1, false),
        (Some(0.0), None, 1, false),
        (None, None, 3, false),
    ] {
        let request = BridgeBykcSignCourseRequest {
            course_id: 1,
            lat,
            lng,
            sign_type: kind,
        };
        assert_eq!(validate_bykc_sign_request(&request).is_ok(), allowed);
    }
}

async fn assert_ygdk_invalid(
    client: &BridgeClient,
    start_time: &str,
    end_time: &str,
    bytes: Vec<u8>,
    file_name: &str,
    mime_type: &str,
) {
    let error = client
        .ygdk_submit(BridgeYgdkSubmitRequest {
            target: BridgeYgdkSubmitTarget {
                classify_id: 3,
                item_id: 1,
            },
            start_time: start_time.to_owned(),
            end_time: end_time.to_owned(),
            place: None,
            share_to_square: false,
            photo: BridgePhotoUpload {
                bytes,
                file_name: file_name.to_owned(),
                mime_type: mime_type.to_owned(),
            },
        })
        .await
        .expect_err("invalid Ygdk input must be rejected before routing");
    assert_eq!(error.code, BridgeErrorCode::InvalidInput);
    assert!(error.resolved_route.is_none());
}

#[tokio::test]
async fn ygdk_submit_rejects_invalid_local_input_before_route_resolution() {
    let path = std::env::temp_dir().join(format!(
        "ubaa-bridge-ygdk-input-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::remove_dir_all(&path);
    let client = BridgeClient::open(path.to_string_lossy().into_owned()).expect("open client");
    assert_ygdk_invalid(
        &client,
        "2026-09-02 08:00",
        "2026-09-02 09:00",
        Vec::new(),
        "photo.jpg",
        "image/jpeg",
    )
    .await;
    assert_ygdk_invalid(
        &client,
        "",
        "2026-09-02 09:00",
        vec![1, 2, 3],
        "photo.jpg",
        "image/jpeg",
    )
    .await;
    for (start_time, end_time) in [
        ("2026-09-02T08:00", "2026-09-02 09:00"),
        ("2026-09-02 08:00:00", "2026-09-02 09:00"),
        ("2026-09-02 09:00", "2026-09-02 09:00"),
        ("2026-09-02 10:00", "2026-09-02 09:00"),
        ("2026-09-02 23:00", "2026-09-03 00:00"),
    ] {
        assert_ygdk_invalid(
            &client,
            start_time,
            end_time,
            vec![1, 2, 3],
            "photo.jpg",
            "image/jpeg",
        )
        .await;
    }
    for (file_name, mime_type) in [
        ("../photo.jpg", "image/jpeg"),
        ("photo\r\n.jpg", "image/jpeg"),
        (" photo.jpg", "image/jpeg"),
        ("photo.jpg ", "image/jpeg"),
        ("photo.jpg", "image/jpeg; charset=utf-8"),
        ("photo.jpg", "application/octet-stream"),
    ] {
        assert_ygdk_invalid(
            &client,
            "2026-09-02 08:00",
            "2026-09-02 09:00",
            vec![1, 2, 3],
            file_name,
            mime_type,
        )
        .await;
    }
    client.dispose().await.expect("dispose client");
    let _ = std::fs::remove_dir_all(path);
}

#[tokio::test]
async fn cgyy_submit_rejects_incomplete_request_before_route_resolution() {
    let path = std::env::temp_dir().join(format!(
        "ubaa-bridge-cgyy-input-{}-{:?}",
        std::process::id(),
        std::thread::current().id()
    ));
    let _ = std::fs::remove_dir_all(&path);
    let client = BridgeClient::open(path.to_string_lossy().into_owned()).expect("open client");
    let error = client
        .cgyy_submit_reservation(BridgeCgyySubmitReservationRequest {
            venue_site_id: 4,
            reservation_date: "2026-09-02".to_owned(),
            selections: Vec::new(),
            phone: "010-00000000".to_owned(),
            theme: "测试预约".to_owned(),
            purpose_type: 0,
            joiner_num: 0,
            activity_content: String::new(),
            joiners: String::new(),
            is_philosophy_social_sciences: false,
            is_off_school_joiner: false,
        })
        .await
        .expect_err("invalid Cgyy input must be rejected before routing");
    assert_eq!(error.code, BridgeErrorCode::InvalidInput);

    let invalid_group = client
        .cgyy_submit_reservation(BridgeCgyySubmitReservationRequest {
            venue_site_id: 4,
            reservation_date: "2026-09-02".to_owned(),
            selections: vec![BridgeCgyyReservationSelection {
                space_id: 6,
                time_id: 101,
                venue_space_group_id: Some(0),
            }],
            phone: "010-00000000".to_owned(),
            theme: "测试预约".to_owned(),
            purpose_type: 1,
            joiner_num: 1,
            activity_content: "脱敏内容".to_owned(),
            joiners: "脱敏参与者".to_owned(),
            is_philosophy_social_sciences: false,
            is_off_school_joiner: false,
        })
        .await
        .expect_err("非正数空间组必须在路线解析前拒绝");
    assert_eq!(invalid_group.code, BridgeErrorCode::InvalidInput);
    client.dispose().await.expect("dispose client");
    let _ = std::fs::remove_dir_all(path);
}

#[test]
fn 阳光打卡照片与请求debug不泄露字节文件名地点和时间() {
    use crate::api::write::validation::map_ygdk_receipt;
    let request = BridgeYgdkSubmitRequest {
        target: BridgeYgdkSubmitTarget {
            classify_id: 3,
            item_id: 1,
        },
        start_time: "2026-04-01 08:00".to_owned(),
        end_time: "2026-04-01 09:00".to_owned(),
        place: Some("脱敏操场".to_owned()),
        share_to_square: false,
        photo: BridgePhotoUpload {
            bytes: vec![255, 216, 255],
            file_name: "proof.jpg".to_owned(),
            mime_type: "image/jpeg".to_owned(),
        },
    };
    let rendered = format!("{request:?}");
    for secret in ["255", "proof.jpg", "脱敏操场", "2026-04-01"] {
        assert!(!rendered.contains(secret), "Debug 泄露 {secret}");
    }
    assert!(map_ygdk_receipt(None).is_none());
    assert!(map_ygdk_receipt(Some(0)).is_none());
    assert!(map_ygdk_receipt(Some(-1)).is_none());
    let receipt = map_ygdk_receipt(Some(41)).expect("正记录编号应生成收据");
    assert_eq!(receipt.record_id, 41);
}
