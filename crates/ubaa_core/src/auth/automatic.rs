//! 同一路线的限次静默验证码登录及人工输入交接。

use std::time::Instant;

use crate::domain::{CaptchaFrame, LoginInput, UserProfile};
use crate::error::{AuthReason, Result, UbaaError};
use crate::runtime::ClientRuntime;
use crate::upstream::interactive_auth::ImageCaptchaPage;

use super::AuthWorkflow;
use super::PlainLoginOutcome;
use super::captcha_image::fetch_captcha_frame;
use super::interactive::{InteractivePreparation, InteractiveSubmission};

const MAX_AUTOMATIC_ATTEMPTS: usize = 3;

pub(crate) struct PendingManualCaptcha {
    pub(crate) username: String,
    pub(crate) page: ImageCaptchaPage,
    pub(crate) frame: CaptchaFrame,
    pub(crate) created_at: Instant,
}

impl AuthWorkflow {
    pub(crate) async fn login_automatically(
        &mut self,
        runtime: &mut ClientRuntime,
        input: LoginInput,
    ) -> Result<UserProfile> {
        runtime.check_authentication_scope()?;
        if input.username.trim().is_empty() || input.password.expose_secret().is_empty() {
            return Err(UbaaError::invalid_input("用户名和密码不能为空"));
        }
        self.manual_captcha = None;
        let mut preparation = self.prepare_interactive(runtime).await?;
        let background =
            runtime.shared.runtime_mode == crate::facade::RuntimeMode::BackgroundIsolated;
        let mut submitted_plain = false;
        if matches!(preparation, InteractivePreparation::Plain) {
            runtime.check_authentication_scope()?;
            match self
                .login_plain_for_automatic(runtime, input.clone())
                .await?
            {
                PlainLoginOutcome::Complete(profile) => return Ok(profile),
                PlainLoginOutcome::Captcha(page) => {
                    submitted_plain = true;
                    preparation = InteractivePreparation::Image(page);
                }
            }
        }
        for attempt in 0..MAX_AUTOMATIC_ATTEMPTS {
            runtime.check_authentication_scope()?;
            let page = match preparation {
                InteractivePreparation::Plain => {
                    match self
                        .login_plain_for_automatic(runtime, input.clone())
                        .await?
                    {
                        PlainLoginOutcome::Complete(profile) => return Ok(profile),
                        PlainLoginOutcome::Captcha(page) => {
                            submitted_plain = true;
                            preparation = InteractivePreparation::Image(page);
                            continue;
                        }
                    }
                }
                InteractivePreparation::Ready(profile) => return Ok(profile),
                InteractivePreparation::Image(_) if background && self.skip_ocr => break,
                #[cfg(not(feature = "ocr"))]
                InteractivePreparation::Image(_) if !self.has_captcha_recognizer() => break,
                InteractivePreparation::Image(page) => page,
            };
            let answer = self.recognize_captcha(runtime, &page.id).await?;
            runtime.check_authentication_scope()?;
            let Some(answer) = answer else {
                if background && attempt + 1 == MAX_AUTOMATIC_ATTEMPTS {
                    return Err(UbaaError::captcha_required());
                }
                preparation = self.prepare_interactive(runtime).await?;
                continue;
            };
            let submission = self
                .submit_image_answer(runtime, input.clone(), &page, &answer, || Ok(()))
                .await?;
            match submission {
                InteractiveSubmission::Complete(profile) => return Ok(profile),
                InteractiveSubmission::Rejected(next) => {
                    preparation = InteractivePreparation::Image(next);
                }
            }
        }
        match preparation {
            InteractivePreparation::Ready(profile) => Ok(profile),
            InteractivePreparation::Plain => Err(UbaaError::authentication_required(
                "登录页面已变化，请重新登录",
            )
            .with_auth_reason(AuthReason::LoginPageInvalid)),
            // 提交密码后才出现挑战，不能按未尝试登录的预检跳过。
            InteractivePreparation::Image(_) if background && self.skip_ocr && submitted_plain => {
                Err(UbaaError::authentication_required("登录验证未通过")
                    .with_auth_reason(AuthReason::VerificationIncomplete))
            }
            InteractivePreparation::Image(_) if background => Err(UbaaError::captcha_required()),
            InteractivePreparation::Image(page) => {
                let frame = fetch_captcha_frame(runtime, &page.id).await?;
                runtime.check_authentication_scope()?;
                self.manual_captcha = Some(PendingManualCaptcha {
                    username: input.username.trim().to_owned(),
                    page,
                    frame,
                    created_at: Instant::now(),
                });
                Err(UbaaError::captcha_required())
            }
        }
    }

    async fn recognize_captcha(
        &self,
        runtime: &mut ClientRuntime,
        id: &str,
    ) -> Result<Option<String>> {
        let frame = fetch_captcha_frame(runtime, id).await?;
        #[cfg(feature = "test-support")]
        if let Some(recognize) = &self.captcha_recognizer {
            return Ok(recognize(&frame));
        }
        #[cfg(feature = "ocr")]
        {
            Ok(
                tokio::task::spawn_blocking(move || super::captcha::recognize(&frame))
                    .await
                    .ok()
                    .flatten(),
            )
        }
        #[cfg(not(feature = "ocr"))]
        {
            let _ = frame;
            Ok(None)
        }
    }
}

#[cfg(all(test, not(feature = "ocr")))]
#[tokio::test]
async fn 未启用识别时首张图片直接交给用户() {
    use crate::facade::testing::{
        FnTransport, HttpMethod, HttpRequest, HttpResponse, MemorySessionStore, TestProbe,
        from_webvpn_url,
    };
    use crate::facade::{
        ConnectionMode, DualLoginInput, InteractiveRouteState, SecretValue, UbaaClient,
    };
    use std::sync::{Arc, Mutex};
    for route in [ConnectionMode::Direct, ConnectionMode::WebVpn] {
        let requests = Arc::new(Mutex::new(Vec::new()));
        let observed = requests.clone();
        let transport = FnTransport(move |request: HttpRequest| {
            let url = from_webvpn_url(&request.url).unwrap();
            let parsed = url::Url::parse(&url).unwrap();
            assert_eq!(request.method, HttpMethod::Get);
            observed.lock().unwrap().push(parsed.path().to_owned());
            let body = match parsed.path() {
                "/login" => br#"<form id="fm1"><input type="hidden" name="execution" value="synthetic-execution-1"></form><script>config.captcha = { type: 'image', id: 'synthetic-captcha-1' }</script>"#.to_vec(),
                "/captcha" => include_bytes!("../../../../fixtures/auth/captcha_synthetic.png").to_vec(),
                _ => panic!("未预期的登录请求"),
            };
            Ok(HttpResponse::new(200, request.url, body))
        });
        let client = UbaaClient::with_routing(
            transport.clone(),
            transport,
            MemorySessionStore::default(),
            Some(route),
            TestProbe::Never,
        )
        .unwrap();
        let input = DualLoginInput {
            username: "synthetic-account".into(),
            password: SecretValue::new("synthetic-only"),
        };
        let login = client
            .interactive_login_cancellation()
            .begin(&input.username)
            .unwrap();
        client.prepare_quiet_login_for(&login).await.unwrap();
        requests.lock().unwrap().clear();
        let outcome = client.submit_quiet_login(&login, input).await.unwrap();
        let manual = outcome
            .routes
            .iter()
            .find(|result| result.state == InteractiveRouteState::CaptchaRequired)
            .unwrap();
        assert!(manual.frame.is_some() && manual.challenge.is_some());
        assert_eq!(*requests.lock().unwrap(), ["/login", "/captcha"]);
    }
}
