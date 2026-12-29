use std::sync::{
    Arc, Mutex,
    atomic::{AtomicUsize, Ordering},
};
use ubaa_core::facade::{
    self as core, UbaaError,
    testing::{
        HttpRequest, HttpResponse, HttpTransport, from_webvpn_url, sso_fixture_response,
        sso_fixture_ticket,
    },
};

#[derive(Default, Clone)]
pub struct LoginTransport {
    pub reads: Arc<AtomicUsize>,
    pub writes: Arc<AtomicUsize>,
    pub faults: Arc<Mutex<std::collections::VecDeque<UbaaError>>>,
    pub block_user: bool,
    pub captcha: bool,
}
#[async_trait::async_trait]
impl HttpTransport for LoginTransport {
    async fn execute(&self, request: HttpRequest) -> core::Result<HttpResponse> {
        if let Some(ticket) = sso_fixture_ticket(&request) {
            return Ok(ticket);
        }
        let url = from_webvpn_url(&request.url).unwrap_or_else(|_| request.url.clone());
        let path = url.split('?').next().unwrap();
        let (status, body) = if path.ends_with("/sscv/cas/login") {
            return Ok(HttpResponse::new(
                302,
                "https://bykc.buaa.edu.cn/cas-login?token=fixture-ticket",
                Vec::new(),
            ));
        } else if path.ends_with("/sscv/queryCourseById") {
            (200,br#"{"status":"0","data":{"id":42,"courseName":"fixture","courseStartDate":"2999-01-01 00:00:00","courseSelectStartDate":"2000-01-01 00:00:00","courseSelectEndDate":"2999-01-01 00:00:00","courseCurrentCount":1,"courseMaxCount":10,"selected":false}}"#.to_vec())
        } else if path.ends_with("/sscv/choseCourse") {
            self.writes.fetch_add(1, Ordering::SeqCst);
            (503, vec![])
        } else if self.captcha && path.ends_with("/captcha") {
            (
                200,
                include_bytes!("../../../../../fixtures/auth/captcha_synthetic.png").to_vec(),
            )
        } else if self.captcha && url.ends_with("/login") {
            if request.method == core::testing::HttpMethod::Get {
                (200,br#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution-1"></form><script>config.captcha = { type: 'image', id: 'synthetic-captcha-1' }</script>"#.to_vec())
            } else {
                (200, b"synthetic-authenticated".to_vec())
            }
        } else if url.ends_with("/login") && url.contains("sso.buaa.edu.cn") {
            (302, vec![])
        } else if url.contains("/serviceValidate?") || url.contains("/api/uc/userinfo") {
            if url.contains("/api/uc/userinfo") {
                self.reads.fetch_add(1, Ordering::SeqCst);
                if self.block_user {
                    eprintln!("已进入模拟查询");
                    return std::future::pending().await;
                }
                if let Some(err) = self.faults.lock().unwrap().pop_front() {
                    return Err(err);
                }
            }
            (
                200,
                include_bytes!("../../../../../fixtures/auth/userinfo-success.json").to_vec(),
            )
        } else if url.contains("/api/login")
            || url.contains("/wengine-vpn/cookie")
            || url.ends_with("/logout")
        {
            (200, vec![])
        } else {
            panic!("未登记的合成请求")
        };
        Ok(sso_fixture_response(status, request.url, body))
    }
}
