//! 直连 i 北航企业配置、原生登录和票据交换。

use std::sync::{
    Arc,
    atomic::{AtomicU8, AtomicU64, Ordering},
};

use base64::{Engine as _, engine::general_purpose::STANDARD};
use rand::RngExt as _;
use rsa::PublicKey;
use tokio::sync::OnceCell;
use uuid::Uuid;
use zeroize::Zeroizing;

use crate::{
    app_service::Surface,
    domain::LoginInput,
    ports::{HttpRequest, HttpResponse, HttpTransport},
    runtime::ClientRuntime,
};

use super::{
    NativeError::{self, Invalid},
    NativeResult, check_scope,
    crypto::{Key, aes_decrypt, aes_encrypt, public_key, rsa_encrypt_chunked},
    wire::{Frame, Message, PLAIN, append_blob, blob, message, uint},
};

mod business;
mod device;

const ORIGIN: &str = "https://qywx.buaa.edu.cn";
const VERSION: &str = "3.5.0.4370";
const CONFIG_URL: &str = "https://qywx.buaa.edu.cn/wework_admin/client_corp_conf?version=2&platform=windows&app_version=3.5.0.4370&agency=beihang&is_pad=0";

const SURFACE_GUI: u8 = 0;
const SURFACE_COMMAND: u8 = 1;

pub(super) struct IbuaaNativeClient {
    transport: Arc<dyn HttpTransport>,
    config: OnceCell<Config>,
    surface: AtomicU8,
}

struct Config {
    corp_id: u64,
    public_key: PublicKey,
}

pub(super) struct Device {
    pub(super) user_id: u64,
    pub(super) corp_id: u64,
    pub(super) id: Uuid,
}

pub(super) struct Ticket {
    pub(super) device: Device,
    pub(super) tgt: Zeroizing<Vec<u8>>,
    pub(super) key: Key,
}

pub(super) struct IbuaaSession {
    pub(super) ticket: Arc<Ticket>,
    session_key: Key,
    hkey: Key,
    session_ticket: Zeroizing<Vec<u8>>,
    sequence: AtomicU64,
}

impl std::fmt::Debug for IbuaaSession {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter.write_str("IbuaaSession([REDACTED])")
    }
}

impl IbuaaNativeClient {
    pub(super) fn new(transport: Arc<dyn HttpTransport>) -> Self {
        Self {
            transport,
            config: OnceCell::new(),
            surface: AtomicU8::new(SURFACE_GUI),
        }
    }

    pub(super) fn set_surface(&self, surface: Surface) {
        let value = match surface {
            Surface::Gui => SURFACE_GUI,
            Surface::Command => SURFACE_COMMAND,
        };
        self.surface.store(value, Ordering::Relaxed);
    }

