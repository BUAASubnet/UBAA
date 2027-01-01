//! 独立生成原生服务响应，同时检查客户端的 wire 字段与请求边界。

use std::{
    io::{Read as _, Write as _},
    sync::{Arc, Mutex, OnceLock},
};

use aes::Aes128;
use async_trait::async_trait;
use base64::{Engine as _, engine::general_purpose::STANDARD};
use cipher::{BlockModeDecrypt, BlockModeEncrypt, KeyIvInit, block_padding::Pkcs7};
use flate2::{Compression, read::ZlibDecoder, write::ZlibEncoder};
use rand::SeedableRng as _;
use rsa::{Pkcs1v15Encrypt, PrivateKey, pkcs8::EncodePublicKey as _};
use ubaa_core::facade::testing::{HttpMethod, HttpRequest, HttpResponse, HttpTransport};
use ubaa_core::facade::{ErrorCode, ErrorKind, Result, UbaaError};

use super::{ACCOUNT, CALLBACK_CODE, OAUTH, PASSWORD};

#[path = "native/wire.rs"]
mod wire;
use wire::{bytes, encode_frame, fields, frame, message, number};

const TGT_KEY: &[u8; 16] = &[29; 16];
const SESSION_KEY: &[u8; 16] = &[31; 16];
const HKEY: &[u8; 16] = &[37; 16];
const USER: u64 = 83;
const CORP: u64 = 59;
const ST: &[u8] = b"synthetic-st";
const APP_CALLBACK: &str = "https://app.buaa.edu.cn/uc/wap/qy-login/oauth-local";
const ICLASS_OAUTH: &str = "https://open.weixin.qq.com/connect/oauth2/authorize?appid=ww11558f83e7dcb7cb&redirect_uri=https%3A%2F%2Ficlass.buaa.edu.cn%3A8346%2F%3Ftype%3DjumpMyCenter%23%2FMyCenter&response_type=code&scope=snsapi_base&state=STATE&agentid=1000191#wechat_redirect";

type Hook = Arc<dyn Fn(u64) + Send + Sync>;

#[derive(Default)]
struct State {
    sent: Vec<u64>,
    reject_password: bool,
    renewal_failure: Option<ErrorCode>,
    rejected_authorizations: usize,
    invalid_integrity: bool,
    wrong_challenge: bool,
    invalid_callback: Option<String>,
    iclass_authorizations: usize,
    password_count: usize,
    seen_ticket: Vec<Vec<u8>>,
    seen_device_ids: Vec<String>,
    seen_device_names: Vec<String>,
    expected_device_name: Option<String>,
    hook: Option<Hook>,
}

#[derive(Clone, Default)]
pub(crate) struct Native(Arc<Mutex<State>>);

impl Native {
    pub(crate) fn reject_password(&self) {
        self.0.lock().unwrap().reject_password = true;
    }

    pub(crate) fn reject_renewal(&self, error: ErrorCode) {
        self.0.lock().unwrap().renewal_failure = Some(error);
    }

    pub(crate) fn reject_authorizations(&self, count: usize) {
        self.0.lock().unwrap().rejected_authorizations = count;
    }

    pub(crate) fn reject_integrity(&self) {
        self.0.lock().unwrap().invalid_integrity = true;
    }

    pub(crate) fn wrong_challenge(&self) {
        self.0.lock().unwrap().wrong_challenge = true;
    }

    pub(crate) fn replace_callback(&self, url: &str) {
        self.0.lock().unwrap().invalid_callback = Some(url.into());
    }

    pub(crate) fn hook(&self, hook: impl Fn(u64) + Send + Sync + 'static) {
        self.0.lock().unwrap().hook = Some(Arc::new(hook));
    }

    pub(crate) fn commands(&self) -> Vec<u64> {
        self.0.lock().unwrap().sent.clone()
    }

    pub(crate) fn seen_tickets(&self) -> Vec<Vec<u8>> {
        self.0.lock().unwrap().seen_ticket.clone()
    }

    pub(crate) fn seen_device_ids(&self) -> Vec<String> {
        self.0.lock().unwrap().seen_device_ids.clone()
    }

