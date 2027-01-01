use super::{bhpan::Drive, common::Cli};
use ubaa_core::facade::testing::PanicTransport;
#[tokio::test]
async fn 本机日程增改查删影响空档和导出文件() {
    let cli = Cli::new(PanicTransport).await;
    let input = br#"{
        "kind":"event", "title":"draft",
        "start":"2026-05-01T09:00:00+08:00", "end":"2026-05-01T10:00:00+08:00"
    }"#;
    let created = cli
        .input(&["agenda", "create", "--input", "-"], input, 0)
        .await;
    let id = created["data"]["id"].as_str().unwrap();
    let file = cli.ctx.root().join("draft.json");
    std::fs::write(&file, input).unwrap();
    cli.run(
        &[
            "agenda",
            "edit",
            "--input",
            file.to_str().unwrap(),
            "--scope",
            "all",
            "--id",
            id,
            "--title",
            "晨会",
        ],
        0,
    )
    .await;
    let item = cli.run(&["agenda", "show", "--id", id], 0).await;
    assert_eq!(item["data"]["content"]["title"], "晨会");
    let range = r#"{"from":"2026-05-01","to":"2026-05-02"}"#;
    let slots = cli
        .run(&["agenda", "free-slots", "--input-json", range], 0)
        .await;
    assert_eq!(slots["data"]["slots"][0]["end"], "2026-05-01T09:00:00");
    let path = cli.ctx.root().join("meeting.ics");
    cli.run(
        &[
            "agenda",
            "export",
            "--input-json",
            range,
            "--output-path",
            path.to_str().unwrap(),
        ],
        0,
    )
    .await;
    assert!(
        std::fs::read_to_string(&path)
            .unwrap()
            .contains("SUMMARY:晨会")
    );
    cli.run(&["agenda", "delete", "--id", id, "--scope", "all"], 0)
        .await;
    let list = cli.run(&["agenda", "list", "--input-json", range], 0).await;
    assert_eq!(list["data"]["entries"], serde_json::json!([]));
}
#[tokio::test]
async fn 同步在云端未创建时区分拉取推送和首次创建() {
    for action in ["pull", "push", "create"] {
        let drive = Drive::default();
        let cli = Cli::new(drive.clone()).await;
        let create = action == "create";
        let result = cli
            .run(&["agenda", "sync", action], if create { 0 } else { 2 })
            .await;
        assert_eq!(
            drive
                .folders_created
                .load(std::sync::atomic::Ordering::SeqCst),
            if create { 2 } else { 0 }
        );
        assert_eq!(
            result["data"]["status"],
            if create {
                "up_to_date"
            } else {
                "needs_creation"
            }
        );
    }
}

#[tokio::test]
async fn 缓存精确查询和失效及日程来源限定均离线执行() {
    use serde_json::json;
    let cli = Cli::new(PanicTransport).await;
    for query in ["ScheduleTerms", r#"{"Grades":{"term":"2026-2027-1"}}"#] {
        let read = cli.run(&["cache", "read", "--query", query], 0).await;
        assert!(read["data"].is_null());
    }
    let invalidated = cli
        .run(
            &[
                "cache",
                "invalidate",
                "--route",
                "direct",
                "--scope",
                r#"{"kind":"evaluation"}"#,
            ],
            0,
        )
        .await;
    assert_eq!(invalidated["data"]["removed_entries"], 0);
    let args = json!({"from":"2026-05-01","to":"2026-05-02","school_cache":{"sources":["schedule"],"term":"2026-2027-1","route":"direct","ygdk":{"enabled":false,"week_done":true,"term_done":false}}});
    let list = cli
        .run(&["agenda", "list", "--input-json", &args.to_string()], 0)
        .await;
    let sources = list["data"]["sources"].as_array().unwrap();
    assert_eq!(sources.len(), 1);
    assert_eq!(sources[0]["feature"], "schedule");
    assert_eq!(sources[0]["observations"], json!([]));
    assert!(sources[0]["missing_scopes"].is_array());
}

#[tokio::test]
async fn 无待核对记录时拒绝强制重发和丢弃() {
    let drive = Drive::default();
    let cli = Cli::new(drive.clone()).await;
    cli.run(&["agenda", "sync", "force-republish"], 2).await;
    cli.run(&["agenda", "sync", "discard-pending"], 3).await;
    assert_eq!(
        drive
            .folders_created
            .load(std::sync::atomic::Ordering::SeqCst),
        0
    );
}
