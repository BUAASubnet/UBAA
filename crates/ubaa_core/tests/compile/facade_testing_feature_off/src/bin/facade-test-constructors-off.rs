use ubaa_core::facade::{RouteClient, UbaaClient};

fn main() {
    let _ = RouteClient::with_transport;
    let _ = RouteClient::with_transport_at;
    let _ = UbaaClient::with_transports;
    let _ = UbaaClient::with_ibuaa_transport;
    let _ = UbaaClient::with_routing;
    let _ = UbaaClient::with_routing_and_probe_ttl;
}