    pub(crate) fn seen_device_names(&self) -> Vec<String> {
        self.0.lock().unwrap().seen_device_names.clone()
    }

    pub(crate) fn expect_device_name(&self, name: impl Into<String>) {
        self.0.lock().unwrap().expected_device_name = Some(name.into());
    }
}

#[async_trait]
impl HttpTransport for Native {
    async fn execute(&self, request: HttpRequest) -> Result<HttpResponse> {
        tokio::task::yield_now().await;
        let url = url::Url::parse(&request.url).unwrap();
        assert_eq!(url.host_str(), Some("qywx.buaa.edu.cn"));
        assert!(!request.headers.contains_key("Cookie"));
        if request.method == HttpMethod::Get {
            assert_eq!(url.path(), "/wework_admin/client_corp_conf");
            assert_eq!(
                url.query(),
                Some("version=2&platform=windows&app_version=3.5.0.4370&agency=beihang&is_pad=0")
            );
            let der = private_key().to_public_key().to_public_key_der().unwrap();
            let cert = serde_json::json!({"content": format!("kind=synthetic&corprsa={}", STANDARD.encode(der))});
            let config = serde_json::json!({"corp_id": CORP.to_string(), "login_type": {"certificateinfo": cert.to_string()}});
            return Ok(HttpResponse::new(
                200,
                request.url,
                config.to_string().into_bytes(),
            ));
        }

        assert_eq!(url.query(), Some("inputf=pb&outputf=pb"));
        assert_eq!(request.headers["Content-Type"], "application/x-protobuf");
        let (marker, head, body) = frame(&request.body);
        let head_hex = STANDARD.decode(&request.headers["HeadHex"]).unwrap();
        let clear_header = if marker == 0x2f {
            assert_ne!(head, head_hex);
            let plain = decrypt(HKEY, head);
            assert_eq!(plain, decrypt(HKEY, &head_hex));
            plain
        } else {
            assert_eq!(marker, 0x1f);
            assert_eq!(head, head_hex);
            head.to_vec()
        };
        let header = fields(&clear_header);
        let command = header[&5].number();
        let mut state = self.0.lock().unwrap();
        state.sent.push(command);
        let hook = state.hook.clone();
        let reply = match command {
            5006 => {
                check_call(
                    &request,
                    &url,
                    "/cgi-bin/unkey",
                    "ad_domain_login_task",
                    false,
                );
                password(&mut state, header[&8].bytes(), body)
            }
            3004 => {
                check_call(&request, &url, "/cgi-bin/unkey", "get_st", true);
                st(&mut state, body)?
            }
            10 => {
                check_call(&request, &url, "/cgi-bin/unkey", "get_hkey", true);
                hkey(&state, body)
            }
            2251 | 131 => {
                let (path, name) = if command == 2251 {
                    ("/cgi-bin/key", "check_login_status")
                } else {
                    ("/cgi-bin/", "check_oauth2")
                };
                check_call(&request, &url, path, name, true);
                let plain = decrypt(SESSION_KEY, body);
                let plain = if header[&13].number() == 1 {
                    let mut output = Vec::new();
                    ZlibDecoder::new(&plain[..])
                        .read_to_end(&mut output)
                        .unwrap();
                    output
                } else {
                    plain
                };
                business(&mut state, command, &plain)
            }
            _ => panic!("收到未知命令"),
        };
        drop(state);
        if let Some(hook) = hook {
            hook(command);
        }
        Ok(HttpResponse::new(200, request.url, reply))
    }
}

fn check_call(request: &HttpRequest, url: &url::Url, path: &str, name: &str, with_user: bool) {
    assert_eq!(url.path(), path);
    assert_eq!(request.headers["cgi_name"], name);
    assert_eq!(
        request.headers.get("uin").cloned(),
        with_user.then(|| USER.to_string())
    );
}

