//! 门面测试使用固定的假账号和离线传输。

use std::{path::PathBuf, time::Duration};

use ubaa_core::facade::testing::{FileSessionStore, GatewayProbe, HttpTransport};
use ubaa_core::facade::{
    CacheKey, DualLoginInput, LoginInput, NetworkState, RoutePolicy, SecretValue, UbaaClient,
};

mod native;
mod sso;

use native::Native;
use sso::Sso;

pub(super) const ACCOUNT: &str = "synthetic-account";
const PASSWORD: &str = "synthetic-password";
const CALLBACK_CODE: &str = "synthetic-oauth-code";
const OAUTH: &str = "https://open.weixin.qq.com/connect/oauth2/authorize?state=synthetic-state-parameter#wechat_redirect";

pub(super) struct Fixture {
    pub(super) native: Native,
    pub(super) sso: Sso,
    pub(super) root: crate::test_tmp::TestTempDir,
}

impl Fixture {
    pub(super) fn new() -> Self {
        Self {
            native: Native::default(),
            sso: Sso::default(),
            root: crate::test_tmp::test_temp_dir("ubaa_core_ibuaa_auth").unwrap(),
        }
    }

    pub(super) fn input() -> LoginInput {
        LoginInput {
            username: ACCOUNT.into(),
            password: SecretValue::new(PASSWORD),
        }
    }

    pub(super) fn dual_input() -> DualLoginInput {
        DualLoginInput {
            username: ACCOUNT.into(),
            password: SecretValue::new(PASSWORD),
        }
    }

    pub(super) fn ticket(&self) -> PathBuf {
        self.root.join("ibuaa_ticket.enc")
    }

    pub(super) fn bind(client: &mut UbaaClient) {
        client
            .bind_ibuaa_ticket_key(
                Some(ACCOUNT.to_ascii_uppercase()),
                Some(CacheKey::new([17; 32])),
            )
            .unwrap();
    }

    pub(super) fn client(&self) -> UbaaClient {
        self.client_for(RoutePolicy::Direct)
    }

    pub(super) fn client_for(&self, policy: RoutePolicy) -> UbaaClient {
        self.client_with_transport(policy, self.sso.clone())
    }

    pub(super) fn client_with_transport(
        &self,
        policy: RoutePolicy,
        transport: impl HttpTransport + Clone + 'static,
    ) -> UbaaClient {
        let config = match policy {
            ubaa_core::facade::RoutePolicy::Direct => {
                Some(ubaa_core::facade::ConnectionMode::Direct)
            }
            ubaa_core::facade::RoutePolicy::WebVpn => {
                Some(ubaa_core::facade::ConnectionMode::WebVpn)
            }
            ubaa_core::facade::RoutePolicy::Auto => None,
        };
        UbaaClient::with_routing(
            transport.clone(),
            transport,
            FileSessionStore::new(&self.root).unwrap(),
            config,
            OffCampus,
        )
        .unwrap()
        .with_ibuaa_transport(self.native.clone())
    }
}

struct OffCampus;

impl GatewayProbe for OffCampus {
    fn probe(&self, _: Duration) -> NetworkState {
        NetworkState::OffCampus
    }
}
