use super::{
    HttpFileRange, HttpMethod, HttpRequest, HttpResponse, HttpTransferObserver, HttpTransport,
};
use crate::{
    error::{ErrorCode, ErrorKind, Result, UbaaError},
    facade::bhpan::BhpanTransfer,
    features::bhpan::wire,
};
use serde_json::{Value, json};
use std::{
    collections::VecDeque,
    io::{Read, Seek, Write},
    path::PathBuf,
    sync::{
        Arc, Mutex,
        atomic::{AtomicUsize, Ordering},
    },
};
use tokio::sync::Notify;

#[derive(Default)]
pub struct BhpanGate {
    pub entered: Notify,
    pub released: Notify,
}
pub struct Step {
    pub method: HttpMethod,
    pub path: &'static str,
    pub body: Option<serde_json::Value>,
    pub token: Option<&'static str>,
    pub secondary: Option<&'static str>,
    pub response: Result<HttpResponse>,
}
pub const OBJECT: &str = "https://dynamic.synthetic.invalid/object?signature=synthetic-secret";
#[derive(Clone)]
pub struct ObjectStep {
    pub status: u16,
    pub etag: Option<String>,
    pub bytes: Vec<u8>,
    pub length: Option<u64>,
}
impl ObjectStep {
    #[must_use]
    pub fn ok(length: u64) -> Self {
        Self {
            status: 200,
            etag: Some("\"part-etag\"".into()),
            bytes: vec![],
            length: Some(length),
        }
    }
}

