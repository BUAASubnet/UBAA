use std::collections::{BTreeMap, VecDeque};
use std::sync::{Arc, Mutex};

use async_trait::async_trait;
use ubaa_core::facade::testing::{
    HttpMethod, HttpRequest, HttpResponse, HttpTransport, StoredCookie,
};
use ubaa_core::facade::{ConnectionMode, Result};
use ubaa_test_support::{ExpectedRequest, FileSessionStore};
#[derive(Clone)]
pub(crate) struct SpocTransport {
    responses: Arc<Mutex<VecDeque<(String, HttpResponse)>>>,
    requests: Arc<Mutex<Vec<HttpRequest>>>,
    timeout_url: Arc<Mutex<Option<String>>>,
}

impl SpocTransport {
    pub(crate) fn new(responses: impl IntoIterator<Item = (String, HttpResponse)>) -> Self {
        Self {
            responses: Arc::new(Mutex::new(responses.into_iter().collect())),
            requests: Arc::new(Mutex::new(Vec::new())),
            timeout_url: Arc::default(),
        }
    }

    pub(crate) fn requests(&self) -> Vec<HttpRequest> {
        self.requests.lock().expect("request log lock").clone()
    }

    pub(crate) fn timeout_once(&self, url: String) {
        *self.timeout_url.lock().unwrap() = Some(url);
    }

    pub(crate) fn assert_exhausted(&self) {
        assert!(
            self.responses
                .lock()
                .expect("response script lock")
                .is_empty(),
            "SPOC response script has unused entries"
        );
    }
}

#[async_trait]
impl HttpTransport for SpocTransport {
    async fn upload(
        &self,
        mut request: HttpRequest,
        body: Option<ubaa_core::facade::testing::HttpFileRange>,
        observer: Arc<dyn ubaa_core::facade::testing::HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        use std::io::{Read as _, Seek as _, SeekFrom};
        let mut body = body.unwrap();
        let (prefix, suffix) = body.framing.unwrap();
        request.body = prefix;
        body.file.seek(SeekFrom::Start(body.offset)).unwrap();
        body.file
            .take(body.length)
            .read_to_end(&mut request.body)
            .unwrap();
        request.body.extend(suffix);
        observer.advance(body.length);
        self.execute(request).await
    }
    async fn download_stream(
        &self,
        request: HttpRequest,
        sink: &mut ubaa_core::facade::testing::StreamSink,
    ) -> Result<HttpResponse> {
        sink.fixture_response(self.execute(request).await?).await
    }
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        if let Some(response) = ubaa_core::facade::testing::sso_fixture_ticket(&request) {
            return Ok(response);
        }
        let (expected_url, response) = self
            .responses
            .lock()
            .expect("response script lock")
            .pop_front()
            .expect("SPOC request script exhausted");
        assert_eq!(request.url, expected_url);
        self.requests
            .lock()
            .expect("request log lock")
            .push(request);
        if self
            .timeout_url
            .lock()
            .unwrap()
            .take_if(|url| url == &expected_url)
            .is_some()
        {
            return Err(ubaa_core::facade::UbaaError::new(
                ubaa_core::facade::ErrorCode::Timeout,
                ubaa_core::facade::ErrorKind::Network,
                false,
                "合成发送后超时",
            ));
        }
        Ok(response)
    }
}

pub(crate) fn response(status: u16, final_url: &str, body: &str) -> HttpResponse {
    ubaa_core::facade::testing::sso_fixture_response(status, final_url, body.as_bytes().to_vec())
}

pub(crate) fn redirect(location: &str) -> HttpResponse {
    redirect_from("https://spoc.buaa.edu.cn/spocnewht/cas", location)
}

pub(crate) fn redirect_from(current: &str, location: &str) -> HttpResponse {
    let mut headers = BTreeMap::new();
    headers.insert("Location".into(), vec![location.into()]);
    HttpResponse {
        status: 302,
        final_url: current.into(),
        headers,
        body: Vec::new(),
    }
}

pub(crate) fn session_store(root: &std::path::Path) -> FileSessionStore {
    session_store_with(root, "fixture")
}

pub(crate) fn session_store_with(root: &std::path::Path, cookie_value: &str) -> FileSessionStore {
    session_store_for(root, ConnectionMode::Direct, cookie_value)
}

pub(crate) fn session_store_for(
    root: &std::path::Path,
    mode: ConnectionMode,
    cookie_value: &str,
) -> FileSessionStore {
    let store = FileSessionStore::new(root).unwrap();
    store
        .save_dual(&{
            let slot = ubaa_core::facade::testing::RouteSessionSnapshot {
                cookies: vec![StoredCookie::fixture("SID", cookie_value)],
                authenticated_at: 1,
                last_activity: 2,
            };
            match mode {
                ConnectionMode::Direct => {
                    ubaa_core::facade::testing::DualSessionSnapshot::new(Some(slot), None)
                }
                ConnectionMode::WebVpn => {
                    ubaa_core::facade::testing::DualSessionSnapshot::new(None, Some(slot))
                }
            }
        })
        .expect("seed session");
    store
}

pub(crate) fn expected_get(url: &str, body: &str) -> ExpectedRequest {
    ExpectedRequest::new(HttpMethod::Get, url, response(200, url, body))
}
