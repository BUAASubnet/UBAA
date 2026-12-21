//! 第一次读取在途时，同号原地重认证重新绑定了同一个客户端。
use crate::api::{
    bhpan::models::{BridgeBhpanQuery, BridgeBhpanReadView},
    client::{BridgeClient, BridgeErrorCode},
    shared_account::BridgeSharedAccount,
};
use std::{
    path::PathBuf,
    sync::{Arc, OnceLock, Weak},
};
use ubaa_core::facade::Result;
use ubaa_core::facade::testing::{
    FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport,
};
use ubaa_core::facade::{NetworkState, SharedAccountGuard, UbaaClient, UbaaError};

#[derive(Clone)]
struct Rebind {
    root: PathBuf,
    client: Arc<OnceLock<Weak<UbaaClient>>>,
}
impl GatewayProbe for Rebind {
    fn probe(&self, _: std::time::Duration) -> NetworkState {
        panic!("固定路线不得探测");
    }
}
#[async_trait::async_trait]
impl HttpTransport for Rebind {
    async fn execute(&self, _: HttpRequest) -> Result<HttpResponse> {
        let client = self.client.get().unwrap().upgrade().unwrap();
        std::fs::write(self.root.join("account-generation.v1"), "UBAA1:2").unwrap();
        client.bind_shared_account(Some(SharedAccountGuard::new(&self.root, 2).unwrap()));
        Err(UbaaError::invalid_input("原代次的迟到结果"))
    }
}

#[tokio::test]
async fn 专用读取交付前校验原代次() {
    let mut codes = Vec::new();
    for operation in ["财务", "体测", "iHome", "云盘"] {
        let root = ubaa_test_support::test_temp_dir("runtime_services").unwrap();
        for (name, value) in [
            ("materials.lock", ""),
            ("transaction.v1", "UBAA1:C"),
            ("account-generation.v1", "UBAA1:1"),
        ] {
            std::fs::write(root.join(name), value).unwrap();
        }
        let store = FileSessionStore::new(root.join("core")).unwrap();
        store
            .save_dual(&ubaa_core::facade::testing::DualSessionSnapshot::new(
                Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                    cookies: vec![],
                    authenticated_at: 1000,
                    last_activity: 1001,
                }),
                None,
            ))
            .unwrap();
        let transport = Rebind {
            root: root.to_path_buf(),
            client: Arc::default(),
        };
        let core = UbaaClient::with_routing(
            transport.clone(),
            transport.clone(),
            store,
            Some(ubaa_core::facade::ConnectionMode::Direct),
            transport.clone(),
        )
        .unwrap();
        let bridge = BridgeClient::from_core(core);
        let scope = BridgeSharedAccount::capture(root.to_string_lossy().into(), 1, true).unwrap();
        bridge.bind_shared_account(&scope, None).unwrap();
        transport
            .client
            .set(Arc::downgrade(&bridge.current_client().unwrap()))
            .unwrap();
        let error = match operation {
            "财务" => Box::pin(bridge.finance_incomes()).await.err(),
            "体测" => Box::pin(bridge.health_cloud_page(None)).await.err(),
            "iHome" => Box::pin(bridge.ihome_config()).await.err(),
            _ => Box::pin(bridge.bhpan_read(BridgeBhpanQuery {
                view: BridgeBhpanReadView::PersonalRoot,
                root: None,
                target: None,
                link: None,
                password: None,
            }))
            .await
            .err(),
        };
        assert_eq!(
            std::fs::read_to_string(root.join("account-generation.v1")).unwrap(),
            "UBAA1:2",
            "{operation}"
        );
        codes.push(error.unwrap().code);
        bridge.dispose().await.unwrap();
    }
    assert_eq!(codes, [BridgeErrorCode::OperationConflict; 4]);
}