fn password(state: &mut State, header_device_id: &[u8], body: &[u8]) -> Vec<u8> {
    if state.reject_password {
        return plain_reply(5006, -2006, &[]);
    }
    state.password_count += 1;
    let request = fields(body);
    let clear: Vec<u8> = request[&1]
        .bytes()
        .chunks(256)
        .flat_map(|part| private_key().decrypt(Pkcs1v15Encrypt, part).unwrap())
        .collect();
    let fields = fields(&clear);
    assert_eq!(fields[&1].number(), CORP);
    assert_eq!(fields[&2].bytes(), ACCOUNT.as_bytes());
    assert_eq!(fields[&3].bytes(), PASSWORD.as_bytes());
    let key: &[u8; 16] = fields[&4].bytes().try_into().unwrap();
    assert!(!key.contains(&0));
    let device_id = check_cli_info(state, fields[&6].bytes(), 0);
    assert_eq!(header_device_id, device_id.as_bytes());
    state.seen_device_ids.push(device_id);
    let ticket = format!("synthetic-tgt-{}", state.password_count);
    let account = message(&[
        number(1, USER),
        bytes(2, ticket.as_bytes()),
        bytes(3, TGT_KEY),
    ]);
    let encrypted = encrypt(key, &bytes(1, &account));
    plain_reply(5006, 0, &encrypted)
}

fn st(state: &mut State, body: &[u8]) -> Result<Vec<u8>> {
    let request = fields(body);
    state.seen_ticket.push(request[&3].bytes().to_vec());
    if let Some(error) = state.renewal_failure.take() {
        if error == ErrorCode::Timeout {
            return Err(UbaaError::new(error, ErrorKind::Network, true, "合成超时"));
        }
        return Ok(plain_reply(3004, -2009, &[]));
    }
    assert_eq!(request[&1].number(), USER);
    for (field, expected) in [(5, 0), (6, 1), (7, 1), (8, 1)] {
        assert_eq!(request[&field].number(), expected);
    }
    let clear = decrypt(TGT_KEY, request[&2].bytes());
    let inner = fields(&clear);
    check_cli_info(state, inner[&1].bytes(), USER);
    assert_eq!(fields(inner[&2].bytes())[&1].bytes(), b"wework");
    let mut reply = message(&[bytes(1, SESSION_KEY), bytes(2, ST), bytes(3, b"")]);
    if state.invalid_integrity {
        reply.extend(bytes(1003, b"synthetic-integrity-key"));
    }
    Ok(plain_reply(3004, 0, &encrypt(TGT_KEY, &reply)))
}

fn hkey(state: &State, body: &[u8]) -> Vec<u8> {
    let request = fields(body);
    assert_eq!(request[&3].bytes(), ST);
    let clear = decrypt(SESSION_KEY, request[&2].bytes());
    let inner = fields(&clear);
    assert_eq!(inner[&4].bytes(), request[&9].bytes());
    let challenge = inner[&2].number() + u64::from(!state.wrong_challenge);
    let reply = message(&[number(1, challenge), bytes(3, HKEY)]);
    plain_reply(10, 0, &encrypt(SESSION_KEY, &reply))
}

fn business(state: &mut State, command: u64, body: &[u8]) -> Vec<u8> {
    let input = fields(body);
    let mut reply = bytes(1, &number(1, 0));
    if command == 2251 {
        check_cli_info(state, input[&1].bytes(), USER);
        assert_eq!(input[&2].number(), 0);
        assert_eq!(input[&3].number(), 1);
    } else {
        let iclass = input[&1].bytes() == ICLASS_OAUTH.as_bytes();
        if !iclass {
            assert_eq!(input[&1].bytes(), OAUTH.as_bytes());
        }
        assert_eq!(input[&3].number(), USER);
        for field in [6, 7, 8] {
            assert_eq!(input[&field].number(), 0);
        }
        if state.rejected_authorizations > 0 {
            state.rejected_authorizations -= 1;
            let head = message(&[number(5, 131), number(7, (-2061_i64).cast_unsigned())]);
            return encode_frame(0x1f, &head, &[]);
        }
        let callback = if let Some(url) = &state.invalid_callback {
            url.clone()
        } else if iclass {
            state.iclass_authorizations += 1;
            format!(
                "https://iclass.buaa.edu.cn:8346/?type=jumpMyCenter&code=synthetic-iclass-oauth-{}&state=STATE#/MyCenter",
                state.iclass_authorizations
            )
        } else {
            format!("{APP_CALLBACK}?code={CALLBACK_CODE}")
        };
        reply.extend(bytes(
            2,
            &message(&[bytes(1, callback.as_bytes()), number(2, 1)]),
        ));
    }
    let mut compressed = ZlibEncoder::new(Vec::new(), Compression::default());
    compressed.write_all(&reply).unwrap();
    let head = message(&[number(5, command), number(7, 0), number(10, 1)]);
    encode_frame(
        0x2f,
        &encrypt(HKEY, &head),
        &encrypt(SESSION_KEY, &compressed.finish().unwrap()),
    )
}

