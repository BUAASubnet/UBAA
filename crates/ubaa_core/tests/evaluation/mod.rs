use std::sync::Arc;
use std::sync::atomic::{AtomicU64, AtomicUsize, Ordering};
use ubaa_core::facade::testing::TestProbe;

use async_trait::async_trait;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, HttpRequest, HttpResponse, HttpTransport, RouteSessionSnapshot,
    RouteSessions,
};
use ubaa_core::facade::{
    ConnectionMode, ErrorCode, EvaluationSubmitCoursesRequest, EvaluationSubmitTarget, Result,
    UbaaClient,
};

mod authority;
mod batch;
#[path = "support.rs"]
mod evaluation_support;
mod protocol;
mod route_atomicity;

fn target(label: &str) -> EvaluationSubmitTarget {
    EvaluationSubmitTarget {
        rwid: format!("rw-{label}"),
        wjid: format!("wj-{label}"),
        kcdm: format!("kc-{label}"),
        bpdm: Some(format!("bp-{label}")),
    }
}

fn request(labels: &[&str]) -> EvaluationSubmitCoursesRequest {
    EvaluationSubmitCoursesRequest {
        targets: labels.iter().map(|label| target(label)).collect(),
    }
}

fn test_root(label: &str) -> std::path::PathBuf {
    static NEXT: AtomicU64 = AtomicU64::new(0);
    std::env::temp_dir().join(format!(
        "ubaa-evaluation-{label}-{}-{}",
        std::process::id(),
        NEXT.fetch_add(1, Ordering::Relaxed)
    ))
}

fn save_both_routes(store: &EncryptedFileSessionStore) {
    store
        .save_routes(&RouteSessions::new(
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1_000,
                last_activity: 1_001,
            }),
            Some(RouteSessionSnapshot {
                cookies: Vec::new(),
                authenticated_at: 1_000,
                last_activity: 1_001,
            }),
        ))
        .unwrap();
}

#[derive(Clone)]
struct CountingTransport(Arc<AtomicUsize>);

#[async_trait]
impl HttpTransport for CountingTransport {
    async fn execute(&self, _request: HttpRequest) -> Result<HttpResponse> {
        self.0.fetch_add(1, Ordering::SeqCst);
        panic!("该测试不允许 HTTP")
    }
}
