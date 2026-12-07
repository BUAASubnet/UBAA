//! 单个客户端实例的 CAS 认证流程与状态。

use std::collections::BTreeMap;

use url::Url;

use crate::domain::{ConnectionMode, LoginInput, UserProfile};
use crate::error::{ErrorCode, ErrorKind, Result, UbaaError};
use crate::ports::{HttpRequest, HttpResponse};
use crate::runtime::ClientRuntime;
use crate::upstream::{
    SSO_LOGIN_URL, SSO_LOGOUT_URL, UC_ACTIVATE_URL, build_login_form, encode_form,
    extract_execution, find_login_error, has_unsupported_login_step, is_password_risk_page,
};

const MAX_REDIRECTS: usize = 10;

pub(crate) mod automatic;
mod captcha;
pub(crate) mod captcha_image;
mod gateway;
pub(crate) mod ibuaa;
pub(crate) mod interactive;
pub(crate) mod sso_identity;
pub(crate) mod tree;

pub(crate) enum PlainLoginOutcome {
    Complete(UserProfile),
    Captcha(crate::upstream::interactive_auth::ImageCaptchaPage),
}

enum LoginResponseOutcome {
    Complete,
    ImageCaptcha {
        page: crate::upstream::interactive_auth::ImageCaptchaPage,
        body: String,
    },
}

fn should_retry_webvpn_login(error: &UbaaError) -> bool {
    matches!(
        (error.code, error.kind),
        (ErrorCode::InvalidCredentials, ErrorKind::Authentication)
            | (
                ErrorCode::NetworkError | ErrorCode::Timeout,
                ErrorKind::Network
            )
            | (ErrorCode::UpstreamUnavailable, ErrorKind::Upstream)
    )
}

/// 绑定到单个客户端实例的待处理登录页面。
#[derive(Clone, Default)]
pub(crate) struct LoginState {
    page: Option<String>,
    execution: Option<String>,
    authenticated_profile: Option<UserProfile>,
}

impl std::fmt::Debug for LoginState {
    fn fmt(&self, formatter: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        formatter
            .debug_struct("LoginState")
            .field("page", &self.page.as_ref().map(|_| "[REDACTED]"))
            .field("execution", &self.execution.as_ref().map(|_| "[REDACTED]"))
            .field(
                "authenticated_profile",
                &self.authenticated_profile.as_ref().map(|_| "[REDACTED]"),
            )
            .finish()
    }
}

impl LoginState {
    pub(crate) fn remember(&mut self, page: String, execution: String) {
        self.page = Some(page);
        self.execution = Some(execution);
        self.authenticated_profile = None;
    }

    fn remember_authenticated(&mut self, profile: UserProfile) {
        self.clear();
        self.authenticated_profile = Some(profile);
    }

    pub(crate) fn page(&self) -> Option<&str> {
        self.page.as_deref()
    }

    pub(crate) fn execution(&self) -> Option<&str> {
        self.execution.as_deref()
    }

    pub(crate) fn clear(&mut self) {
        *self = Self::default();
    }
}

/// Core 门面所有的认证流程。
#[derive(Default)]
pub(crate) struct AuthWorkflow {
    state: LoginState,
    pub(crate) manual_captcha: Option<automatic::PendingManualCaptcha>,
    #[cfg(feature = "test-contract")]
    pub(crate) captcha_recognizer: Option<std::sync::Arc<CaptchaRecognizer>>,
}

#[cfg(feature = "test-contract")]
type CaptchaRecognizer = dyn Fn(&crate::domain::CaptchaFrame) -> Option<String> + Send + Sync;

impl AuthWorkflow {
    #[cfg(all(test, feature = "test-contract"))]
    pub(crate) fn has_pending_login(&self) -> bool {
        self.state.page().is_some() || self.state.execution().is_some()
    }

    pub(crate) fn has_captcha_recognizer(&self) -> bool {
        #[cfg(feature = "test-contract")]
        {
            self.captcha_recognizer.is_some()
        }
        #[cfg(not(feature = "test-contract"))]
        {
            let _ = self;
            false
        }
    }

