//! CLI 对 Core 路由决策的安全上下文投影。

use ubaa_core::facade::ConnectionMode;
use ubaa_core::facade::{NetworkState, RouteResolution};
#[cfg(test)]
use ubaa_core::facade::{RouteDiagnostic, RoutePolicy};

/// Core 门面完成路由解析后返回的安全路由决策上下文。
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct ReadonlyRouteContext {
    /// 决策所用的网关可达状态；未探测时为未知。
    pub network: NetworkState,
    /// 回退前选择的路由。
    pub initial_route: ConnectionMode,
    /// 回退后选择的路由。
    pub resolved_route: ConnectionMode,
    /// 是否发生了就绪路由回退。
    pub used_fallback: bool,
}

#[cfg(test)]
impl ReadonlyRouteContext {
    pub(crate) fn explicit(mode: ConnectionMode) -> Self {
        Self {
            network: NetworkState::Unknown,
            initial_route: mode,
            resolved_route: mode,
            used_fallback: false,
        }
    }

    pub(crate) fn resolution(self, resolved_route: ConnectionMode) -> RouteResolution {
        RouteResolution {
            mode: resolved_route,
            policy: match resolved_route {
                ConnectionMode::Direct => RoutePolicy::Direct,
                ConnectionMode::WebVpn => RoutePolicy::WebVpn,
            },
            diagnostic: RouteDiagnostic {
                network: self.network,
                initial_route: self.initial_route,
                mode: resolved_route,
                used_fallback: self.used_fallback,
            },
        }
    }
}

impl From<RouteResolution> for ReadonlyRouteContext {
    fn from(resolution: RouteResolution) -> Self {
        Self {
            network: resolution.diagnostic.network,
            initial_route: resolution.diagnostic.initial_route,
            resolved_route: resolution.mode,
            used_fallback: resolution.diagnostic.used_fallback,
        }
    }
}
