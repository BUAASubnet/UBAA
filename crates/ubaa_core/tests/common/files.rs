use crate::common::{SpocTransport, redirect_from, response};
use ubaa_core::facade::testing::TestProbe;

use ubaa_core::facade::UbaaClient;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, HttpResponse, RouteSessionSnapshot, RouteSessions, StoredCookie,
    to_webvpn_url,
};
use ubaa_test_support::{TestTempDir, test_temp_dir};

pub type Step = (String, HttpResponse);

pub fn url(path: &str, vpn: bool) -> String {
    let url = format!("https://spoc.buaa.edu.cn/{path}");
    if vpn {
        to_webvpn_url(&url).unwrap()
    } else {
        url
    }
}
pub fn login(vpn: bool, token: &str) -> Vec<Step> {
    let cas = url("spocnewht/cas", vpn);
    let token = url(&format!("spocnew/cas?token={token}"), vpn);
    vec![
        (cas.clone(), redirect_from(&cas, &token)),
        step(
            "spocnewht/sys/casLogin",
            vpn,
            200,
            "application/json",
            r#"{"code":200,"content":{"jsdm":"01"}}"#,
        ),
    ]
}
pub fn step(path: &str, vpn: bool, status: u16, kind: &str, body: &str) -> Step {
    let url = url(path, vpn);
    let mut res = response(status, &url, body);
    res.headers.insert("Content-Type".into(), vec![kind.into()]);
    (url, res)
}
pub fn client(script: Vec<Step>, vpn: bool) -> (UbaaClient, SpocTransport, TestTempDir) {
    let root = test_temp_dir("spoc_files").unwrap();
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    let mut navigation = StoredCookie::fixture("NAV", "fixture");
    navigation.domain = if vpn {
        "d.buaa.edu.cn"
    } else {
        "spoc.buaa.edu.cn"
    }
    .into();
    let slot = RouteSessionSnapshot {
        cookies: vec![StoredCookie::fixture("SID", "fixture"), navigation],
        authenticated_at: 1,
        last_activity: 2,
    };
    let (direct, webvpn) = if vpn {
        (None, Some(slot))
    } else {
        (Some(slot), None)
    };
    store
        .save_routes(&RouteSessions::new(direct, webvpn))
        .unwrap();
    let transport = SpocTransport::new(script);
    let empty = SpocTransport::new([]);
    let (direct, webvpn) = if vpn {
        (empty, transport.clone())
    } else {
        (transport.clone(), empty)
    };
    let config = Some(if vpn {
        ubaa_core::facade::ConnectionMode::WebVpn
    } else {
        ubaa_core::facade::ConnectionMode::Direct
    });
    (
        UbaaClient::with_routing(direct, webvpn, store, config, TestProbe::Never).unwrap(),
        transport,
        root,
    )
}
