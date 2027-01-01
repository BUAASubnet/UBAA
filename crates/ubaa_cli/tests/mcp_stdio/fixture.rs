use crate::common::login::LoginTransport;
use std::sync::{Arc, atomic::Ordering};
use ubaa_cli::{session::Session, vault::Vault};
use ubaa_core::facade::{ConnectionMode, UbaaClient, testing::TestProbe};

pub async fn run(mode: String) -> i32 {
    let root = ubaa_test_support::test_temp_dir("mcp_stdio").unwrap();
    let vault = Vault::memory(root.join("coord")).unwrap();
    let session = Session::open(root.to_path_buf(), Arc::new(vault), || true)
        .await
        .unwrap();
    let transport = LoginTransport {
        block_user: matches!(mode.as_str(), "cancel" | "disconnect"),
        ..Default::default()
    };
    let writes = transport.writes.clone();
    let code = ubaa_cli::mcp::serve(session, move |mut options| {
        Ok(UbaaClient::with_test_options(
            transport.clone(),
            transport.clone(),
            TestProbe::Never,
            {
                options.route_pin = Some(ConnectionMode::Direct);
                options.enable_ibuaa = false;
                options
            },
        )?)
    })
    .await;
    assert_eq!(
        writes.load(Ordering::SeqCst),
        usize::from(mode == "lifecycle")
    );
    code
}
