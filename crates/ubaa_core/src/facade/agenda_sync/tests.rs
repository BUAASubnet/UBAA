use super::*;
use crate::{
    agenda::sync::coordinator::{
        BeforeCommit, RemoteCommit, RemoteError, RemoteLocation, SyncCoordinator, SyncRemote,
    },
    domain::RoutePolicy,
    error::{ErrorCode, ErrorKind, Result, UbaaError},
    facade::{
        NetworkState, SharedAccountGuard,
        testing::{
            FileSessionStore, GatewayProbe, HttpRequest, HttpResponse, HttpTransport, RouteConfig,
        },
    },
};
use async_trait::async_trait;
struct NeverNetwork;
#[async_trait]
impl HttpTransport for NeverNetwork {
    async fn execute(&self, _: HttpRequest) -> Result<HttpResponse> {
        panic!("未验证同步不得发送请求")
    }
}
struct NeverProbe;
impl GatewayProbe for NeverProbe {
    fn probe(&self, _: std::time::Duration) -> NetworkState {
        panic!("固定路线不得探测")
    }
}
fn root() -> crate::test_tmp::TestTempDir {
    crate::test_tmp::test_temp_dir("ubaa_core_facade_agenda_sync").unwrap()
}
fn now() -> AgendaTime {
    AgendaTime::new(chrono::DateTime::parse_from_rfc3339("2026-03-01T00:00:00+08:00").unwrap())
}
fn fixture() -> (crate::test_tmp::TestTempDir, AgendaStore, UbaaClient) {
    let root = root();
    for (name, value) in [
        ("materials.lock", ""),
        ("transaction.v1", "UBAA1:C"),
        ("account-generation.v1", "UBAA1:1"),
    ] {
        std::fs::write(root.join(name), value).unwrap();
    }
    let owner = SharedAccountGuard::new(&root, 1).unwrap();
    let store =
        AgendaStore::open_shared(&root, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa", owner.clone()).unwrap();
    let mut config = RouteConfig::default();
    config.default = RoutePolicy::Direct;
    let mut client = UbaaClient::with_routing(
        NeverNetwork,
        NeverNetwork,
        FileSessionStore::new(&root).unwrap(),
        config,
        NeverProbe,
    )
    .unwrap();
    client.bind_shared_account(Some(owner));
    client.config_dir = Some(root.to_path_buf());
    (root, store, client)
}
#[test]
fn 独立快照使用本身作用域而旧共享条件覆盖能力保持关闭() {
    let (root, store, client) = fixture();
    let scratch = root.join("scratch");
    assert_eq!(
        client.bhpan_capabilities().conditional_replace,
        crate::domain::bhpan::BhpanCapability::Unverified
    );
    let binding = Binding::capture(&client);
    let remote = remote::BhpanRemote::new(&client, binding, &scratch);
    assert!(remote.check_current().is_ok());
    assert!(!scratch.exists());
    drop(remote);
    drop((store, client));
    std::fs::remove_dir_all(root).unwrap();
}
#[test]
fn 不同材料域或共享代次不能绑定同一同步库() {
    let root = root();
    let first = SharedAccountGuard::new(&root, 1).unwrap();
    let store = AgendaStore::open(&root, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa")
        .unwrap()
        .with_shared_account(first.clone());
    assert!(store.matches_sync_guard(Some(&first)));
    assert!(!store.matches_sync_guard(None));
    assert!(!store.matches_sync_guard(Some(&SharedAccountGuard::new(&root, 2).unwrap())));
    assert!(!store.matches_sync_guard(Some(
        &SharedAccountGuard::new(&root.join("other"), 1).unwrap()
    )));
    drop((store, first));
    std::fs::remove_dir_all(root).unwrap();
}
struct ErrorRemote(UbaaError);
#[async_trait]
impl SyncRemote for ErrorRemote {
    type Version = ();
    fn check_current(&self) -> std::result::Result<(), RemoteError> {
        Err(RemoteError::Core(self.0.clone()))
    }
    fn same_version(&self, (): &(), (): &()) -> bool {
        true
    }
    fn publication(&self, (): &()) -> crate::agenda::sync::publication::Publication {
        unreachable!()
    }
    fn object_key(&self, (): &()) -> String {
        "fixture".into()
    }
    async fn locate(&mut self) -> std::result::Result<RemoteLocation<Vec<()>>, RemoteError> {
        unreachable!()
    }
    async fn read_version(&mut self, (): &()) -> std::result::Result<Vec<u8>, RemoteError> {
        unreachable!()
    }
    async fn publish_once(
        &mut self,
        _: crate::agenda::sync::publication::Publication,
        _: &[u8],
        _: BeforeCommit<'_>,
    ) -> std::result::Result<RemoteCommit<()>, RemoteError> {
        unreachable!()
    }
}
#[tokio::test]
async fn 同步保留云盘原始类型错误供命令映射退出码() {
    let root = root();
    for error in [
        UbaaError::new(ErrorCode::Timeout, ErrorKind::Network, true, "合成超时"),
        UbaaError::authentication_required("合成认证要求"),
        UbaaError::new(
            ErrorCode::PermissionDenied,
            ErrorKind::Authentication,
            false,
            "合成账号权限不足",
        ),
        UbaaError::client_closed(),
        UbaaError::shared_account_conflict(),
    ] {
        let store = AgendaStore::open(&root, "aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa").unwrap();
        let result = SyncCoordinator::new(store, ErrorRemote(error.clone()))
            .run(AgendaSyncAction::Pull, now())
            .await;
        assert!(matches!(result, Err(AgendaSyncError::Remote(actual)) if actual == error));
    }
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 同账号新路线使旧确认失效并允许重新捕获当前作用域() {
    let (root, store, client) = fixture();
    let mut service = AgendaSyncService::new(store, root.join("scratch"));
    let original = client.agenda_sync_scope().unwrap();
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::Direct));
    let current = client.agenda_sync_scope().unwrap();
    assert!(original.binding != current.binding);
    assert!(matches!(
        service.run_confirmed(&client, &original, now()).await,
        Err(AgendaSyncError::Local(CacheError::Superseded))
    ));
    drop(service);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

struct SyntheticNetwork {
    campus: std::sync::atomic::AtomicBool,
    calls: std::sync::atomic::AtomicUsize,
}

impl GatewayProbe for std::sync::Arc<SyntheticNetwork> {
    fn probe(&self, _: std::time::Duration) -> NetworkState {
        use std::sync::atomic::Ordering::SeqCst;
        self.calls.fetch_add(1, SeqCst);
        if self.campus.load(SeqCst) {
            NetworkState::Campus
        } else {
            NetworkState::OffCampus
        }
    }
}

fn auto_client(
    root: &std::path::Path,
    campus: bool,
    ttl: std::time::Duration,
) -> (UbaaClient, std::sync::Arc<SyntheticNetwork>) {
    let network = std::sync::Arc::new(SyntheticNetwork {
        campus: campus.into(),
        calls: 0.into(),
    });
    let mut config = RouteConfig::default();
    config.default = RoutePolicy::Auto;
    let client = UbaaClient::with_routing_and_probe_ttl(
        NeverNetwork,
        NeverNetwork,
        FileSessionStore::new(root).unwrap(),
        config,
        network.clone(),
        ttl,
    )
    .unwrap();
    client
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();
    (client, network)
}

#[test]
fn auto确认在没有可复用的网关观察时仍绑定云盘直连() {
    use std::{sync::atomic::Ordering::SeqCst, time::Duration};
    for campus in [true, false] {
        let root = root();
        let (client, network) = auto_client(&root, campus, Duration::ZERO);
        let original = client.agenda_sync_scope().unwrap();
        assert_eq!(original.mode, ConnectionMode::Direct);
        assert_eq!(network.calls.load(SeqCst), 0);
        let actual = match client.resolve_bhpan_route() {
            Ok(route) => route.resolution.mode,
            Err(error) => error.resolution.unwrap().mode,
        };
        let current = client.agenda_sync_scope().unwrap();
        assert_eq!(current.mode, actual);
        assert!(original.binding == current.binding);
        assert_eq!(network.calls.load(SeqCst), 0);
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn 显式切换webvpn后确认按实际云盘路线拒绝且不探测网络() {
    use std::{sync::atomic::Ordering::SeqCst, time::Duration};
    let root = root();
    let (mut client, network) = auto_client(&root, true, Duration::ZERO);
    let original = client.resolve_bhpan_route().unwrap().resolution.mode;
    assert_eq!(original, ConnectionMode::Direct);
    // 零 TTL 模拟确认发起后，原 Direct 观察已经过期。
    client.config_dir = Some(root.to_path_buf());
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
    let error = CONFIRMED_AGENDA_ROUTE
        .scope(original, client.bhpan_personal_root())
        .await
        .unwrap_err();
    assert!(error.is_agenda_creation_route_changed());
    assert_eq!(network.calls.load(SeqCst), 0, "显式路线不增加网络探测");
    let ordinary = client.bhpan_personal_root().await.unwrap_err();
    assert_eq!(ordinary.code, ErrorCode::PermissionDenied);
    assert!(!ordinary.is_agenda_creation_route_changed());
    assert_eq!(network.calls.load(SeqCst), 0, "显式路线始终不探测");
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn webvpn同步在发送前返回未验证能力() {
    for action in [AgendaSyncAction::Pull, AgendaSyncAction::Push] {
        let (root, store, client) = fixture();
        crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
        let scratch = root.join("scratch");
        let mut service = AgendaSyncService::new(store, scratch.clone());
        let result = service.run(&client, action, now()).await;
        assert!(
            matches!(result, Ok(report)
            if report.status == crate::facade::AgendaSyncStatus::Unverified),
            "不支持的 WebVPN 路线须返回未验证能力"
        );
        assert!(!scratch.exists());
        drop(service);
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[tokio::test]
async fn webvpn首次创建返回未验证且不启用同步() {
    let (root, store, client) = fixture();
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
    let scratch = root.join("scratch");
    let mut service = AgendaSyncService::new(store.clone(), scratch.clone());
    let result = service
        .run(&client, AgendaSyncAction::CreateConfirmed, now())
        .await;
    assert!(!store.sync_enabled().unwrap());
    assert!(!scratch.exists());
    assert!(
        matches!(result, Ok(report)
            if report.status == crate::facade::AgendaSyncStatus::Unverified
                && report.pending_count == 0 && report.changed_count == 0),
        "首次创建的不支持路线须返回未验证能力"
    );
    drop((service, store, client));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 切换webvpn后旧创建确认仍然失效() {
    let (root, store, client) = fixture();
    let scope = client.agenda_sync_scope().unwrap();
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
    let scratch = root.join("scratch");
    let mut service = AgendaSyncService::new(store.clone(), scratch.clone());
    assert!(matches!(
        service.run_confirmed(&client, &scope, now()).await,
        Err(AgendaSyncError::Local(CacheError::Superseded))
    ));
    assert!(!store.sync_enabled().unwrap());
    assert!(!scratch.exists());
    drop((service, store, client));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn auto校外云盘使用直连且创建确认不探测网络() {
    use std::{sync::atomic::Ordering::SeqCst, time::Duration};
    let root = root();
    let (client, network) = auto_client(&root, false, Duration::from_mins(1));
    assert_eq!(
        client.resolve_bhpan_route().unwrap().resolution.mode,
        ConnectionMode::Direct
    );
    assert_eq!(
        client.agenda_sync_scope().unwrap().mode,
        ConnectionMode::Direct
    );
    assert_eq!(network.calls.load(SeqCst), 0);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn direct同步缺少认证时保留认证错误() {
    let (root, store, client) = fixture();
    let mut service = AgendaSyncService::new(store, root.join("scratch"));
    let result = service.run(&client, AgendaSyncAction::Pull, now()).await;
    assert!(matches!(result, Err(AgendaSyncError::Remote(error))
        if error.code == ErrorCode::AuthenticationRequired));
    drop(service);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 目录未知结果在webvpn核对前返回未验证能力() {
    let (root, store, client) = fixture();
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
    let binding = Binding::capture(&client);
    let scratch = root.join("scratch");
    let mut remote = remote::BhpanRemote::new(&client, binding, &scratch);
    let result = remote.directory_exists(r#"["UBAA"]"#).await;
    assert!(matches!(result, Err(RemoteError::Unverified)));
    assert!(!scratch.exists());
    drop(remote);
    drop((store, client));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 显式转为webvpn后读取旧直连版本返回未验证能力() {
    use std::{sync::atomic::Ordering::SeqCst, time::Duration};
    let root = root();
    let (mut client, network) = auto_client(&root, true, Duration::ZERO);
    assert_eq!(
        client.resolve_bhpan_route().unwrap().resolution.mode,
        ConnectionMode::Direct
    );
    client.config_dir = Some(root.to_path_buf());
    crate::facade::testing::set_route_pin(&client, Some(ConnectionMode::WebVpn));
    let binding = Binding::capture(&client);
    let scratch = root.join("scratch");
    let mut remote = remote::BhpanRemote::new(&client, binding, &scratch);
    let version = crate::domain::bhpan::BhpanFileVersion {
        handle: "synthetic-version".into(),
        docid: "gns://synthetic/snapshot".into(),
        rev: "synthetic-r1".into(),
        name: "synthetic.json".into(),
        bytes: 1,
    };
    let result = remote.read_version(&version).await;
    assert!(
        matches!(result, Err(RemoteError::Unverified)),
        "版本读取须按本次实际路线归约未验证能力：{result:?}"
    );
    assert_eq!(network.calls.load(SeqCst), 0);
    assert_eq!(std::fs::read_dir(&scratch).unwrap().count(), 0);
    drop(remote);
    drop(client);
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn auto下bhpan_scope不触发网关探测并仍校验策略与确认路线() {
    use std::{sync::atomic::Ordering::SeqCst, time::Duration};
    for campus in [true, false] {
        let root = root();
        let (client, network) = auto_client(&root, campus, Duration::ZERO);
        client.bhpan_scope().unwrap();
        assert_eq!(network.calls.load(SeqCst), 0);
        CONFIRMED_AGENDA_ROUTE
            .scope(ConnectionMode::WebVpn, async {
                let error = client.bhpan_scope().unwrap_err();
                assert!(error.is_agenda_creation_route_changed());
            })
            .await;
        assert_eq!(network.calls.load(SeqCst), 0);
        drop(client);
        std::fs::remove_dir_all(root).unwrap();
    }
}

#[test]
fn fork_primary_lane共享同作用域云盘token并在代次变化后隔离() {
    let root = root();
    let (primary, _network) = auto_client(&root, true, std::time::Duration::from_secs(60));
    let lane_a = primary.fork_primary_lane().unwrap();
    let lane_b = primary.fork_primary_lane().unwrap();
    lane_a.bhpan_scope().unwrap();
    lane_b.bhpan_scope().unwrap();
    let binding_a = lane_a.bhpan_binding();
    let token = crate::domain::SecretValue::new("synthetic-bhpan-token");
    lane_a.bhpan_token.set(binding_a.clone(), token.clone());
    assert_eq!(
        lane_b
            .bhpan_token
            .get(&lane_b.bhpan_binding())
            .map(|value| value.expose_secret().to_owned()),
        Some("synthetic-bhpan-token".to_owned())
    );
    let rejected = lane_b.finish_bhpan_oauth_call::<()>(
        Some(&token),
        Err(UbaaError::new(
            ErrorCode::PermissionDenied,
            ErrorKind::Authentication,
            false,
            "expired",
        )),
    );
    assert_eq!(rejected.unwrap_err().code, ErrorCode::PermissionDenied);
    assert!(lane_a.bhpan_token.get(&binding_a).is_none());
    lane_a.bhpan_token.set(binding_a, token);
    primary
        .state_for(ConnectionMode::Direct)
        .renew_authentication_generation();
    assert!(!lane_b.synchronize_primary_lane(&primary).unwrap());
    let lane_c = primary.fork_primary_lane().unwrap();
    assert!(lane_c.bhpan_token.get(&lane_c.bhpan_binding()).is_none());
    drop((lane_a, lane_b, lane_c, primary));
    std::fs::remove_dir_all(root).unwrap();
}

#[test]
fn synchronize_primary_lane_propagates_rotated_jar_and_account_name() {
    let root = root();
    let (primary, _network) = auto_client(&root, true, std::time::Duration::from_secs(60));
    let lane = primary.fork_primary_lane().unwrap();
    assert_eq!(lane.state_for(ConnectionMode::Direct).account_name(), None);

    primary
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("24000001"));
    primary
        .runtime_for(ConnectionMode::Direct)
        .set_scoped_cookie(
            "CASTGC=rotated-ticket; Path=/; Secure",
            "https://sso.buaa.edu.cn/login",
        )
        .unwrap();
    primary
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();

    assert!(lane.synchronize_primary_lane(&primary).unwrap());
    assert_eq!(
        lane.state_for(ConnectionMode::Direct).account_name(),
        Some("24000001".to_owned())
    );
    assert_eq!(
        lane.runtime_for(ConnectionMode::Direct)
            .cookie_value("CASTGC", "https://sso.buaa.edu.cn/login")
            .unwrap()
            .as_deref(),
        Some("rotated-ticket")
    );
    drop((lane, primary));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn reset_network_routing_preserves_account_name_on_authenticated_route() {
    let (root, store, client) = fixture();
    client
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("24000001"));
    client
        .runtime_for(ConnectionMode::Direct)
        .refresh_authentication(&mut || {})
        .unwrap();
    let _ = client.reset_network_routing().await;
    assert_eq!(
        client.state_for(ConnectionMode::Direct).account_name(),
        Some("24000001".to_owned())
    );
    assert_eq!(
        client.state_for(ConnectionMode::WebVpn).account_name(),
        None
    );
    let child = client.fork_parallel_readonly().unwrap();
    assert_eq!(
        child.state_for(ConnectionMode::Direct).account_name(),
        Some("24000001".to_owned())
    );
    drop((child, store, client));
    std::fs::remove_dir_all(root).unwrap();
}

#[tokio::test]
async fn 助手快照拒绝跨账号守卫且不发起云盘请求() {
    let (root, _store, client) = fixture();
    let guard = SharedAccountGuard::new(&root, 2).unwrap();
    assert!(
        AiSnapshotRemote::connect(&client, &guard, "sample", &root)
            .await
            .is_err()
    );
}

#[tokio::test]
async fn 助手快照绑定已核实直连账号且拒绝换号后的作业() {
    let (root, _store, client) = fixture();
    let guard = client.shared_account_guard().unwrap();
    client
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("sample"));
    let mut remote = AiSnapshotRemote::connect(&client, &guard, "sample", &root)
        .await
        .unwrap();
    client
        .runtime_for(ConnectionMode::Direct)
        .remember_account_name(Some("other"));
    assert!(matches!(
        remote.list().await,
        Err(AiRemoteError::Superseded)
    ));
}
