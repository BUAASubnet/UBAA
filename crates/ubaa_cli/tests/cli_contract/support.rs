#[path = "common/login.rs"]
pub mod login;
use serde_json::{Value, json};
use std::{
    io::{self, Write},
    sync::{Arc, Mutex, OnceLock},
};
use ubaa_cli::{
    Streams, command::CommandControl, ops::OperationContext, run_with, session::Session,
    vault::Vault,
};
use ubaa_core::facade::{
    ConnectionMode, UbaaClient,
    testing::{
        EncryptedFileSessionStore, HttpTransport, RouteSessionSnapshot, RouteSessions, TestProbe,
    },
};
use ubaa_test_support::{TestTempDir, test_temp_dir};

static VALIDATOR: OnceLock<jsonschema::Validator> = OnceLock::new();

#[derive(Clone, Default)]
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

pub struct Cli {
    pub ctx: OperationContext,
    pub vault: Arc<Vault>,
    _root: TestTempDir,
}
impl Cli {
    pub async fn new(transport: impl HttpTransport + Clone + 'static) -> Self {
        Self::open(transport, Some(ConnectionMode::Direct)).await
    }
    pub async fn open(
        transport: impl HttpTransport + Clone + 'static,
        route: Option<ConnectionMode>,
    ) -> Self {
        let root = test_temp_dir("cli_ops").unwrap();
        let vault = Arc::new(Vault::memory(root.join("vault")).unwrap());
        if route.is_some() {
            let account = "a".repeat(32);
            let state = json!({"revision":1,"canRestore":true,"owner":{"username":"fixture-user","dataId":account}});
            vault
                .coordinate(|tx| {
                    tx.write("account-state.v1", &state.to_string())?;
                    tx.write(
                        &format!("cache-key.{account}"),
                        &format!("{}=", "A".repeat(43)),
                    )
                })
                .unwrap();
            let now = chrono::Utc::now().timestamp();
            let snapshot = RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: now,
                last_activity: now,
            };
            EncryptedFileSessionStore::new(
                &ubaa_core::account::AccountPaths::new(
                    &root,
                    ubaa_core::account::AccountId::parse(&account).unwrap(),
                ),
                &ubaa_core::crypto::AccountKey::from_bytes([0; 32]),
            )
            .unwrap()
            .save_routes(&RouteSessions::new(Some(snapshot.clone()), Some(snapshot)))
            .unwrap();
        }
        let session = Session::open(root.to_path_buf(), vault.clone(), || true)
            .await
            .unwrap();
        let ctx = OperationContext::with_factory(session, move |mut options| {
            Ok(UbaaClient::with_test_options(
                transport.clone(),
                transport.clone(),
                TestProbe::Never,
                {
                    options.route_pin = Some(route.unwrap_or(ConnectionMode::Direct));
                    options.enable_ibuaa = false;
                    options
                },
            )?)
        });
        Self {
            ctx,
            vault,
            _root: root,
        }
    }
    pub async fn run(&self, args: &[&str], exit: i32) -> Value {
        self.input(args, b"", exit).await
    }
    pub async fn input(&self, args: &[&str], input: &[u8], exit: i32) -> Value {
        self.controlled(args, input, exit, CommandControl::default())
            .await
    }
    pub async fn controlled(
        &self,
        args: &[&str],
        input: &[u8],
        exit: i32,
        control: CommandControl,
    ) -> Value {
        let out = Capture::default();
        let err = Capture::default();
        let streams = Streams::new(io::Cursor::new(input.to_vec()), out.clone(), err.clone());
        let words = ["ubaa-cli", "--json"]
            .into_iter()
            .chain(args.iter().copied())
            .map(Into::into)
            .collect();
        let code = run_with(words, control, streams, |_| async { Ok(self.ctx.clone()) }).await;
        assert!(err.0.lock().unwrap().is_empty());
        let bytes = out.0.lock().unwrap();
        assert!(!String::from_utf8_lossy(&bytes).contains("synthetic-only"));
        if args.first() == Some(&"sync")
            && let Some(key) = self
                .vault
                .coordinate(|tx| tx.read(&format!("sync-rvk.{}", "a".repeat(32))))
                .unwrap()
        {
            assert!(!String::from_utf8_lossy(&bytes).contains(key.as_str()));
        }
        let value: Value = serde_json::from_slice(&bytes).unwrap();
        VALIDATOR
            .get_or_init(|| {
                jsonschema::validator_for(&ubaa_cli::command::cli_json_schema()).unwrap()
            })
            .validate(&value)
            .unwrap();
        assert_eq!(code, exit, "{} {}", value["op"], value["error"]);
        assert_eq!(value["ok"], exit == 0);
        value
    }
}
