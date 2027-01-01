use super::{Streams, run_with};
use crate::command::CommandControl;
use std::io::{self, Cursor, Write};
use std::sync::{Arc, Mutex};

#[derive(Default, Clone)]
struct Capture(Arc<Mutex<Vec<u8>>>);
impl Write for Capture {
    fn write(&mut self, data: &[u8]) -> io::Result<usize> {
        self.0.lock().unwrap().extend_from_slice(data);
        Ok(data.len())
    }
    fn flush(&mut self) -> io::Result<()> {
        Ok(())
    }
}
#[tokio::test]
async fn 材料失败保留操作标识且不伪造路线() {
    for op in ["user.show", "agenda.unsynced", "agenda.sync.pull"] {
        let words = ["ubaa-cli", "--json"]
            .into_iter()
            .chain(op.split('.'))
            .map(Into::into)
            .collect();
        let out = Capture::default();
        let streams = Streams::new(Cursor::new(b""), out.clone(), io::sink());
        let exit = run_with(words, CommandControl::default(), streams, |_| async {
            Err(crate::session::Error::Material)
        })
        .await;
        let value: serde_json::Value = serde_json::from_slice(&out.0.lock().unwrap()).unwrap();
        assert_eq!(exit, 7);
        assert_eq!(value["error"]["code"], "internal_error");
        assert_eq!(value["op"], op);
        assert!(value.get("meta").is_none());
    }
}

mod app_service;
mod lifecycle;

pub(crate) async fn schema(args: &[&str]) -> serde_json::Value {
    let out = Capture::default();
    let streams = Streams::new(Cursor::new(b""), out.clone(), io::sink());
    let words = ["ubaa-cli", "schema"]
        .into_iter()
        .chain(args.iter().copied())
        .map(Into::into)
        .collect();
    assert_eq!(
        run_with(words, CommandControl::default(), streams, |_| async {
            panic!("架构查询不打开账号")
        })
        .await,
        0
    );
    serde_json::from_slice(&out.0.lock().unwrap()).unwrap()
}

#[tokio::test]
async fn 单项架构支持操作名和工具名() {
    let entry = schema(&["libbook.reserve"]).await;
    assert_eq!(entry["id"], "libbook.reserve");
    assert_eq!(entry, schema(&["ubaa_libbook_reserve"]).await);
}

#[test]
fn 部分失败保留数据路线与退出码() {
    use crate::{
        command::io::schema::CliJsonEnvelope,
        ops::{OpRouteMeta, OpSuccess},
    };
    use ubaa_core::facade::{ConnectionMode, NetworkState, UbaaError};
    let result = OpSuccess {
        data: serde_json::json!({"completed":[1]}),
        route_meta: Some(OpRouteMeta {
            network_state: NetworkState::OffCampus,
            initial_route: ConnectionMode::Direct,
            resolved_route: ConnectionMode::WebVpn,
            used_fallback: true,
        }),
        partial_error: Some(UbaaError::outcome_unknown("先只读核对").into()),
    };
    let (envelope, code) = CliJsonEnvelope::new("fixture.partial", Ok(result));
    let value = serde_json::json!(envelope);
    assert_eq!(code, 5);
    assert_eq!(value["schemaVersion"], 30);
    assert_eq!(value["ok"], false);
    assert_eq!(value["data"]["completed"][0], 1);
    assert_eq!(value["error"]["outcomeUnknown"], true);
    assert_eq!(value["meta"]["usedFallback"], true);
    assert!(jsonschema::is_valid(
        &crate::command::cli_json_schema(),
        &value
    ));
}

#[tokio::test]
async fn 输入错误不接触账号且不回显原始输入() {
    for (args, op) in [
        (
            vec!["bykc", "select", "--course-id", "synthetic-only"],
            "bykc.select",
        ),
        (
            vec!["auth", "login", "--password", "synthetic-only"],
            "auth.login",
        ),
        (
            vec!["auth", "login", "--input-json", "synthetic-only"],
            "auth.login",
        ),
        (
            vec!["auth", "login", "--password-stdin", "--input", "-"],
            "auth.login",
        ),
        (
            vec!["agenda", "create", "--kind", "synthetic-only"],
            "agenda.create",
        ),
        (vec!["mcp", "status"], "cli"),
    ] {
        let out = Capture::default();
        let err = Capture::default();
        let streams = Streams::new(Cursor::new(b""), out.clone(), err.clone());
        let words = ["ubaa-cli", "--json"]
            .into_iter()
            .chain(args)
            .map(Into::into)
            .collect();
        assert_eq!(
            run_with(words, CommandControl::default(), streams, |_| async {
                panic!("不应打开账号")
            })
            .await,
            2
        );
        let value: serde_json::Value = serde_json::from_slice(&out.0.lock().unwrap()).unwrap();
        assert_eq!(value["op"], op);
        assert_eq!(value["error"]["code"], "invalid_input");
        assert!(!value.to_string().contains("synthetic-only"));
        assert!(err.0.lock().unwrap().is_empty());
    }
}

#[test]
fn 历史网关偏好保留诊断但不提示本轮切换() {
    use crate::{command::io::schema::CliJsonEnvelope, ops::OpSuccess};
    use ubaa_core::facade::{
        ConnectionMode, NetworkState, RouteDiagnostic, RoutePolicy, RouteResolution, Routed,
    };
    let mode = ConnectionMode::WebVpn;
    let value = OpSuccess::from(Routed {
        data: serde_json::Value::Null,
        resolution: RouteResolution {
            mode,
            policy: RoutePolicy::Auto,
            switched_fallback: false,
            auth_recovered: false,
            diagnostic: RouteDiagnostic {
                used_fallback: true,
                ..RouteDiagnostic::new(NetworkState::Unknown, mode)
            },
        },
    });
    let (envelope, _) = CliJsonEnvelope::new("portal.profile", Ok(value));
    assert_eq!(serde_json::json!(envelope)["meta"]["usedFallback"], true);
    let mut errors = Vec::new();
    crate::output::render(&envelope, false, &mut io::sink(), &mut errors).unwrap();
    assert_eq!(errors, b"");
}