fn expected_gui_device_name() -> &'static str {
    if cfg!(target_os = "android") {
        "UBAA-Android"
    } else if cfg!(target_os = "ios") {
        "UBAA-iOS"
    } else if cfg!(target_env = "ohos") {
        "UBAA-HarmonyOS"
    } else if cfg!(target_os = "macos") {
        "UBAA-macOS"
    } else if cfg!(target_os = "windows") {
        "UBAA-Windows"
    } else if cfg!(target_os = "linux") {
        "UBAA-Linux"
    } else {
        "UBAA"
    }
}

fn check_cli_info(state: &mut State, body: &[u8], user: u64) -> String {
    let info = fields(body);
    assert_eq!(info[&2].number(), user);
    assert_eq!(info[&3].bytes(), b"");
    let device_id = std::str::from_utf8(info[&4].bytes()).unwrap().to_owned();
    assert!(!uuid::Uuid::parse_str(&device_id).unwrap().is_nil());
    assert_eq!(info[&6].bytes(), b"3.5.0.4370");
    let device_name = std::str::from_utf8(info[&7].bytes()).unwrap().to_owned();
    let expected = state
        .expected_device_name
        .as_deref()
        .unwrap_or(expected_gui_device_name());
    assert_eq!(device_name, expected);
    state.seen_device_names.push(device_name);
    assert_eq!(info[&1008].bytes(), b"Windows-10-10.0.19045-SP0");
    device_id
}

fn private_key() -> &'static PrivateKey {
    static KEY: OnceLock<PrivateKey> = OnceLock::new();
    KEY.get_or_init(|| PrivateKey::new(&mut rand::rngs::StdRng::seed_from_u64(63), 2048).unwrap())
}

fn plain_reply(command: u64, result: i64, encrypted: &[u8]) -> Vec<u8> {
    let body = message(&[
        bytes(1, &number(1, result.cast_unsigned())),
        bytes(2, &bytes(1, encrypted)),
    ]);
    encode_frame(0x1f, &number(5, command), &body)
}

fn checksum(bytes: &[u8]) -> [u8; 4] {
    bytes
        .iter()
        .fold(0x811c_9dc5_u32, |hash, byte| {
            (hash ^ u32::from(*byte)).wrapping_mul(0x0100_0193)
        })
        .to_be_bytes()
}

fn encrypt(key: &[u8; 16], clear: &[u8]) -> Vec<u8> {
    let iv = [43; 16];
    let mut clear = [clear, &42_u32.to_le_bytes()].concat();
    clear.extend(checksum(&clear));
    let encrypted =
        cbc::Encryptor::<Aes128>::new(key.into(), (&iv).into()).encrypt_padded_vec::<Pkcs7>(&clear);
    [&iv[..], &encrypted].concat()
}

fn decrypt(key: &[u8; 16], envelope: &[u8]) -> Vec<u8> {
    let (iv, data) = envelope.split_at(16);
    let mut clear = cbc::Decryptor::<Aes128>::new_from_slices(key, iv)
        .unwrap()
        .decrypt_padded_vec::<Pkcs7>(data)
        .unwrap();
    assert_eq!(
        checksum(&clear[..clear.len() - 4]),
        clear[clear.len() - 4..]
    );
    clear.truncate(clear.len() - 8);
    clear
}
