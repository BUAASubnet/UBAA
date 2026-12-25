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
async fn 材料失败保留在线和日程错误信封() {
    for (args, code, field, operation) in [
        (vec!["user", "show"], "internal_error", "feature", "user"),
        (
            vec!["agenda", "unsynced"],
            "material_unavailable",
            "operation",
            "unsynced",
        ),
        (
            vec!["agenda", "sync", "--pull"],
            "internal_error",
            "operation",
            "sync",
        ),
    ] {
        let argv = ["ubaa-cli", "--json"]
            .into_iter()
            .chain(args)
            .map(Into::into)
            .collect();
        let out = Capture::default();
        let streams = Streams::new(Cursor::new(b""), out.clone(), io::sink());
        let exit = Box::pin(run_with(
            argv,
            CommandControl::default(),
            streams,
            |request| async move {
                super::dispatch::execute(
                    request,
                    Err(crate::session::Error::Material),
                    |_| panic!("材料不可用时不得打开客户端"),
                    &mut None,
                )
                .await
            },
        ))
        .await;
        let value: serde_json::Value = serde_json::from_slice(&out.0.lock().unwrap()).unwrap();
        assert_eq!(exit, 7);
        assert_eq!(value["error"]["code"], code);
        assert_eq!(value["meta"][field], operation);
        assert!(value["meta"].get("resolvedRoute").is_none());
    }
}

mod app_service;
mod lifecycle;