    pub(crate) async fn prepare_login(&mut self, runtime: &mut ClientRuntime) -> Result<()> {
        runtime.ensure_primary_client()?;
        self.state.clear();
        let response = runtime
            .request(HttpRequest::get(runtime.url(SSO_LOGIN_URL)?))
            .await?;
        if is_redirect(response.status) {
            let profile = self.validate_status(runtime).await?;
            self.state.remember_authenticated(profile);
            return Ok(());
        }
        if response.status != 200 {
            return Err(status_error(response.status, "SSO 登录页不可用"));
        }
        let page = body_text(&response);
        let execution = extract_execution(&page).ok_or_else(|| {
            upstream_changed("SSO 登录页缺少 execution 令牌")
                .with_auth_reason(crate::error::AuthReason::LoginPageInvalid)
        })?;
        if has_unsupported_login_step(&page) {
            return Err(upstream_changed("SSO 登录页要求不支持的交互式验证步骤")
                .with_auth_reason(crate::error::AuthReason::LoginPageInvalid));
        }
        self.state.remember(page, execution);
        Ok(())
    }

    pub(crate) async fn login(
        &mut self,
        runtime: &mut ClientRuntime,
        input: LoginInput,
    ) -> Result<UserProfile> {
        runtime.check_authentication_scope()?;
        let result = self.login_once(runtime, input.clone()).await;
        if runtime.mode() == ConnectionMode::WebVpn
            && result.as_ref().is_err_and(should_retry_webvpn_login)
        {
            runtime.check_authentication_scope()?;
            // 重新取当前登录页，保留同路线 Cookie，不复用已提交的 execution。
            self.state.clear();
            return self.login_once(runtime, input).await;
        }
        result
    }

    pub(crate) async fn login_plain_for_automatic(
        &mut self,
        runtime: &mut ClientRuntime,
        input: LoginInput,
    ) -> Result<PlainLoginOutcome> {
        runtime.check_authentication_scope()?;
        let result = self.login_once_outcome(runtime, input.clone()).await;
        if runtime.mode() == ConnectionMode::WebVpn
            && result.as_ref().is_err_and(should_retry_webvpn_login)
        {
            runtime.check_authentication_scope()?;
            // 重新取当前登录页，保留同路线 Cookie，不复用已提交的 execution。
            self.state.clear();
            return self.login_once_outcome(runtime, input).await;
        }
        result
    }

    async fn login_once(
        &mut self,
        runtime: &mut ClientRuntime,
        input: LoginInput,
    ) -> Result<UserProfile> {
        match self.login_once_outcome(runtime, input).await? {
            PlainLoginOutcome::Complete(profile) => Ok(profile),
            PlainLoginOutcome::Captcha(_) => {
                Err(upstream_changed("登录状态需要验证码，请刷新后重试")
                    .with_auth_reason(crate::error::AuthReason::VerificationIncomplete))
            }
        }
    }

    async fn login_once_outcome(
        &mut self,
        runtime: &mut ClientRuntime,
        input: LoginInput,
    ) -> Result<PlainLoginOutcome> {
        runtime.ensure_primary_client()?;
        if input.username.trim().is_empty() || input.password.expose_secret().is_empty() {
            return Err(UbaaError::new(
                ErrorCode::InvalidInput,
                ErrorKind::Input,
                false,
                "用户名和密码不能为空",
            ));
        }
        if let Some(profile) = self.state.authenticated_profile.take() {
            return Ok(PlainLoginOutcome::Complete(
                self.finish_successful_login(runtime, profile),
            ));
        }
        if self.state.page().is_none() {
            self.prepare_login(runtime)
                .await
                .map_err(|error| error.with_auth_stage(crate::error::AuthStage::LoginPage))?;
            if let Some(profile) = self.state.authenticated_profile.take() {
                return Ok(PlainLoginOutcome::Complete(
                    self.finish_successful_login(runtime, profile),
                ));
            }
        }
        let page = self
            .state
            .page()
            .ok_or_else(|| {
                upstream_changed("SSO 登录页状态不可用")
                    .with_auth_reason(crate::error::AuthReason::LoginPageInvalid)
            })?
            .to_string();
        let execution = self
            .state
            .execution()
            .ok_or_else(|| {
                upstream_changed("SSO execution 状态不可用")
                    .with_auth_reason(crate::error::AuthReason::LoginPageInvalid)
            })?
            .to_string();
        let form = build_login_form(&page, &input, &execution)?;
        let request = HttpRequest::post(runtime.url(SSO_LOGIN_URL)?, encode_form(&form))
            .with_header("Content-Type", "application/x-www-form-urlencoded");
        let response = runtime.request(request).await?;
        match follow_login_response_inner(runtime, response).await? {
            LoginResponseOutcome::Complete => {
                let profile = self.validate_status(runtime).await?;
                Ok(PlainLoginOutcome::Complete(
                    self.finish_successful_login(runtime, profile),
                ))
            }
            LoginResponseOutcome::ImageCaptcha { page, body } => {
                self.state.remember(body, page.execution.clone());
                Ok(PlainLoginOutcome::Captcha(page))
            }
        }
    }

