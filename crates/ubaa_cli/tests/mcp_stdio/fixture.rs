use crate::common::login::LoginTransport;
use std::sync::{Arc, atomic::Ordering};
use ubaa_cli::{session::Session, vault::Vault};
use ubaa_core::facade::{
    ConnectionMode, UbaaClient,
    testing::{FileSessionStore, TestProbe},
};

pub async fn run(mode: String) -> i32 {
    let root = ubaa_test_support::test_temp_dir("mcp_stdio").unwrap();
    let vault = Vault::memory(root.join("coord")).unwrap();
    let session = Session::open(root.to_path_buf(), Arc::new(vault), || true)
        .await
        .unwrap();
    if mode != "stateless" {
        // 模拟用户先在同一配置的本机 CLI 授权，MCP 无权设置这些选项。
        let local = ubaa_cli::ops::OperationContext::with_factory(session.clone(), |path| {
            let transport = LoginTransport::default();
            Ok(UbaaClient::with_routing(
                transport.clone(),
                transport,
                FileSessionStore::new(path)?,
                Some(ConnectionMode::Direct),
                TestProbe::Never,
            )?)
        });
        ubaa_cli::ops::dispatch_json(
            Arc::new(local),
            "auth.login",
            serde_json::json!({
                "username":"fixture-user","password":"synthetic-only","remember_password":true
            }),
        )
        .await
        .unwrap();
    }
    let transport = LoginTransport {
        captcha: mode == "captcha",
        block_user: matches!(mode.as_str(), "cancel" | "disconnect"),
        ..Default::default()
    };
    let writes = transport.writes.clone();
    let code = ubaa_cli::mcp::serve(session, move |path| {
        let mut client = UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            FileSessionStore::new(path)?,
            Some(if transport.captcha {
                ConnectionMode::WebVpn
            } else {
                ConnectionMode::Direct
            }),
            TestProbe::Never,
        )?;
        ubaa_core::facade::testing::set_captcha_recognizer(&mut client, |_| None);
        Ok(client)
    })
    .await;
    assert_eq!(
        writes.load(Ordering::SeqCst),
        usize::from(mode == "lifecycle")
    );
    code
}
