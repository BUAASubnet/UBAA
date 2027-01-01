use std::sync::Arc;
use std::sync::atomic::{AtomicUsize, Ordering};

use async_trait::async_trait;
use ubaa_core::facade::testing::{
    EncryptedFileSessionStore, HttpRequest, HttpResponse, HttpTransport,
    with_routing_in_config_directory, zero_byte_connect_error,
};
use ubaa_core::facade::{ConnectionMode, NetworkState};

use crate::network_fixture::{SwitchableProbe, test_root};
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
    let store = EncryptedFileSessionStore::fixture(&root).unwrap();
    store
        .save_routes(&ubaa_core::facade::testing::RouteSessions::new(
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
