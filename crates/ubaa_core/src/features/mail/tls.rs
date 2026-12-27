use super::{TIMEOUT, network};
use crate::error::{Result, UbaaError};
use rustls::ClientConfig;
use rustls_pki_types::ServerName;
use rustls_platform_verifier::BuilderVerifierExt;
use std::sync::{Arc, OnceLock};
use tokio::net::TcpStream;
use tokio_rustls::{TlsConnector, client::TlsStream};

pub(crate) fn build_mail_tls_config() -> Result<ClientConfig> {
    let builder = ClientConfig::builder_with_provider(Arc::new(
        rustls::crypto::aws_lc_rs::default_provider(),
    ))
    .with_safe_default_protocol_versions()
    .and_then(BuilderVerifierExt::with_platform_verifier)
    .map_err(|_| UbaaError::network_error("无法初始化邮箱 TLS 系统证书校验"))?;
    Ok(builder.with_no_client_auth())
}

pub(crate) async fn connect_mail_tls(host: &str, port: u16) -> Result<TlsStream<TcpStream>> {
    static CONNECTOR: OnceLock<TlsConnector> = OnceLock::new();
    let name = ServerName::try_from(host.to_owned()).map_err(|_| super::invalid())?;
    let connector = if let Some(connector) = CONNECTOR.get() {
        connector
    } else {
        let config = build_mail_tls_config()?;
        CONNECTOR.get_or_init(|| TlsConnector::from(Arc::new(config)))
    };
    tokio::time::timeout(TIMEOUT, async {
        let stream = TcpStream::connect((host, port))
            .await
            .map_err(|_| network())?;
        connector
            .connect(name, stream)
            .await
            .map_err(|_| UbaaError::network_error("邮箱 TLS 握手或证书校验失败"))
    })
    .await
    .map_err(|_| network())?
}
