use hmac::{Hmac, KeyInit as _, Mac as _};
use rand::{RngExt as _, distr::Alphanumeric};
use serde::Deserialize;
use serde_json::Value;
use sha2::Sha256;
use url::Url;
use zeroize::Zeroizing;

use crate::{
    auth::ibuaa::IbuaaCoordinator,
    domain::{ScannedSigninQr, SigninActionResult},
    error::{Result, UbaaError},
    ports::HttpRequest,
    runtime::ClientRuntime,
    upstream::{SIGNIN_SCAN_URL, SIGNIN_SECRET_URL},
};

use super::{
    SigninCredential, current_credential, integer_value, invalid_url, success,
    write_outcome_unknown,
};

const OAUTH_URL: &str = concat!(
    "https://open.weixin.qq.com/connect/oauth2/authorize?appid=ww11558f83e7dcb7cb",
    "&redirect_uri=https%3A%2F%2Ficlass.buaa.edu.cn%3A8346%2F%3Ftype%3DjumpMyCenter%23%2FMyCenter",
    "&response_type=code&scope=snsapi_base&state=STATE&agentid=1000191#wechat_redirect",
);

#[derive(Deserialize)]
struct ScanSecret {
    #[serde(rename = "STATUS")]
    status: String,
    taskid: Zeroizing<String>,
    #[serde(rename = "signSecret")]
    sign_secret: Zeroizing<String>,
}

pub(crate) async fn prepare_scan_signin(
    runtime: &mut ClientRuntime,
    ibuaa: &IbuaaCoordinator,
) -> Result<PreparedScan> {
    runtime.ensure_primary_client()?;
    crate::features::require_session(runtime)?;
    let code = fetch_oauth_code(runtime, ibuaa).await?;
    let state = runtime.feature_state();
    let mut credential = current_credential(runtime).await?;
    let mut credential_generation = state.signin.generation();
    let secret = if let Some(secret) = fetch_sign_secret(runtime, code, &credential).await? {
        secret
    } else {
        state.signin.clear_credential_if_matches(&credential);
        credential = current_credential(runtime).await?;
        credential_generation = state.signin.generation();
        let code = fetch_oauth_code(runtime, ibuaa).await?;
        let Some(secret) = fetch_sign_secret(runtime, code, &credential).await? else {
            state.signin.clear_credential_if_matches(&credential);
            return Err(UbaaError::authentication_required(
                "iClass 业务会话已失效，请重新登录后再扫码",
            )
            .with_business_authentication());
        };
        secret
    };

    let nonce = Zeroizing::new(
        rand::rng()
            .sample_iter(Alphanumeric)
            .take(8)
            .map(char::from)
            .collect::<String>(),
    );
    let signature = scan_signature(&secret.sign_secret, &secret.taskid, &nonce);
    Ok(PreparedScan {
        credential,
        credential_generation,
        taskid: secret.taskid,
        nonce,
        signature,
    })
}

pub(crate) struct PreparedScan {
    credential: SigninCredential,
    credential_generation: u64,
    taskid: Zeroizing<String>,
    nonce: Zeroizing<String>,
    signature: Zeroizing<String>,
}

pub(crate) async fn commit_scan_signin(
    runtime: &mut ClientRuntime,
    prepared: PreparedScan,
    qr: &ScannedSigninQr,
) -> Result<SigninActionResult> {
    runtime.ensure_primary_client()?;
    crate::features::require_session(runtime)?;
    let request = signed_scan_request(runtime, &prepared, qr)?;
    let response = runtime
        .request_non_idempotent_with_pre_send_check(request, |runtime| {
            let state = runtime.feature_state();
            if state.signin.generation() != prepared.credential_generation
                || state.signin.credential().as_ref() != Some(&prepared.credential)
            {
                return Err(UbaaError::invalid_input(
                    "扫码业务会话已变化，请重新打开扫码",
                ));
            }
            Ok(())
        })
        .await?;
    let final_url = Zeroizing::new(response.final_url);
    let body = Zeroizing::new(response.body);
    if response.status != 200 || !is_endpoint(&final_url, SIGNIN_SCAN_URL) {
        return Err(write_outcome_unknown());
    }
    parse_scan_action_response(&body)
}

async fn fetch_oauth_code(
    runtime: &ClientRuntime,
    ibuaa: &IbuaaCoordinator,
) -> Result<Zeroizing<String>> {
    let authorization = Url::parse(OAUTH_URL).map_err(|_| invalid_url())?;
    let callback = ibuaa.authorize_oauth_url(runtime, &authorization).await?;
    let code = extract_code(&callback);
    // 接管回调 URL 的序列化缓冲，一并清除其中的授权码。
    drop(Zeroizing::new(String::from(callback)));
    code
}

