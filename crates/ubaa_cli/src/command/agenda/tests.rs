use super::*;
use crate::command::{CommandControl, parse, prepare_input};
use std::{io::Cursor, path::PathBuf};
use ubaa_core::facade::{AgendaStore, SharedAccountGuard};

struct Fixture {
    root: PathBuf,
    store: AgendaStore,
    scope: SharedAccountGuard,
    _temp: ubaa_test_support::TestTempDir,
}
fn fixture_directory() -> ubaa_test_support::TestTempDir {
    ubaa_test_support::test_temp_dir("ubaa_cli_command_agenda").unwrap()
}

#[test]
fn fixture_directory_is_under_test_tmp() {
    let directory = fixture_directory();
    let directory_path = directory.path();
    let expected_root = std::env::var_os("UBAA_TEST_TMP")
        .filter(|path| !path.is_empty())
        .map_or_else(
            || PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../target/test_tmp"),
            PathBuf::from,
        );
    std::fs::create_dir_all(&expected_root).unwrap();
    assert!(
        directory_path.starts_with(expected_root.canonicalize().unwrap()),
        "{directory_path:?}"
    );
    let path = directory_path.to_path_buf();
    drop(directory);
    assert!(!path.exists());
}

impl Fixture {
    fn new() -> Self {
        let temp = fixture_directory();
        let root = temp.path().to_path_buf();
        std::fs::create_dir_all(root.join("data")).unwrap();
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            std::fs::write(root.join(name), value).unwrap();
        }
        let scope = SharedAccountGuard::new(&root, 1).unwrap();
        let store = AgendaStore::open_shared(
            &root.join("data"),
            "0123456789abcdef0123456789abcdef",
            scope.clone(),
        )
        .unwrap();
        Self {
            _temp: temp,
            root,
            store,
            scope,
        }
    }
    fn run(&self, args: &[&str], input: &str) -> (i32, serde_json::Value, String) {
        let mut command_line = vec!["ubaa-cli", "--json", "agenda"];
        command_line.extend(args);
        let control = CommandControl::default();
        let prepared = prepare_input(
            parse(command_line).unwrap(),
            &mut Cursor::new(input.as_bytes()),
            &control,
        )
        .unwrap();
        let result =
            execute_shared_agenda(&prepared, &self.store, None, self.scope.clone(), &control);
        let (mut out, mut err) = (vec![], vec![]);
        let code = result.render(true, &control, &mut out, &mut err);
        (
            code,
            serde_json::from_slice(&out).unwrap(),
            String::from_utf8(err).unwrap(),
        )
    }
}
impl Fixture {
    fn finish(self) {
        let Self {
            store,
            scope,
            _temp: temp,
            ..
        } = self;
        drop((store, scope));
        drop(temp);
    }
}
const DRAFT: &str = r#"{"kind":"event","title":"合成重复事项","start":"2026-12-01T09:00:00+08:00","end":"2026-12-01T10:00:00+08:00","rrule":"FREQ=DAILY;COUNT=3"}"#;

#[test]
fn 默认清除先交付当前未同步数量并拒绝修改() {
    let fixture = Fixture::new();
    assert_eq!(
        fixture
            .run(&["create", "--input", "-", "--confirm-local-write"], DRAFT)
            .0,
        0
    );
    let (code, value, diagnostic) = fixture.run(&["clear"], "");
    assert_eq!(code, 2);
    assert_eq!(value["ok"], false);
    assert!(diagnostic.contains("1 条"));
    assert_eq!(fixture.store.unsynced_count().unwrap(), 1);
    fixture.finish();
}

