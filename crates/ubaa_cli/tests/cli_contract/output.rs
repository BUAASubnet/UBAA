use super::common::{Cli, login::LoginTransport};
use std::collections::HashSet;
use ubaa_cli::{command, ops};

fn leaves(c: &clap::Command) -> usize {
    assert!(
        !c.get_arguments()
            .any(|a| matches!(a.get_long(), Some("confirm-write" | "confirm-local-write")))
    );
    if c.has_subcommands() {
        c.get_subcommands().map(leaves).sum()
    } else {
        1
    }
}

#[test]
fn 操作目录与命令树和架构一一对应() {
    let schema = command::cli_json_schema();
    assert_eq!(schema["schemaVersion"], 29);
    let validator = jsonschema::draft202012::new(&schema).unwrap();
    for bad in [
        serde_json::json!({"op":"x","schemaVersion":29,"ok":true}),
        serde_json::json!({"op":"x","schemaVersion":29,"ok":false,"data":{}}),
        serde_json::json!({"op":"x","schemaVersion":28,"ok":true,"data":{}}),
    ] {
        assert!(!validator.is_valid(&bad));
    }
    let entries = schema["operations"].as_array().unwrap();
    assert_eq!(entries.len(), ops::catalog().len());
    let tree = command::cli();
    assert_eq!(leaves(&tree), entries.len() + 2);
    let mut ids = HashSet::new();
    let mut paths = HashSet::new();
    for entry in entries {
        let id = entry["id"].as_str().unwrap();
        assert!(ids.insert(id));
        let op = ops::find_by_id(id).unwrap();
        assert!(paths.insert(op.cli_path));
        let leaf = op
            .cli_path
            .iter()
            .fold(&tree, |cmd, word| cmd.find_subcommand(word).unwrap());
        assert!(!leaf.has_subcommands());
        assert_eq!(entry["cli_path"], serde_json::json!(op.cli_path));
        for key in ["input_schema", "output_schema"] {
            jsonschema::draft202012::new(&entry[key]).unwrap();
        }
    }
    assert_eq!(
        tree.find_subcommand("mcp")
            .unwrap()
            .get_subcommands()
            .map(clap::Command::get_name)
            .collect::<Vec<_>>(),
        ["serve"]
    );
}
#[tokio::test]
async fn 标准输入登录后可查询资料() {
    let cli = Cli::open(LoginTransport::default(), None).await;
    cli.input(
        &[
            "auth",
            "login",
            "--username",
            "fixture-user",
            "--password-stdin",
        ],
        b"synthetic-only\r\n",
        0,
    )
    .await;
    let user = cli.run(&["user", "show"], 0).await;
    assert_eq!(user["data"]["username"], "fixture-user");
    assert_eq!(user["meta"]["usedFallback"], false);
}

#[tokio::test]
async fn 操作输入拒绝未知字段及冲突来源() {
    use ubaa_core::facade::testing::PanicTransport;
    let cli = Cli::new(PanicTransport).await;
    for args in [
        vec![
            "evaluation",
            "submit",
            "--input-json",
            r#"{"pending":true,"targets":[]}"#,
        ],
        vec![
            "bykc",
            "select",
            "--input-json",
            r#"{"course_id":42,"unknown":"synthetic-only"}"#,
        ],
        vec!["auth", "login", "--input", "-", "--password-stdin"],
        vec!["agenda", "create", "--input", "-", "--input-json", "{}"],
    ] {
        let result = cli.input(&args, b"{}", 2).await;
        assert_eq!(result["error"]["code"], "invalid_input");
        assert!(result.get("data").is_none());
    }
}
