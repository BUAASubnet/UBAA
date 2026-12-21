use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};
use std::time::Duration;

use async_trait::async_trait;
use ubaa_core::facade::testing::{
    FileSessionStore, HttpRequest, HttpResponse, HttpTransport, with_routing_in_config_directory,
    zero_byte_connect_error,
};
use ubaa_core::facade::{ConnectionMode, NetworkState};

use super::support::{self, SwitchableProbe, V2MockState, make_client};
use super::{login_input, test_root};

#[tokio::test]
async fn probe_4_judge_3xx_waits_for_all_4_before_reauth() {
    let root = test_root("p4_judge_and_fence");
    let state = V2MockState::default();
    let (client, _probe, _store) = make_client(&root, state.clone(), NetworkState::Campus);
    let _cache = support::open_bound_cache(&root, &client);
    client
        .login_required_route(ConnectionMode::Direct, login_input())
        .await
        .unwrap();

    // Verify all 4 items in batch arrive BEFORE select_course re-run happens on 3xx.
    *state.judge_batch_barrier.lock().unwrap() = Some(Arc::new(tokio::sync::Barrier::new(4)));
    state.judge_3xx_on_first_batch.store(true, Ordering::SeqCst);
    let scanned = tokio::time::timeout(Duration::from_secs(10), client.scan_judge(true, true))
        .await
        .unwrap()
        .unwrap();
    assert_eq!(scanned.data.summaries.len(), 4);
    assert_eq!(state.judge_batch_arrivals.load(Ordering::SeqCst), 4);
    assert!(state.judge_select_course_calls.load(Ordering::SeqCst) >= 2);

    drop(root);
}

struct SpocScannerFallbackTransport {
    route: ConnectionMode,
    direct_calls: Arc<AtomicUsize>,
    webvpn_calls: Arc<AtomicUsize>,
}

#[async_trait]
impl HttpTransport for SpocScannerFallbackTransport {
    async fn execute(&self, request: HttpRequest) -> ubaa_core::facade::Result<HttpResponse> {
        if self.route == ConnectionMode::Direct {
            self.direct_calls.fetch_add(1, Ordering::SeqCst);
            return Err(zero_byte_connect_error("direct spoc 0-byte"));
        }
        self.webvpn_calls.fetch_add(1, Ordering::SeqCst);
        let direct_url = ubaa_core::facade::testing::from_webvpn_url(&request.url)
            .unwrap_or_else(|_| request.url.clone());
        let parsed = url::Url::parse(&direct_url).unwrap();
        let path = parsed.path();
        if path.ends_with("/spocnewht/cas") {
            let mut resp = HttpResponse::new(302, request.url, Vec::new());
            resp.headers.insert(
                "Location".into(),
                vec!["https://spoc.buaa.edu.cn/spocnew/cas?token=synthetic".into()],
            );
            return Ok(resp);
        }
        let body: &str = match path {
            "/spocnewht/sys/casLogin" => r#"{"code":200,"content":{"jsdm":"01"}}"#,
            "/spocnewht/inco/ht/queryOne" => {
                r#"{"code":200,"content":{"mrxq":"2025-20262","dqxq":"合成学期"}}"#
            }
            "/spocnewht/jxkj/queryKclb" => {
                r#"{"code":200,"content":[{"kcid":"c1","kcmc":"课程","skjs":"师","jw_kcdm":"C1"}]}"#
            }
            "/spocnewht/inco/ht/queryListByPage" => {
                r#"{"code":200,"content":{"pageNum":1,"pageSize":15,"pages":1,"hasNextPage":false,"list":[{"zyid":"s1","zymc":"测试作业","sskcid":"c1","tjzt":"未做"}]}}"#
            }
            _ => "{}",
        };
        Ok(HttpResponse::new(
            200,
            request.url,
            body.as_bytes().to_vec(),
        ))
    }

    async fn execute_with_fast_connect(
        &self,
        request: HttpRequest,
    ) -> ubaa_core::facade::Result<HttpResponse> {
        self.execute(request).await
    }
}

#[tokio::test]
async fn probe_f5_scan_spoc_switches_direct_zero_byte_to_webvpn() {
    let root = test_root("f5_scan_spoc_fallback");
    let store = FileSessionStore::new(&root).unwrap();
    store
        .save_dual(&ubaa_core::facade::testing::DualSessionSnapshot::new(
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1000,
            }),
            Some(ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![],
                authenticated_at: 1000,
                last_activity: 1000,
            }),
        ))
        .unwrap();
    let direct_calls = Arc::new(AtomicUsize::new(0));
    let webvpn_calls = Arc::new(AtomicUsize::new(0));
    let client = with_routing_in_config_directory(
        SpocScannerFallbackTransport {
            route: ConnectionMode::Direct,
            direct_calls: Arc::clone(&direct_calls),
            webvpn_calls: Arc::clone(&webvpn_calls),
        },
        SpocScannerFallbackTransport {
            route: ConnectionMode::WebVpn,
            direct_calls: Arc::clone(&direct_calls),
            webvpn_calls: Arc::clone(&webvpn_calls),
        },
        &root,
        SwitchableProbe::new(NetworkState::Unknown),
    )
    .unwrap();
    let routed = client.scan_spoc(None).await.unwrap();
    assert_eq!(routed.resolution.mode, ConnectionMode::WebVpn);
    assert!(routed.resolution.diagnostic.used_fallback);
    assert_eq!(routed.data.assignments.len(), 1);
    assert!(direct_calls.load(Ordering::SeqCst) >= 1);
    assert!(webvpn_calls.load(Ordering::SeqCst) >= 1);
    drop(root);
}