#[test]
fn 共享日程重复编辑完成覆盖与数量比较清除() {
    let fixture = Fixture::new();
    let (code, value, _) = fixture.run(&["create", "--input", "-", "--confirm-local-write"], DRAFT);
    assert_eq!(code, 0);
    let id = value["data"]["item"]["id"].as_str().unwrap();
    let modified = DRAFT.replace("合成重复事项", "后续事项");
    let (code, value, _) = fixture.run(
        &[
            "edit",
            "--id",
            id,
            "--scope",
            "this-and-future",
            "--at",
            "2026-12-02T09:00:00+08:00",
            "--input",
            "-",
            "--confirm-local-write",
        ],
        &modified,
    );
    assert_eq!(code, 0);
    assert!(value["data"]["successorId"].is_string());
    let (code, _, _) = fixture.run(
        &[
            "complete",
            "--id",
            id,
            "--at",
            "2026-12-01T09:00:00+08:00",
            "--confirm-local-write",
        ],
        "",
    );
    assert_eq!(code, 0);
    let (code, _, _) = fixture.run(
        &[
            "reopen",
            "--id",
            id,
            "--at",
            "2026-12-01T09:00:00+08:00",
            "--confirm-local-write",
        ],
        "",
    );
    assert_eq!(code, 0);
    let (code, _, _) = fixture.run(
        &[
            "overlay",
            "set",
            "--source",
            "exam",
            "--upstream-id",
            "synthetic-1",
            "--completion",
            "reopen",
            "--hidden",
            "true",
            "--confirm-local-write",
        ],
        "",
    );
    assert_eq!(code, 0);
    assert_eq!(fixture.store.unsynced_count().unwrap(), 3);
    let (code, _, _) = fixture.run(
        &["clear", "--expected-unsynced", "2", "--confirm-local-write"],
        "",
    );
    assert_eq!(code, 2);
    assert_eq!(fixture.store.unsynced_count().unwrap(), 3);
    let (code, value, _) = fixture.run(
        &["clear", "--expected-unsynced", "3", "--confirm-local-write"],
        "",
    );
    assert_eq!(code, 0);
    assert_eq!(value["data"]["clearedUnsynced"], 3);
    fixture.finish();
}

#[test]
fn 导出文件默认保留原件且明确覆盖才交付_ics() {
    let fixture = Fixture::new();
    assert_eq!(
        fixture
            .run(&["create", "--input", "-", "--confirm-local-write"], DRAFT)
            .0,
        0
    );
    let path = fixture.root.join("范围.ics");
    std::fs::write(&path, "原文件").unwrap();
    let args = [
        "export",
        "--from",
        "2026-12-01",
        "--to",
        "2026-12-04",
        "--output",
        path.to_str().unwrap(),
    ];
    assert_eq!(fixture.run(&args, "").0, 7);
    assert_eq!(std::fs::read_to_string(&path).unwrap(), "原文件");
    let mut overwrite = args.to_vec();
    overwrite.push("--overwrite");
    let (code, value, _) = fixture.run(&overwrite, "");
    assert_eq!(code, 0);
    assert_eq!(value["data"]["delivery"], "file");
    assert_eq!(value["data"]["exportedCount"], 3);
    let text = std::fs::read_to_string(&path).unwrap();
    assert!(text.starts_with("BEGIN:VCALENDAR\r\n"));
    assert!(
        parse([
            "ubaa-cli",
            "--json",
            "agenda",
            "export",
            "--from",
            "2026-12-01",
            "--to",
            "2026-12-04",
            "--stdout"
        ])
        .is_err()
    );
    fixture.finish();
}