    pub(super) fn device_name(&self) -> &'static str {
        let surface = match self.surface.load(Ordering::Relaxed) {
            SURFACE_COMMAND => Surface::Command,
            _ => Surface::Gui,
        };
        device::default_device_name(surface)
    }

    async fn load_config(&self, runtime: &ClientRuntime) -> NativeResult<&Config> {
        self.config
            .get_or_try_init(|| async {
                let response = self.send(runtime, HttpRequest::get(CONFIG_URL)).await?;
                parse_config(&response.body)
            })
            .await
    }

    pub(super) async fn login_with_password(
        &self,
        runtime: &ClientRuntime,
        input: &LoginInput,
        device_id: Uuid,
    ) -> NativeResult<IbuaaSession> {
        if device_id.is_nil() {
            return Err(Invalid);
        }
        let config = self.load_config(runtime).await?;
        let mut device = Device {
            user_id: 0,
            corp_id: config.corp_id,
            id: device_id,
        };
        let response_key = Key::random_nonzero();
        let mut plain = Zeroizing::new(uint(1, device.corp_id));
        append_blob(&mut plain, 2, input.username.trim().as_bytes());
        append_blob(&mut plain, 3, input.password.expose_secret().as_bytes());
        append_blob(&mut plain, 4, response_key.as_bytes());
        plain.extend(blob(6, device.cli_info(self.device_name())));
        plain.extend(uint(7, unix_seconds(runtime)?));
        let body = blob(1, rsa_encrypt_chunked(&config.public_key, &plain)?);
        drop(plain);
        let encrypted = self
            .unkey(runtime, &device, 5006, "ad_domain_login_task", &body)
            .await?;
        let clear = aes_decrypt(response_key.as_bytes(), &encrypted)?;
        let login = message(message(&clear)?.required_blob(1)?)?;
        device.user_id = login.required_uint(1)?;
        let ticket = Ticket::new(device, login.required_blob(2)?, login.required_blob(3)?)?;
        self.exchange(runtime, Arc::new(ticket)).await
    }

    pub(super) async fn renew_with_tgt(
        &self,
        runtime: &ClientRuntime,
        ticket: Arc<Ticket>,
    ) -> NativeResult<IbuaaSession> {
        if self.load_config(runtime).await?.corp_id != ticket.device.corp_id {
            return Err(NativeError::TicketUnavailable);
        }
        self.exchange(runtime, ticket).await
    }

    async fn exchange(
        &self,
        runtime: &ClientRuntime,
        ticket: Arc<Ticket>,
    ) -> NativeResult<IbuaaSession> {
        let device = &ticket.device;
        let st = self.get_st(runtime, &ticket).await?;
        let st = message(&st)?;
        check_st(&st)?;
        let session_key = Key::from_slice(st.required_blob(1)?)?;
        let session_ticket = Zeroizing::new(st.blob(3)?.unwrap_or_default().to_vec());
        let hkey = self
            .get_hkey(runtime, device, &session_key, st.required_blob(2)?)
            .await?;
        let session = IbuaaSession {
            ticket,
            session_key,
            hkey,
            session_ticket,
            sequence: AtomicU64::new(1),
        };
        self.initialize_session(runtime, &session).await?;
        Ok(session)
    }

    async fn get_st(
        &self,
        runtime: &ClientRuntime,
        ticket: &Ticket,
    ) -> NativeResult<Zeroizing<Vec<u8>>> {
        let device = &ticket.device;
        let plain = [
            blob(1, device.cli_info(self.device_name())),
            blob(2, blob(1, "wework")),
            uint(3, unix_seconds(runtime)?),
        ]
        .concat();
        let mut body = Zeroizing::new(uint(1, device.user_id));
        body.extend(blob(2, aes_encrypt(ticket.key.as_bytes(), &plain)?));
        append_blob(&mut body, 3, &ticket.tgt);
        for (field, value) in [(6, 1), (7, 1), (8, 1), (5, 0)] {
            body.extend(uint(field, value));
        }
        let reply = self.unkey(runtime, device, 3004, "get_st", &body).await?;
        aes_decrypt(ticket.key.as_bytes(), &reply)
    }

    async fn get_hkey(
        &self,
        runtime: &ClientRuntime,
        device: &Device,
        session_key: &Key,
        st: &[u8],
    ) -> NativeResult<Key> {
        if st.is_empty() {
            return Err(Invalid);
        }
        let challenge = rand::rng().random_range(0..32768);
        let id = device.id.to_string();
        let plain = [
            blob(1, device.cli_info(self.device_name())),
            uint(2, challenge),
            blob(4, &id),
        ]
        .concat();
        let mut body = Zeroizing::new(uint(1, device.user_id));
        body.extend(blob(2, aes_encrypt(session_key.as_bytes(), &plain)?));
        append_blob(&mut body, 3, st);
        body.extend([uint(6, 1), blob(9, &id), uint(10, 0), uint(1000, 0)].concat());
        let reply = self.unkey(runtime, device, 10, "get_hkey", &body).await?;
        let clear = aes_decrypt(session_key.as_bytes(), &reply)?;
        let fields = message(&clear)?;
        check_challenge(&fields, challenge)?;
        Key::from_slice(fields.required_blob(3)?)
    }

    async fn unkey(
        &self,
        runtime: &ClientRuntime,
        device: &Device,
        command: u64,
        name: &str,
        body: &[u8],
    ) -> NativeResult<Vec<u8>> {
        let header = device.header(command, 1, body.len(), b"");
        let frame = Frame {
            marker: PLAIN,
            header: &header,
            body,
        };
        let response = self
            .send(
                runtime,
                request("/cgi-bin/unkey", name, device.user_id, &header, &frame),
            )
            .await?;
        let frame = Frame::decode(&response.body)?;
        if frame.marker != PLAIN || message(frame.header)?.required_uint(5)? != command {
            return Err(Invalid);
        }
        let reply = message(frame.body)?;
        check_result(&message(reply.required_blob(1)?)?, 1)?;
        Ok(message(reply.required_blob(2)?)?.required_blob(1)?.to_vec())
    }

    async fn send(
        &self,
        runtime: &ClientRuntime,
        request: HttpRequest,
    ) -> NativeResult<HttpResponse> {
        check_scope(runtime).map_err(NativeError::Stopped)?;
        let expected = request.url.clone();
        let response = tokio::select! {
            biased;
            error = runtime.cancelled() => return Err(NativeError::Stopped(error)),
            response = self.transport.execute(request) => response,
        };
        check_scope(runtime).map_err(NativeError::Stopped)?;
        let response = response.map_err(NativeError::Transport)?;
        if response.final_url != expected || response.status != 200 {
            return Err(Invalid);
        }
        Ok(response)
    }
}

