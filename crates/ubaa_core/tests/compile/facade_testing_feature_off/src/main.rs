use std::time::{Duration, SystemTime};

use ubaa_core::facade::testing::{
    FileSessionStore, GatewayProbe, HttpTransport, RouteConfig, SessionStore,
};
use ubaa_core::facade::{ConnectionMode, RouteClient, UbaaClient};

#[allow(dead_code)]
fn route_client_with_transport<T, S>(mode: ConnectionMode, transport: T, store: S)
where
    T: HttpTransport + 'static,
    S: SessionStore + 'static,
{
    let _ = RouteClient::with_transport(mode, transport, store);
}

#[allow(dead_code)]
fn route_client_with_transport_at<T, S>(mode: ConnectionMode, transport: T, store: S)
where
    T: HttpTransport + 'static,
    S: SessionStore + 'static,
{
    let _ = RouteClient::with_transport_at(mode, transport, store, SystemTime::UNIX_EPOCH);
}

#[allow(dead_code)]
fn ubaa_client_with_transports<TDirect, TWebVpn>(
    direct: TDirect,
    webvpn: TWebVpn,
    native: impl HttpTransport + 'static,
    store: FileSessionStore,
) where
    TDirect: HttpTransport + 'static,
    TWebVpn: HttpTransport + 'static,
{
    let _ = UbaaClient::with_transports(direct, webvpn, store)
        .map(|client| client.with_ibuaa_transport(native));
}

#[allow(dead_code)]
fn ubaa_client_with_routing<TDirect, TWebVpn, P>(
    direct: TDirect,
    webvpn: TWebVpn,
    store: FileSessionStore,
    config: RouteConfig,
    probe: P,
) where
    TDirect: HttpTransport + 'static,
    TWebVpn: HttpTransport + 'static,
    P: GatewayProbe + 'static,
{
    let _ = UbaaClient::with_routing(direct, webvpn, store, config, probe);
}

#[allow(dead_code)]
fn ubaa_client_with_routing_and_probe_ttl<TDirect, TWebVpn, P>(
    direct: TDirect,
    webvpn: TWebVpn,
    store: FileSessionStore,
    config: RouteConfig,
    probe: P,
) where
    TDirect: HttpTransport + 'static,
    TWebVpn: HttpTransport + 'static,
    P: GatewayProbe + 'static,
{
    let _ = UbaaClient::with_routing_and_probe_ttl(
        direct,
        webvpn,
        store,
        config,
        probe,
        Duration::ZERO,
    );
}

fn main() {}