#[test]
fn 编辑拒绝内部例外映射且撤销后不交付旧正文() {
    let fixture = Fixture::new();
    let (_, created, _) = fixture.run(&["create", "--input", "-", "--confirm-local-write"], DRAFT);
    let id = created["data"]["item"]["id"].as_str().unwrap();
    let with_internal = DRAFT.trim_end_matches('}').to_owned() + ",\"overrides\":{}}";
    assert!(
        prepare_input(
            parse([
                "ubaa-cli",
                "--json",
                "agenda",
                "edit",
                "--id",
                id,
                "--scope",
                "all",
                "--input",
                "-",
                "--confirm-local-write"
            ])
            .unwrap(),
            &mut Cursor::new(with_internal.as_bytes()),
            &CommandControl::default(),
        )
        .is_err()
    );
    let control = CommandControl::default();
    let prepared = prepare_input(
        parse(["ubaa-cli", "--json", "agenda", "show", "--id", id]).unwrap(),
        &mut Cursor::new([]),
        &control,
    )
    .unwrap();
    let result = execute_shared_agenda(
        &prepared,
        &fixture.store,
        None,
        fixture.scope.clone(),
        &control,
    );
    std::fs::write(fixture.root.join("account-generation.v1"), "UBAA1:2").unwrap();
    let (mut out, mut err) = (vec![], vec![]);
    assert_eq!(result.render(true, &control, &mut out, &mut err), 3);
    let value: serde_json::Value = serde_json::from_slice(&out).unwrap();
    assert_eq!(value["ok"], false);
    assert!(value.get("data").is_none());
    assert!(value["meta"].get("resolvedRoute").is_none());
    fixture.finish();
}

#[test]
fn 本机取消与期限均保留_v13_storage退出码() {
    let fixture = Fixture::new();
    for deadline in [false, true] {
        let active = CommandControl::default();
        let input = prepare_input(
            parse(["ubaa-cli", "--json", "agenda", "unsynced"]).unwrap(),
            &mut Cursor::new([]),
            &active,
        )
        .unwrap();
        let control = CommandControl::new(
            std::time::Instant::now(),
            if deadline {
                std::time::Duration::ZERO
            } else {
                std::time::Duration::from_mins(2)
            },
        );
        if !deadline {
            control.cancel();
        }
        let result = execute_shared_agenda(
            &input,
            &fixture.store,
            None,
            fixture.scope.clone(),
            &control,
        );
        let (mut out, mut err) = (vec![], vec![]);
        assert_eq!(result.render(true, &control, &mut out, &mut err), 7);
        let value: serde_json::Value = serde_json::from_slice(&out).unwrap();
        assert_eq!(value["error"]["code"], "storage");
        assert_eq!(
            value["schemaVersion"],
            crate::command::CLI_JSON_SCHEMA_VERSION
        );
    }
    fixture.finish();
}

#[test]
fn 命令编辑复用完整草稿并平移未改排除日期() {
    let fixture = Fixture::new();
    let original = DRAFT.replace('}', ",\"exdates\":[\"2026-12-02T09:00:00+08:00\"]}");
    let (_, value, _) = fixture.run(
        &["create", "--input", "-", "--confirm-local-write"],
        &original,
    );
    let id = value["data"]["item"]["id"].as_str().unwrap();
    let changed = original
        .replace("2026-12-01T09", "2026-12-01T11")
        .replace("2026-12-01T10", "2026-12-01T12");
    let (code, value, _) = fixture.run(
        &[
            "edit",
            "--id",
            id,
            "--scope",
            "all",
            "--input",
            "-",
            "--confirm-local-write",
        ],
        &changed,
    );
    assert_eq!(code, 0);
    assert_eq!(
        value["data"]["item"]["exdates"][0]["datetime"],
        "2026-12-02T11:00:00+08:00"
    );
    fixture.finish();
}

#[test]
fn 云盘写入缺少确认时不读取密码或账号材料() {
    let plan = parse([
        "ubaa-cli",
        "bhpan",
        "share",
        "save",
        "synthetic-share",
        "/",
        "/",
        "--password-stdin",
    ])
    .unwrap();
    let mut input = Cursor::new(b"fixture-password\n");
    assert!(prepare_input(plan, &mut input, &CommandControl::default()).is_err());
    assert_eq!(input.position(), 0);
}