#[derive(Clone, Default)]
pub struct FakeBhpanTransport {
    pub(crate) steps: Arc<Mutex<VecDeque<Step>>>,
    pub(crate) objects: Arc<Mutex<VecDeque<ObjectStep>>>,
    pub calls: Arc<Mutex<Vec<HttpRequest>>>,
    pub business_calls: Arc<AtomicUsize>,
    pub object_calls: Arc<AtomicUsize>,
    pub writes: Arc<AtomicUsize>,
    pub transfer: Arc<Mutex<Option<BhpanTransfer>>>,
    pub(crate) change_file: Arc<Mutex<Option<PathBuf>>>,
    lookup_file: Arc<Mutex<Option<PathBuf>>>,
    pub(crate) skip_upload_body: bool,
    canned: bool,
    duplicate: bool,
    cancel: Arc<std::sync::atomic::AtomicBool>,
    pause: Option<(&'static str, Arc<BhpanGate>)>,
    fail: Option<&'static str>,
    panic: Option<&'static str>,
    pub navigation: Option<&'static [u8]>,
}
impl FakeBhpanTransport {
    #[must_use]
    pub fn with_canned_tree() -> Self {
        Self {
            canned: true,
            ..Self::default()
        }
    }
    #[must_use]
    pub fn duplicate_file(mut self) -> Self {
        self.duplicate = true;
        self
    }
    #[must_use]
    pub fn pause_on(mut self, path: &'static str, gate: Arc<BhpanGate>) -> Self {
        self.pause = Some((path, gate));
        self
    }
    #[must_use]
    pub fn fail_on(mut self, path: &'static str) -> Self {
        self.fail = Some(path);
        self
    }
    #[must_use]
    pub fn panic_on(mut self, path: &'static str) -> Self {
        self.panic = Some(path);
        self
    }
    pub fn on_lookup_mutate_file(&self, path: PathBuf) {
        *self.lookup_file.lock().unwrap() = Some(path);
    }
    pub fn cancel_during_transfer(&self) {
        self.cancel.store(true, Ordering::SeqCst);
    }
    pub fn push_step(&self, step: Step) {
        self.steps.lock().unwrap().push_back(step);
    }
    pub fn push_object(&self, step: ObjectStep) {
        self.objects.lock().unwrap().push_back(step);
    }
    fn check_cancel(&self, observer: &dyn HttpTransferObserver) -> Result<()> {
        if self.cancel.load(Ordering::SeqCst) {
            self.transfer.lock().unwrap().as_ref().unwrap().cancel();
        }
        observer.check()
    }
    fn object(&self, request: &HttpRequest) -> ObjectStep {
        self.object_calls.fetch_add(1, Ordering::SeqCst);
        assert!(
            request
                .headers
                .iter()
                .all(|(name, value)| !name.eq_ignore_ascii_case("cookie")
                    && !value.to_ascii_lowercase().starts_with("bearer "))
        );
        self.calls.lock().unwrap().push(request.clone());
        if let Some(step) = self.objects.lock().unwrap().pop_front() {
            assert_eq!(request.url, OBJECT);
            return step;
        }
        assert!(self.canned, "未安排对象传输");
        if request.method == HttpMethod::Get {
            assert_eq!(
                request.url,
                "https://object.synthetic.invalid/file?signature=private"
            );
            ObjectStep {
                status: 200,
                bytes: b"hello".to_vec(),
                length: None,
                etag: None,
            }
        } else {
            assert_eq!(
                request.url,
                "https://object.synthetic.invalid/upload?signature=private"
            );
            ObjectStep {
                status: 200,
                bytes: vec![],
                length: None,
                etag: None,
            }
        }
    }
    fn scripted(request: &HttpRequest, step: Step) -> Result<HttpResponse> {
        assert_eq!(request.method, step.method);
        if step.path.starts_with("https://sso.buaa.edu.cn/") && !step.path.contains('?') {
            assert_eq!(request.url.split('?').next(), step.path.split('?').next());
            let mut response = step.response?;
            response.final_url.clone_from(&request.url);
            return Ok(response);
        }
        if step.path == "/api/efast/v1/entry-item" {
            let cookie = request.headers.get("Cookie").map_or_default(String::as_str);
            assert!(cookie.contains("link_token:synthetic-share=share-fixture"));
            assert!(!cookie.contains("personal-cookie"));
        } else if step.path.starts_with('/') {
            assert!(
                !request
                    .headers
                    .keys()
                    .any(|name| name.eq_ignore_ascii_case("cookie"))
            );
        }
        if step.path.starts_with('/') {
            assert_eq!(request.url, format!("{}{}", wire::ORIGIN, step.path));
        } else {
            assert_eq!(request.url, step.path);
        }
        assert_eq!(
            request.headers.get("Authorization").map(String::as_str),
            step.token
        );
        assert_eq!(
            request
                .headers
                .get("x-as-authorization")
                .map(String::as_str),
            step.secondary
        );
        if let Some(body) = step.body {
            let mut actual = serde_json::from_slice::<serde_json::Value>(&request.body).unwrap();
            if step.path.ends_with("/dupload") || step.path.ends_with("/osbeginupload") {
                assert!(
                    actual
                        .get("client_mtime")
                        .and_then(serde_json::Value::as_u64)
                        .is_some_and(
                            |t| (1_000_000_000_000_000..10_000_000_000_000_000).contains(&t)
                        )
                );
                actual.as_object_mut().unwrap().remove("client_mtime");
            }
            assert_eq!(actual, body);
        }
        step.response
    }