    fn finish_successful_login(
        &mut self,
        runtime: &mut ClientRuntime,
        profile: UserProfile,
    ) -> UserProfile {
        self.manual_captcha = None;
        runtime.renew_authentication_generation();
        runtime.clear_feature_state();
        runtime.remember_account_name(profile.school_id.as_deref().or(profile.username.as_deref()));
        self.state.clear();
        profile
    }

    pub(crate) async fn logout(&mut self, runtime: &mut ClientRuntime) -> Result<()> {
        runtime.ensure_primary_client()?;
        self.remote_logout(runtime).await;
        runtime.clear_with(|| self.state.clear())
    }

    pub(crate) async fn remote_logout(&mut self, runtime: &mut ClientRuntime) {
        if let Ok(url) = runtime.url(SSO_LOGOUT_URL) {
            let _ = runtime.request(HttpRequest::get(url)).await;
        }
    }

    pub(crate) fn clear(&mut self) {
        self.state.clear();
        self.manual_captcha = None;
    }

    async fn validate_status(&mut self, runtime: &mut ClientRuntime) -> Result<UserProfile> {
        self.validate_status_for(runtime, None)
            .await
            .map(|status| status.user)
    }

    async fn validate_status_for(
        &mut self,
        runtime: &mut ClientRuntime,
        ibuaa_account: Option<&str>,
    ) -> Result<crate::domain::AuthStatus> {
        gateway::activate(runtime)
            .await
            .map_err(|error| error.with_auth_stage(crate::error::AuthStage::Redirect))?;
        let mut clear_workflow = || self.state.clear();
        let status = match ibuaa_account {
            Some(account) => {
                sso_identity::validate_ibuaa_login(runtime, &mut clear_workflow, account).await
            }
            None => sso_identity::validate_login(runtime, &mut clear_workflow).await,
        }
        .map_err(|error| error.with_auth_stage(crate::error::AuthStage::IdentityValidation))?;
        runtime.clear_feature_state();
        Ok(status)
    }
}

async fn follow_login_response(runtime: &mut ClientRuntime, response: HttpResponse) -> Result<()> {
    match follow_login_response_inner(runtime, response).await? {
        LoginResponseOutcome::Complete => Ok(()),
        LoginResponseOutcome::ImageCaptcha { .. } => {
            Err(upstream_changed("登录状态需要验证码，请刷新后重试")
                .with_auth_reason(crate::error::AuthReason::VerificationIncomplete))
        }
    }
}

async fn follow_login_response_inner(
    runtime: &mut ClientRuntime,
    mut response: HttpResponse,
) -> Result<LoginResponseOutcome> {
    let mut redirects = 0_usize;
    let mut risk_ignored = false;
    loop {
        while is_redirect(response.status) {
            if redirects >= MAX_REDIRECTS {
                return Err(upstream_changed("SSO 重定向次数超过上限")
                    .with_auth_reason(crate::error::AuthReason::RedirectInvalid));
            }
            redirects += 1;
            let location = header_first(&response, "location").ok_or_else(|| {
                upstream_changed("SSO 重定向缺少 Location")
                    .with_auth_reason(crate::error::AuthReason::RedirectInvalid)
            })?;
            let next =
                crate::connection::resolve_redirect(&response.final_url, location, runtime.mode())?;
            let direct = crate::connection::from_webvpn_url(&next)?;
            if Url::parse(&direct).is_ok_and(|url| url.host_str() == Some("uc.buaa.edu.cn")) {
                return Ok(LoginResponseOutcome::Complete);
            }
            response = runtime.request(HttpRequest::get(next)).await?;
        }
        let body = body_text(&response);
        if is_password_risk_page(&body) {
            if risk_ignored {
                return Err(UbaaError::new(
                    ErrorCode::PasswordRiskConfirmationFailed,
                    ErrorKind::Authentication,
                    false,
                    "密码风险确认未被接受",
                ));
            }
            risk_ignored = true;
            let execution = extract_execution(&body).ok_or_else(|| {
                upstream_changed("密码风险页面缺少 execution 令牌")
                    .with_auth_reason(crate::error::AuthReason::LoginPageInvalid)
            })?;
            let form = BTreeMap::from([
                ("execution".to_string(), execution),
                ("_eventId".to_string(), "ignoreAndContinue".to_string()),
            ]);
            let target = strip_query(&response.final_url)?;
            response = runtime
                .request(
                    HttpRequest::post(target, encode_form(&form))
                        .with_header("Content-Type", "application/x-www-form-urlencoded"),
                )
                .await?;
            continue;
        }
        return classify_login_page(response.status, body);
    }
}