#[test]
fn 导出超限的实际错误输出符合公开合同() {
    let fixture = Fixture::new();
    let mut draft: serde_json::Value = serde_json::from_str(DRAFT).unwrap();
    draft["notes"] = serde_json::json!("长".repeat(21_000));
    draft["rrule"] = serde_json::json!("FREQ=DAILY;COUNT=600");
    assert_eq!(
        fixture
            .run(
                &["create", "--input", "-", "--confirm-local-write"],
                &draft.to_string()
            )
            .0,
        0
    );
    let output = fixture.root.join("export.ics");
    let (code, value, _) = fixture.run(
        &[
            "export",
            "--from",
            "2026-12-01",
            "--to",
            "2028-10-01",
            "--output",
            output.to_str().unwrap(),
        ],
        "",
    );
    assert_eq!(code, 7);
    assert_eq!(value["meta"]["operation"], "export");
    assert_eq!(value["meta"]["accountState"], "active");
    assert_eq!(value["error"]["code"], "agenda_capacity");
    assert!(!output.exists());
    let schema = serde_json::from_str(include_str!(
        "../../../../../docs/contracts/cli-json.schema.json"
    ))
    .unwrap();
    jsonschema::validate(&schema, &value).unwrap();
    fixture.finish();
}

fn local_agenda_success_outputs(fixture: &Fixture) -> Vec<serde_json::Value> {
    let mut outputs = Vec::new();
    let mut run = |args: &[&str], input: &str| {
        let (exit, value, _) = fixture.run(args, input);
        assert_eq!(exit, 0, "{args:?}：{value}");
        outputs.push(value.clone());
        value
    };
    let created = run(&["create", "--input", "-", "--confirm-local-write"], DRAFT);
    let id = created["data"]["item"]["id"].as_str().unwrap();
    let listed = run(&["list", "--from", "2026-12-01", "--to", "2026-12-02"], "");
    assert_eq!(listed["data"]["entries"].as_array().unwrap().len(), 1);
    run(&["show", "--id", id], "");
    run(
        &[
            "edit",
            "--id",
            id,
            "--scope",
            "all",
            "--input",
            "-",
            "--confirm-local-write",
        ],
        DRAFT,
    );
    for operation in ["complete", "reopen"] {
        run(
            &[
                operation,
                "--id",
                id,
                "--at",
                "2026-12-01T09:00:00+08:00",
                "--confirm-local-write",
            ],
            "",
        );
    }
    run(
        &[
            "overlay",
            "set",
            "--source",
            "spoc",
            "--upstream-id",
            "synthetic-task",
            "--hidden",
            "true",
            "--confirm-local-write",
        ],
        "",
    );
    run(
        &[
            "overlay",
            "clear",
            "--source",
            "spoc",
            "--upstream-id",
            "synthetic-task",
            "--confirm-local-write",
        ],
        "",
    );
    let output = fixture.root.join("export-success.ics");
    run(
        &[
            "export",
            "--from",
            "2026-12-01",
            "--to",
            "2026-12-02",
            "--output",
            output.to_str().unwrap(),
            "--overwrite",
        ],
        "",
    );
    run(
        &[
            "delete",
            "--id",
            id,
            "--scope",
            "all",
            "--confirm-local-write",
        ],
        "",
    );
    let unsynced = run(&["unsynced"], "")["data"]["count"].to_string();
    run(
        &[
            "clear",
            "--expected-unsynced",
            &unsynced,
            "--confirm-local-write",
        ],
        "",
    );
    outputs
}