    fn canned(&self, request: &HttpRequest) -> HttpResponse {
        let url = &request.url;
        if let Some(body) = self.navigation {
            return HttpResponse::new(200, url.clone(), body.to_vec());
        }
        assert!(self.canned, "不得额外发送请求或自动重试");
        let mut response = HttpResponse::new(200, url.clone(), vec![]);
        if url.contains("/oauth2/login?") {
            response.status = 302;
            response.headers.insert(
                "Location".into(),
                vec!["/anyshare/oauth2/login/callback".into()],
            );
        } else if url.ends_with("/anyshare/oauth2/login/callback") {
        } else if url.ends_with("/refreshToken?isforced=false") {
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["client.oauth2_token=synthetic; Path=/; Secure".into()],
            );
        } else if url.ends_with("/owned-doc-lib") || url.contains("/entry-doc-lib?") {
            self.rewrite_source();
            response.body = br#"[{"id":"gns://fixture/root","name":"root"}]"#.to_vec();
        } else if url.ends_with("/links/synthetic-share") {
            self.rewrite_source();
            response.body = br#"{"password_required":false}"#.to_vec();
        } else if url.ends_with("/link/synthetic-share") {
            response.headers.insert(
                "Set-Cookie".into(),
                vec!["link_token:synthetic-share=synthetic; Path=/; Secure".into()],
            );
        } else if url.ends_with("/entry-item") {
            response.body = br#"[{"id":"gns://share/root","name":"shared","created_at":"2026-11-05T00:00:00Z","modified_at":"2026-11-05T00:00:00Z"}]"#.to_vec();
        } else if url.ends_with("/dir/list") || url.ends_with("/recycle/list") {
            let file =
                json!({"docid":"gns://fixture/file","name":"notes.txt","size":5,"modified":0});
            let files = if self.duplicate {
                vec![file.clone(), file]
            } else {
                vec![file]
            };
            response.body = serde_json::to_vec(&json!({
                "dirs":[{"docid":"gns://fixture/docs","name":"docs","size":-1,"modified":0}],
                "files":files
            }))
            .unwrap();
        } else if url.ends_with("/getsize") {
            response.body = br#"{"dirnum":0,"filenum":1,"totalsize":5}"#.to_vec();
        } else if url.ends_with("/getsuggestname") {
            response.body = br#"{"name":"new (1).txt"}"#.to_vec();
        } else if url.ends_with("/osdownload") {
            response.body=br#"{"authrequest":["GET","https://object.synthetic.invalid/file?signature=private","Authorization: private"]}"#.to_vec();
        } else if url.ends_with("/osbeginupload") {
            response.body=br#"{"docid":"gns://fixture/uploaded","rev":"u","authrequest":["PUT","https://object.synthetic.invalid/upload?signature=private","Authorization: object-only"]}"#.to_vec();
        } else if url.ends_with("/osendupload") {
            response.body = b"{}".to_vec();
        } else if url.ends_with("/predupload") {
            response.body = br#"{"match":false}"#.to_vec();
        } else if url.ends_with("/file/delete") {
            let body = serde_json::from_slice::<Value>(&request.body).unwrap();
            assert_eq!(body, json!({"docid":"gns://fixture/file"}));
        } else if url.ends_with("/dir/delete") {
            let body = serde_json::from_slice::<Value>(&request.body).unwrap();
            assert!(
                body == json!({"docid":"gns://fixture/root"})
                    || body == json!({"docid":"gns://fixture/docs"})
            );
        } else if url.ends_with("/document/anonymous") {
            response.body = br#"{"id":"fixture-share"}"#.to_vec();
        } else {
            panic!("未安排的合成请求：{url}");
        }
        response
    }
    fn rewrite_source(&self) {
        if let Some(path) = self.lookup_file.lock().unwrap().take() {
            std::fs::write(path, b"changed during lookup").unwrap();
        }
    }
}
#[async_trait::async_trait]
impl HttpTransport for FakeBhpanTransport {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        let url = &request.url;
        if [
            "/api/efast/",
            "/api/doc-share/",
            "/api/shared-link/",
            "/api/ecosearch/",
        ]
        .iter()
        .any(|prefix| url.contains(prefix))
        {
            for (key, value) in &request.headers {
                if key.eq_ignore_ascii_case("cookie") {
                    assert!(
                        url.ends_with("/entry-item")
                            && value.starts_with("link_token:synthetic-share=")
                            && !value.contains(';')
                    );
                }
            }
        }
        self.business_calls.fetch_add(1, Ordering::SeqCst);
        self.calls.lock().unwrap().push(request.clone());
        let recycle = url.ends_with("/file/delete") || url.ends_with("/dir/delete");
        if recycle || url.ends_with("/document/anonymous") {
            self.writes.fetch_add(1, Ordering::SeqCst);
        }
        // 共享目录树按移入回收站操作注入故障，具体目标与路径仍由 canned 逐项核对。
        let matches_fault = |suffix: &str| {
            url.ends_with(suffix) || (self.canned && recycle && suffix == "/file/delete")
        };
        assert!(!self.panic.is_some_and(matches_fault), "合成发送边界异常");
        let step = self.steps.lock().unwrap().pop_front();
        let response = match step {
            Some(step) => Self::scripted(&request, step),
            None => Ok(self.canned(&request)),
        };
        if let Some((suffix, gate)) = &self.pause
            && matches_fault(suffix)
        {
            gate.entered.notify_one();
            gate.released.notified().await;
        }
        if self.fail.is_some_and(matches_fault) {
            return Err(UbaaError::new(
                ErrorCode::NetworkError,
                ErrorKind::Network,
                true,
                "合成响应丢失",
            ));
        }
        response
    }
    async fn upload(
        &self,
        request: HttpRequest,
        source: Option<HttpFileRange>,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        let step = self.object(&request);
        assert_eq!(
            request.headers.get("authorization").map(String::as_str),
            Some("object-only")
        );
        if let Some(mut source) = source.filter(|_| !self.skip_upload_body) {
            if request.url == OBJECT {
                assert_eq!(Some(source.length), step.length);
            }
            assert_eq!(request.method, HttpMethod::Put);
            source
                .file
                .seek(std::io::SeekFrom::Start(source.offset))
                .unwrap();
            let mut remaining = source.length;
            let mut buffer = vec![0u8; 64 * 1024];
            while remaining > 0 {
                observer.check()?;
                let n = usize::try_from(remaining.min(buffer.len() as u64)).unwrap();
                source.file.read_exact(&mut buffer[..n]).unwrap();
                observer.advance(n as u64);
                remaining -= n as u64;
            }
        } else if !self.skip_upload_body && request.method == HttpMethod::Put {
            assert_eq!(Some(request.body.len() as u64), step.length);
        } else if !self.skip_upload_body {
            assert_eq!(request.method, HttpMethod::Post);
            assert!(request.body.starts_with(b"<Complete"));
        }
        self.check_cancel(observer.as_ref())?;
        if let Some(path) = self.change_file.lock().unwrap().take() {
            std::fs::OpenOptions::new()
                .append(true)
                .open(path)
                .unwrap()
                .write_all(b"changed")
                .unwrap();
        }
        let mut response = HttpResponse::new(step.status, request.url, step.bytes);
        if let Some(etag) = step.etag {
            response.headers.insert("ETag".into(), vec![etag]);
        }
        Ok(response)
    }
    async fn download_signed_bytes(
        &self,
        request: HttpRequest,
        limit: usize,
    ) -> Result<HttpResponse> {
        let step = self.object(&request);
        assert_eq!(request.method, HttpMethod::Get);
        if step.bytes.len() > limit {
            return Err(UbaaError::upstream_changed("对象超过下载上限"));
        }
        Ok(HttpResponse::new(step.status, request.url, step.bytes))
    }
    async fn download(
        &self,
        request: HttpRequest,
        mut destination: std::fs::File,
        observer: Arc<dyn HttpTransferObserver>,
    ) -> Result<HttpResponse> {
        let step = self.object(&request);
        assert_eq!(request.method, HttpMethod::Get);
        if step.length == Some(0) {
            assert_eq!(request.headers.len(), 0);
        } else {
            assert_eq!(request.headers.len(), 1);
            assert_eq!(
                request.headers["authorization"],
                if request.url == OBJECT {
                    "object-only"
                } else {
                    "private"
                }
            );
        }
        if step.status == 200 {
            if step.length != Some(0) {
                observer.set_total(step.bytes.len() as u64);
            }
            for block in step.bytes.chunks(64 * 1024) {
                observer.check()?;
                destination.write_all(block).unwrap();
                observer.advance(block.len() as u64);
                self.check_cancel(observer.as_ref())?;
            }
        }
        Ok(HttpResponse::new(step.status, request.url, vec![]))
    }
}

pub use crate::facade::bhpan::bind_sync_fixture;
