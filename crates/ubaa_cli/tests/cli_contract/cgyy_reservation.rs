use serde_json::Value;
use ubaa_cli::command::CliFeature;

#[test]
fn 场馆预约标准输入拒绝_core_内部验证码字段() {
    let body = r#"{
                "venueSiteId": 4,
                "reservationDate": "2026-09-05",
                "selections": [{"spaceId": 6, "timeId": 242, "venueSpaceGroupId": 9}],
                "phone": "010-00000000",
                "theme": "脱敏主题",
                "purposeType": 1,
                "joinerNum": 1,
                "activityContent": "脱敏活动内容",
                "joiners": "脱敏参与人",
                "isPhilosophySocialSciences": false,
                "isOffSchoolJoiner": false,
                "captchaVerification": "private-verification",
                "captchaPointJson": "private-point-json",
                "captchaToken": "private-captcha-token",
                "captchaSecretKey": "private-secret-key",
                "captchaOriginalImageBase64": "private-original-image",
                "captchaJigsawImageBase64": "private-jigsaw-image"
            }"#;
    let plan = ubaa_cli::command::parse([
        "ubaa-cli",
        "--json",
        "cgyy",
        "submit",
        "--request-stdin",
        "--confirm-write",
    ])
    .unwrap();
    let error = ubaa_cli::command::prepare_input(
        plan,
        &mut std::io::Cursor::new(body.as_bytes()),
        &ubaa_cli::command::CommandControl::default(),
    )
    .err()
    .expect("内部验证码字段必须在材料初始化前拒绝");
    let (mut stdout, mut stderr) = (Vec::new(), Vec::new());
    assert_eq!(
        ubaa_cli::command::render_startup_error(
            true,
            CliFeature::Cgyy,
            error,
            &mut stdout,
            &mut stderr
        ),
        2
    );
    let value: Value = serde_json::from_slice(&stdout).unwrap();
    assert_eq!(value["error"]["code"], "invalid_input");
    assert_eq!(value["meta"]["feature"], "cgyy");
    assert_eq!(stderr.len(), 0);
    for forbidden in [
        "private-verification",
        "private-point-json",
        "private-captcha-token",
        "private-secret-key",
        "private-original-image",
        "private-jigsaw-image",
    ] {
        assert!(!String::from_utf8_lossy(&stdout).contains(forbidden));
    }
}