impl Ticket {
    pub(super) fn new(device: Device, tgt: &[u8], tgt_key: &[u8]) -> NativeResult<Self> {
        if tgt.is_empty() || device.user_id == 0 || device.corp_id == 0 || device.id.is_nil() {
            return Err(Invalid);
        }
        Ok(Self {
            device,
            tgt: Zeroizing::new(tgt.to_vec()),
            key: Key::from_slice(tgt_key)?,
        })
    }
}

fn parse_config(body: &[u8]) -> NativeResult<Config> {
    let config: serde_json::Value = serde_json::from_slice(body).map_err(|_| Invalid)?;
    let corp_id = config["corp_id"]
        .as_u64()
        .or_else(|| config["corp_id"].as_str()?.parse().ok())
        .filter(|id| *id != 0)
        .ok_or(Invalid)?;
    let certificate = config["login_type"]["certificateinfo"]
        .as_str()
        .ok_or(Invalid)?;
    Ok(Config {
        corp_id,
        public_key: public_key(&certificate_der(certificate)?)?,
    })
}

fn certificate_der(certificate: &str) -> NativeResult<Vec<u8>> {
    let certificate: serde_json::Value = serde_json::from_str(certificate).map_err(|_| Invalid)?;
    let encoded = certificate["content"]
        .as_str()
        .ok_or(Invalid)?
        .split('&')
        .filter_map(|part| part.split_once('='))
        .find_map(|(name, value)| (name == "corprsa").then_some(value))
        .ok_or(Invalid)?;
    STANDARD.decode(encoded).map_err(|_| Invalid)
}

fn request(path: &str, name: &str, user_id: u64, header: &[u8], frame: &Frame<'_>) -> HttpRequest {
    let mut request = HttpRequest::post(
        format!("{ORIGIN}{path}?inputf=pb&outputf=pb"),
        frame.encode(),
    )
    .with_header("Content-Type", "application/x-protobuf")
    .with_header("cgi_name", name)
    .with_header("HeadHex", STANDARD.encode(header));
    if user_id != 0 {
        request = request.with_header("uin", user_id.to_string());
    }
    request
}

fn check_result(fields: &Message<'_>, field: u32) -> NativeResult<()> {
    let raw = fields.uint(field)?.unwrap_or_default().to_le_bytes();
    let code = i32::from_le_bytes(raw[..4].try_into().map_err(|_| Invalid)?);
    if code == 0 {
        Ok(())
    } else {
        Err(NativeError::Rejected(code))
    }
}

fn check_st(fields: &Message<'_>) -> NativeResult<()> {
    if fields.blob(1003)?.is_some_and(|key| !key.is_empty()) {
        return Err(NativeError::UnsupportedIntegrity);
    }
    Ok(())
}

fn check_challenge(fields: &Message<'_>, challenge: u64) -> NativeResult<()> {
    if fields.required_uint(1)? != challenge + 1 {
        return Err(Invalid);
    }
    Ok(())
}

fn unix_seconds(runtime: &ClientRuntime) -> NativeResult<u64> {
    runtime
        .now()
        .duration_since(std::time::UNIX_EPOCH)
        .map(|duration| duration.as_secs())
        .map_err(|_| Invalid)
}

#[cfg(test)]
#[path = "client_tests.rs"]
mod tests;
