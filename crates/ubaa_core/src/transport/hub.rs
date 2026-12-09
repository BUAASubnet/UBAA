//! 共享 HTTP 传输池与严格隔离的 Direct/WebVPN `CookieJar`（`TransportHub`）。

use std::sync::{Arc, RwLock};

use crate::domain::ConnectionMode;
use crate::ports::HttpTransport;
use crate::session::{CookieJar, StoredCookie};

/// 无 `&mut` 的共享传输中枢：
/// - `direct_http` / `webvpn_http` / `ibuaa_http`（生产复用同一 TLS 校验配置，支持独立重置）
/// - `direct_jar` / `webvpn_jar`（物理隔离的 `RwLock<CookieJar>`）
pub(crate) struct TransportHub {
    direct_http: Arc<dyn HttpTransport>,
    webvpn_http: Arc<dyn HttpTransport>,
    ibuaa_http: Arc<dyn HttpTransport>,
    direct_jar: Arc<RwLock<CookieJar>>,
    webvpn_jar: Arc<RwLock<CookieJar>>,
}

impl TransportHub {
    #[must_use]
    pub(crate) fn from_transports(
        direct_http: Arc<dyn HttpTransport>,
        webvpn_http: Arc<dyn HttpTransport>,
        ibuaa_http: Arc<dyn HttpTransport>,
    ) -> Self {
        Self {
            direct_http,
            webvpn_http,
            ibuaa_http,
            direct_jar: Arc::new(RwLock::new(CookieJar::default())),
            webvpn_jar: Arc::new(RwLock::new(CookieJar::default())),
        }
    }

    #[must_use]
    pub(crate) fn http_for(&self, mode: ConnectionMode) -> &Arc<dyn HttpTransport> {
        match mode {
            ConnectionMode::Direct => &self.direct_http,
            ConnectionMode::WebVpn => &self.webvpn_http,
        }
    }

    #[must_use]
    pub(crate) fn jar_for(&self, mode: ConnectionMode) -> &Arc<RwLock<CookieJar>> {
        match mode {
            ConnectionMode::Direct => &self.direct_jar,
            ConnectionMode::WebVpn => &self.webvpn_jar,
        }
    }

    #[must_use]
    pub(crate) fn ibuaa_http(&self) -> &Arc<dyn HttpTransport> {
        &self.ibuaa_http
    }

    /// 换网时只失效底层 TCP 连接池，绝不取消健康在途请求或修改 Cookie。
    pub(crate) fn reset_connections(&self) {
        self.direct_http.reset_connections();
        self.webvpn_http.reset_connections();
        self.ibuaa_http.reset_connections();
    }

    pub(crate) fn replace_jar(&self, mode: ConnectionMode, cookies: Vec<StoredCookie>) {
        let mut jar = self
            .jar_for(mode)
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        jar.replace(cookies);
    }

    pub(crate) fn clear_jar(&self, mode: ConnectionMode) {
        let mut jar = self
            .jar_for(mode)
            .write()
            .unwrap_or_else(std::sync::PoisonError::into_inner);
        *jar = CookieJar::default();
    }
}