fn classify_login_page(status: u16, body: String) -> Result<LoginResponseOutcome> {
    if status >= 500 {
        return Err(status_error(status, "SSO 不可用"));
    }
    let login_error = find_login_error(&body);
    let has_execution = extract_execution(&body).is_some();
    let lower = body.to_ascii_lowercase();
    let has_challenge_config = [
        "config.captcha",
        "config.mfa",
        "config.otp",
        "config.verification",
        "config.verify",
        "config.challenge",
    ]
    .iter()
    .any(|marker| lower.contains(marker));
    if status != 401 && login_error.is_none() && !has_execution && !has_challenge_config {
        return Ok(LoginResponseOutcome::Complete);
    }
    match crate::upstream::interactive_auth::parse_image_captcha(&body) {
        Ok(Some(page)) => return Ok(LoginResponseOutcome::ImageCaptcha { page, body }),
        Ok(None) => {}
        Err(error) => {
            return Err(error.with_auth_reason(crate::error::AuthReason::LoginPageInvalid));
        }
    }
    if let Some(message) = login_error {
        return Err(UbaaError::new(
            ErrorCode::InvalidCredentials,
            ErrorKind::Authentication,
            false,
            message,
        ));
    }
    if status == 401 {
        return Err(UbaaError::new(
            ErrorCode::InvalidCredentials,
            ErrorKind::Authentication,
            false,
            "用户名或密码错误",
        ));
    }
    if has_execution || has_challenge_config {
        return Err(upstream_changed("登录状态未完成，请重试")
            .with_auth_reason(crate::error::AuthReason::VerificationIncomplete));
    }
    Ok(LoginResponseOutcome::Complete)
}

pub(crate) async fn activate_user_center(runtime: &mut ClientRuntime) -> Result<()> {
    let mut response = runtime
        .request(HttpRequest::get(runtime.url(UC_ACTIVATE_URL)?))
        .await?;
    for _ in 0..MAX_REDIRECTS {
        if !is_redirect(response.status) {
            return if response.status >= 500 {
                Err(status_error(response.status, "用户中心激活失败"))
            } else {
                Ok(())
            };
        }
        let location = header_first(&response, "location")
            .ok_or_else(|| upstream_changed("激活重定向缺少 Location"))?;
        let next =
            crate::connection::resolve_redirect(&response.final_url, location, runtime.mode())?;
        response = runtime.request(HttpRequest::get(next)).await?;
    }
    Err(upstream_changed("激活重定向次数超过上限"))
}

fn is_redirect(status: u16) -> bool {
    (300..400).contains(&status)
}

fn header_first<'a>(response: &'a HttpResponse, name: &str) -> Option<&'a str> {
    response
        .headers
        .iter()
        .find(|(key, _)| key.eq_ignore_ascii_case(name))
        .and_then(|(_, values)| values.first())
        .map(String::as_str)
}

fn body_text(response: &HttpResponse) -> String {
    String::from_utf8_lossy(&response.body).into_owned()
}

fn strip_query(url: &str) -> Result<String> {
    let mut parsed = Url::parse(url).map_err(|_| upstream_changed("密码风险地址无效"))?;
    parsed.set_query(None);
    Ok(parsed.to_string())
}

#[track_caller]
fn upstream_changed(message: impl Into<String>) -> UbaaError {
    UbaaError::new(
        ErrorCode::UpstreamChanged,
        ErrorKind::Upstream,
        false,
        message,
    )
}

#[track_caller]
fn status_error(status: u16, message: impl Into<String>) -> UbaaError {
    if status >= 500 {
        UbaaError::new(
            ErrorCode::UpstreamUnavailable,
            ErrorKind::Upstream,
            true,
            message,
        )
    } else {
        upstream_changed(message)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn debug_formatting_redacts_pending_login_state() {
        let mut state = LoginState::default();
        state.remember(
            "<html>PAGE-SENTINEL</html>".into(),
            "EXECUTION-SENTINEL".into(),
        );

        let formatted = format!("{state:?}");
        for sentinel in ["PAGE-SENTINEL", "EXECUTION-SENTINEL"] {
            assert!(
                !formatted.contains(sentinel),
                "leaked {sentinel} in {formatted}"
            );
        }
    }
}
