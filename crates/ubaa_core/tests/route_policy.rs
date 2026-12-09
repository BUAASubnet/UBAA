use std::sync::atomic::{AtomicUsize, Ordering};

use ubaa_core::facade::testing::RouteConfig;
use ubaa_core::facade::{ConnectionMode, RoutePolicy, UbaaClient};

#[test]
fn facade_production_open_uses_pure_auto_and_ignores_legacy_config_file() {
    static NEXT_DIRECTORY: AtomicUsize = AtomicUsize::new(0);

    let config_dir = std::env::temp_dir().join(format!(
        "ubaa-route-policy-auto-{}-{}",
        std::process::id(),
        NEXT_DIRECTORY.fetch_add(1, Ordering::Relaxed)
    ));
    let _ = std::fs::remove_dir_all(&config_dir);
    let original = RouteConfig::parse(
        r#"
schema_version = 1
[route]
default = "webvpn"
[route.features]
schedule = "webvpn"
cgyy = "direct"
"#,
    )
    .expect("parse route config");
    original.save(&config_dir).expect("save route config");

    let client = UbaaClient::open(&config_dir).expect("open aggregate client");
    assert_eq!(client.default_route_policy(), RoutePolicy::Auto);

    let pinned = UbaaClient::open_with_route_pin(&config_dir, Some(ConnectionMode::WebVpn))
        .expect("open pinned client");
    assert_eq!(pinned.default_route_policy(), RoutePolicy::WebVpn);

    drop((client, pinned));
    let _ = std::fs::remove_dir_all(config_dir);
}