#[test]
fn 全部日程命令的成功输出符合公开合同() {
    use clap::CommandFactory;
    use std::collections::BTreeSet;
    use ubaa_core::facade::{AgendaSyncReport, AgendaSyncStatus};

    let schema: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../../docs/contracts/cli-json.schema.json"
    ))
    .unwrap();
    let validator = jsonschema::validator_for(&schema).unwrap();
    let fixture = Fixture::new();
    let mut outputs = local_agenda_success_outputs(&fixture);
    for status in [AgendaSyncStatus::UpToDate, AgendaSyncStatus::Pending] {
        let result = sync::AgendaSyncCommandResult(Ok(AgendaSyncReport {
            status,
            pending_count: usize::from(status == AgendaSyncStatus::Pending),
            changed_count: 1,
        }));
        let mut stdout = Vec::new();
        assert_eq!(
            result.render(
                true,
                &CommandControl::default(),
                &mut stdout,
                &mut Vec::new()
            ),
            0
        );
        outputs.push(serde_json::from_slice(&stdout).unwrap());
    }

    let cli = crate::command::Cli::command();
    let agenda = cli.find_subcommand("agenda").unwrap();
    let commands = agenda
        .get_subcommands()
        .flat_map(|command| {
            let name = command.get_name();
            if command.has_subcommands() {
                command
                    .get_subcommands()
                    .map(|child| format!("{name}_{}", child.get_name()))
                    .collect()
            } else {
                vec![name.to_owned()]
            }
        })
        .collect::<BTreeSet<_>>();
    let samples = outputs
        .iter()
        .map(|value| value["meta"]["operation"].as_str().unwrap().to_owned())
        .collect::<BTreeSet<_>>();
    assert_eq!(commands, samples);
    for value in outputs {
        assert!(
            validator.is_valid(&value),
            "Schema 拒绝日程成功样例：{value}"
        );
    }
    assert_eq!(commands, agenda_schema_operations(&schema));
    fixture.finish();
}

fn agenda_schema_operations(schema: &serde_json::Value) -> std::collections::BTreeSet<String> {
    let defs = &schema["$defs"];
    let local_operation_groups = defs["agendaLocalCommandSuccess"]["oneOf"]
        .as_array()
        .unwrap()
        .iter();
    let read_group = defs["agendaEnvelope"]["oneOf"]
        .as_array()
        .unwrap()
        .iter()
        .find(|branch| {
            branch["properties"]["ok"]["const"] == true
                && branch
                    .pointer("/properties/meta/properties/operation/enum")
                    .is_some_and(serde_json::Value::is_array)
        })
        .expect("缺少日程查询成功分支");
    std::iter::once(read_group)
        .chain(local_operation_groups)
        .flat_map(|group| {
            group["properties"]["meta"]["properties"]["operation"]["enum"]
                .as_array()
                .unwrap()
        })
        .chain(std::iter::once(
            &defs["agendaSyncEnvelope"]["properties"]["meta"]["properties"]["operation"]["const"],
        ))
        .map(|operation| operation.as_str().unwrap().to_owned())
        .collect()
}

#[test]
fn 日程信封交换成功分支顺序仍登记相同操作() {
    let mut schema: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../../docs/contracts/cli-json.schema.json"
    ))
    .unwrap();
    let original = agenda_schema_operations(&schema);
    schema["$defs"]["agendaEnvelope"]["oneOf"]
        .as_array_mut()
        .unwrap()
        .swap(0, 1);
    assert_eq!(agenda_schema_operations(&schema), original);
}

#[test]
fn 含课程关联字段的日程项输出满足公开_cli_schema() {
    use ubaa_core::facade::{AgendaContent, AgendaItem, AgendaKind};
    let schema: serde_json::Value = serde_json::from_str(include_str!(
        "../../../../../docs/contracts/cli-json.schema.json"
    ))
    .unwrap();
    let validator = jsonschema::validator_for(&schema).unwrap();
    let fixture = Fixture::new();
    let time = ubaa_core::facade::AgendaTime::new(
        chrono::DateTime::parse_from_rfc3339("2026-12-01T09:00:00+08:00").unwrap(),
    );
    let content = AgendaContent {
        kind: AgendaKind::Task,
        title: "课程作业".into(),
        location: None,
        notes: None,
        color: None,
        start: None,
        end: None,
        all_day: false,
        due: Some(time),
        course_key: Some("code:CS101".into()),
        course_name: Some("计算机导论".into()),
    };
    let mut item = AgendaItem::new(content.clone(), time);
    item.overrides
        .insert("2026-12-01T09:00:00+08:00".into(), content);
    let id = item.id;
    fixture.store.create(item).unwrap();
    let (exit, value, _) = fixture.run(&["show", "--id", &id.to_string()], "");
    assert_eq!(exit, 0, "{value}");
    assert!(
        validator.is_valid(&value),
        "Schema 拒绝含 course_key/course_name 的日程输出：{value}"
    );
    fixture.finish();
}
