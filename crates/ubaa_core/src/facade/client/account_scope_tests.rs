use super::UbaaClient;
use crate::domain::{CampusArea, CampusPreference, DualLoginInput, StudentKind};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse, HttpTransport};
use crate::session::FileSessionStore;

struct OfflineTransport;

#[async_trait::async_trait]
impl HttpTransport for OfflineTransport {
    async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
        Err(UbaaError::new(
            ErrorCode::NetworkError,
            ErrorKind::Network,
            false,
            "合成网络错误",
        ))
    }
}

fn offline_client(directory: &std::path::Path) -> UbaaClient {
    let mut client = UbaaClient::with_routing(
        OfflineTransport,
        OfflineTransport,
        FileSessionStore::new(directory).unwrap(),
        crate::config::RouteConfig::default(),
        crate::connection::SystemGatewayProbe,
    )
    .unwrap();
    client.config_dir = Some(directory.to_path_buf());
    client
}

#[tokio::test]
async fn preference_is_shared_and_follows_the_account_lifecycle() {
    let directory = crate::test_tmp::test_temp_dir("campus_preference_lifecycle").unwrap();
    let client = offline_client(&directory);
    let reader = client.fork_parallel_readonly().unwrap();
    let child = client
        .runtime_for(crate::domain::ConnectionMode::Direct)
        .fork_with_cookie_filter(|_| true);

    let scope = client.set_campus_preference(CampusPreference::Hangzhou);
    assert_eq!(scope.effective_campus(), CampusArea::Hangzhou);
    assert_eq!(reader.account_scope(), scope);
    assert_eq!(child.effective_campus(), CampusArea::Hangzhou);
    assert_eq!(
        client
            .runtime_for(crate::domain::ConnectionMode::WebVpn)
            .effective_campus(),
        CampusArea::Hangzhou
    );
    reader
        .state_for(crate::domain::ConnectionMode::Direct)
        .feature_state
        .seed_detected_campus(Some(CampusArea::Hangzhou));
    reader
        .state_for(crate::domain::ConnectionMode::Direct)
        .feature_state
        .seed_academic_identity(Some(StudentKind::Graduate));

    crate::facade::testing::set_route_pin(&client, Some(crate::domain::ConnectionMode::WebVpn));
    let reopened = client.fork_parallel_readonly().unwrap();
    assert_eq!(reopened.account_scope(), scope);

    client.logout().await.unwrap();
    assert_eq!(
        reopened.account_scope().campus_preference,
        CampusPreference::Auto
    );
    assert_eq!(
        reader.account_scope(),
        crate::domain::AccountScope::default()
    );
}

#[tokio::test]
async fn explicit_login_resets_preference_when_the_account_changes() {
    let directory = crate::test_tmp::test_temp_dir("campus_preference_login").unwrap();
    let client = offline_client(&directory);
    client
        .runtime_for(crate::domain::ConnectionMode::Direct)
        .remember_account_name(Some("SY2306001"));
    client.set_campus_preference(CampusPreference::Hangzhou);

    for (username, expected) in [
        ("sy2306001", CampusPreference::Hangzhou),
        ("23610001", CampusPreference::Auto),
    ] {
        client
            .login(DualLoginInput {
                username: username.to_owned(),
                password: crate::domain::SecretValue::new("fixture-password"),
            })
            .await
            .unwrap();
        assert_eq!(client.account_scope().campus_preference, expected);
    }
}

#[test]
fn account_scope_prefers_current_route_evidence_to_the_school_id() {
    let directory = crate::test_tmp::test_temp_dir("account_scope_route").unwrap();
    let client = UbaaClient::open(&directory).unwrap();
    client
        .runtime_for(crate::domain::ConnectionMode::WebVpn)
        .remember_account_name(Some("23060001"));
    assert_eq!(
        client.account_scope().detected_campus,
        Some(CampusArea::Beijing)
    );

    client
        .state_for(crate::domain::ConnectionMode::WebVpn)
        .feature_state
        .seed_detected_campus(Some(CampusArea::Hangzhou));
    client
        .state_for(crate::domain::ConnectionMode::WebVpn)
        .feature_state
        .seed_academic_identity(Some(StudentKind::Graduate));
    client
        .state_for(crate::domain::ConnectionMode::Direct)
        .feature_state
        .seed_academic_identity(Some(StudentKind::Undergraduate));
    crate::facade::testing::set_route_pin(&client, Some(crate::domain::ConnectionMode::WebVpn));

    let scope = client.account_scope();
    assert_eq!(scope.detected_campus, Some(CampusArea::Hangzhou));
    assert_eq!(scope.academic, Some(StudentKind::Graduate));

    client.set_campus_preference(CampusPreference::Beijing);
    client.bind_shared_account(None);
    assert_eq!(
        client.account_scope().campus_preference,
        CampusPreference::Auto
    );
}

#[test]
fn 公开只读副本复用独立业务材料并独立清除() {
    use crate::domain::ConnectionMode::Direct;
    let directory = crate::test_tmp::test_temp_dir("readonly_state_isolation").unwrap();
    let parent = offline_client(&directory);
    let mut primary = parent.runtime_for(Direct);
    primary.refresh_authentication(&mut || {}).unwrap();
    primary.remember_account_name(Some("fixture-account"));
    let features = primary.feature_state();
    features.hz_cgyy.set("fixture-parent".into());
    let fork = parent.fork_parallel_readonly().unwrap();
    fork.runtime_for(Direct)
        .feature_state()
        .hz_cgyy
        .set("fixture-child".into());
    assert_eq!(
        fork.runtime_for(Direct)
            .feature_state()
            .hz_cgyy
            .token()
            .as_deref(),
        Some("fixture-child")
    );
    assert_eq!(features.hz_cgyy.token().as_deref(), Some("fixture-parent"));
    fork.clear_business_session_cache();
    assert_eq!(
        fork.runtime_for(Direct).feature_state().hz_cgyy.token(),
        None
    );
    assert_eq!(features.hz_cgyy.token().as_deref(), Some("fixture-parent"));
    primary.renew_authentication_generation();
    assert!(!fork.synchronize_parallel_readonly(&parent).unwrap());
}
