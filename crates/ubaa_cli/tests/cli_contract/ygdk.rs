use clap::Parser;
use std::path::Path;
use ubaa_cli::command::Cli;

fn submit_arguments(
    photo: &Path,
    classify_id: i32,
    item_id: i32,
    start_time: &str,
    end_time: &str,
) -> Vec<String> {
    [
        "ubaa-cli".to_owned(),
        "--json".to_owned(),
        "ygdk".to_owned(),
        "submit".to_owned(),
        format!("--classify-id={classify_id}"),
        format!("--item-id={item_id}"),
        "--start-time".to_owned(),
        start_time.to_owned(),
        "--end-time".to_owned(),
        end_time.to_owned(),
        "--place".to_owned(),
        " 脱敏地点 ".to_owned(),
        "--photo".to_owned(),
        photo.to_string_lossy().into_owned(),
        "--share-to-square".to_owned(),
        "--confirm-write".to_owned(),
    ]
    .into()
}

#[test]
fn 阳光打卡提交命令强制显式typed目标且debug不泄露本地输入() {
    let photo = Path::new("private-photo.JPG");
    let arguments = submit_arguments(photo, 11, 22, "2026-04-01 08:00", "2026-04-01 09:00");
    let cli = Cli::try_parse_from(&arguments).unwrap();
    let debug = format!("{cli:?}");

    for private in [
        "2026-04-01 08:00",
        "2026-04-01 09:00",
        "脱敏地点",
        "private-photo.JPG",
        &photo.to_string_lossy(),
    ] {
        assert!(!debug.contains(private), "Debug 泄露了 {private}");
    }

    for missing_flag in ["--classify-id=", "--item-id="] {
        let flag = arguments
            .iter()
            .position(|value| value.starts_with(missing_flag))
            .unwrap();
        let mut missing = arguments.clone();
        missing.remove(flag);
        assert!(Cli::try_parse_from(missing).is_err());
    }
}

#[test]
fn 照片扩展名含非法字符时在准备阶段拒绝且不回显路径() {
    let root = ubaa_test_support::test_temp_dir("ygdk-extension").unwrap();
    let photo = root.path().join("private-photo.bad;param");
    std::fs::write(&photo, b"synthetic-photo").unwrap();
    let cli = Cli::try_parse_from(submit_arguments(
        &photo,
        11,
        22,
        "2026-04-01 08:00",
        "2026-04-01 09:00",
    ))
    .unwrap();
    let error = ubaa_cli::command::prepare_input(
        cli.into(),
        &mut std::io::empty(),
        &ubaa_cli::command::CommandControl::default(),
    )
    .err()
    .expect("不应接受带参数的图片扩展名");
    assert_eq!(error.code, ubaa_core::facade::ErrorCode::InvalidInput);
    assert!(!error.message.contains("private-photo"));
    assert!(!error.message.contains("bad;param"));
}