async fn fetch_sign_secret(
    runtime: &mut ClientRuntime,
    code: Zeroizing<String>,
    credential: &SigninCredential,
) -> Result<Option<ScanSecret>> {
    let mut url = Url::parse(&runtime.url(SIGNIN_SECRET_URL)?).map_err(|_| invalid_url())?;
    url.query_pairs_mut().append_pair("code", &code);
    drop(code);
    let response = runtime.request(session_post(url, credential)).await?;
    let final_url = Zeroizing::new(response.final_url);
    let body = Zeroizing::new(response.body);
    if !is_endpoint(&final_url, SIGNIN_SECRET_URL) {
        return Err(UbaaError::upstream_changed(
            "iClass 签名密钥请求跳转到非预期地址",
        ));
    }
    if response.status == 401 {
        return Ok(None);
    }
    if response.status != 200 {
        return Err(UbaaError::upstream_changed("无法获取 iClass 签名密钥"));
    }
    let secret: ScanSecret = serde_json::from_slice(&body)
        .map_err(|_| UbaaError::upstream_changed("iClass 签名密钥响应格式无效"))?;
    if secret.status != "0"
        || secret.taskid.trim().is_empty()
        || secret.sign_secret.chars().count() != 32
    {
        return Err(UbaaError::upstream_changed(
            "iClass 签名密钥响应缺少有效签名材料",
        ));
    }
    Ok(Some(secret))
}

fn extract_code(callback: &Url) -> Result<Zeroizing<String>> {
    if callback.scheme() == "https"
        && callback.host_str() == Some("iclass.buaa.edu.cn")
        && callback.port() == Some(8346)
        && callback.username().is_empty()
        && callback.password().is_none()
        && let Some((_, code)) = callback.query_pairs().find(|(name, _)| name == "code")
        && !code.trim().is_empty()
    {
        return Ok(Zeroizing::new(code.into_owned()));
    }
    Err(UbaaError::upstream_changed(
        "i 北航未返回有效的 iClass 授权回调",
    ))
}

fn signed_scan_request(
    runtime: &ClientRuntime,
    prepared: &PreparedScan,
    qr: &ScannedSigninQr,
) -> Result<HttpRequest> {
    let mut url = Url::parse(&runtime.url(SIGNIN_SCAN_URL)?).map_err(|_| invalid_url())?;
    url.query_pairs_mut()
        .append_pair("courseSchedId", &qr.course_id)
        .append_pair("timestamp", &qr.timestamp)
        .append_pair("id", &prepared.credential.user_id)
        .append_pair("taskid", &prepared.taskid)
        .append_pair("nonce", &prepared.nonce)
        .append_pair("signature", &prepared.signature);
    Ok(session_post(url, &prepared.credential))
}

pub(super) fn scan_signature(secret: &str, taskid: &str, nonce: &str) -> Zeroizing<String> {
    let mut mac = Hmac::<Sha256>::new_from_slice(secret.as_bytes()).expect("HMAC 支持任意密钥长度");
    for part in ["JYDSIGN", taskid, nonce, "stu_scan_sign"] {
        mac.update(part.as_bytes());
    }
    Zeroizing::new(hex::encode(mac.finalize().into_bytes()))
}

fn session_post(url: Url, credential: &SigninCredential) -> HttpRequest {
    HttpRequest::post(url, Vec::new()).with_header("sessionId", &credential.session_id)
}

fn is_endpoint(final_url: &str, expected: &str) -> bool {
    let target = final_url.split(['?', '#']).next().unwrap_or_default();
    crate::connection::from_webvpn_url(target).is_ok_and(|direct| direct == expected)
}

pub(super) fn parse_scan_action_response(body: &[u8]) -> Result<SigninActionResult> {
    let value: Value = serde_json::from_slice(body).map_err(|_| write_outcome_unknown())?;
    let status = value
        .get("STATUS")
        .filter(|status| {
            status.is_i64()
                || status.is_u64()
                || status.as_str().is_some_and(|text| !text.trim().is_empty())
        })
        .ok_or_else(write_outcome_unknown)?;
    let signed = if success(status) {
        match value.get("result") {
            None | Some(Value::Null) => true,
            Some(Value::Object(result)) => {
                result.get("stuSignStatus").map_or(Ok(true), |status| {
                    integer_value(status)
                        .map(|status| status != 0)
                        .ok_or_else(write_outcome_unknown)
                })?
            }
            Some(_) => return Err(write_outcome_unknown()),
        }
    } else {
        false
    };
    Ok(SigninActionResult {
        code: if signed { 200 } else { 400 },
        success: signed,
        message: if signed {
            "上课成功"
        } else {
            "上课未完成"
        }
        .to_owned(),
    })
}
