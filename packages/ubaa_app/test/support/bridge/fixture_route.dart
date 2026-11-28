import 'package:ubaa_bindings/ubaa_bindings.dart';

const fixtureWebVpnRoute = BridgeRouteDecision(
  policy: BridgeRoutePolicy.webVpn,
  resolvedRoute: BridgeConnectionMode.webVpn,
  network: BridgeNetworkState.offCampus,
  initialRoute: BridgeConnectionMode.webVpn,
  usedFallback: false,
);
