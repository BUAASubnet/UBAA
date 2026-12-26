//! 单个 `BridgeClient` 当前显示的杭州预约验证码。认证或校区变化会撤销旧句柄。
use crate::api::client::{BridgeError, BridgeErrorCode};
use crate::api::mirrors::ErrorKind;
use crate::api::read::BridgeHangzhouCgyyCaptcha;
use base64::{Engine as _, engine::general_purpose::STANDARD};
use std::sync::{Arc, Mutex, MutexGuard};
use std::time::{Duration, Instant};
use ubaa_core::facade::HangzhouCgyyCaptchaChallenge;

const LIFETIME: Duration = Duration::from_secs(120);

#[derive(Clone)]
#[flutter_rust_bridge::frb(ignore)]
pub(crate) struct ChallengeStore(Arc<Mutex<State>>);

#[flutter_rust_bridge::frb(ignore)]
struct State {
    revision: u64,
    active: Option<Entry>,
}

#[flutter_rust_bridge::frb(ignore)]
struct Entry {
    id: String,
    expires: Instant,
    token: String,
    key: String,
}

impl ChallengeStore {
    pub(crate) fn new() -> Self {
        Self(Arc::new(Mutex::new(State {
            revision: 0,
            active: None,
        })))
    }

    fn lock(&self) -> MutexGuard<'_, State> {
        self.0
            .lock()
            .unwrap_or_else(std::sync::PoisonError::into_inner)
    }

    pub(crate) fn begin(&self) -> u64 {
        let mut state = self.lock();
        state.revision = state.revision.wrapping_add(1);
        state.active = None;
        state.revision
    }

    pub(crate) fn clear(&self) {
        self.begin();
    }

    pub(crate) fn publish(
        &self,
        revision: u64,
        challenge: HangzhouCgyyCaptchaChallenge,
    ) -> Result<BridgeHangzhouCgyyCaptcha, BridgeError> {
        let decode = |text: &str| {
            STANDARD
                .decode(text)
                .ok()
                .filter(|v| !v.is_empty())
                .ok_or_else(|| {
                    BridgeError::local(
                        BridgeErrorCode::UpstreamChanged,
                        ErrorKind::Upstream,
                        true,
                        "验证码图片无法读取，请刷新",
                    )
                })
        };
        let data = BridgeHangzhouCgyyCaptcha {
            original_image: decode(&challenge.original_image_base64)?,
            jigsaw_image: decode(&challenge.jigsaw_image_base64)?,
            challenge_id: uuid::Uuid::new_v4().to_string(),
        };
        let mut state = self.lock();
        if state.revision != revision {
            return Err(expired());
        }
        state.active = Some(Entry {
            id: data.challenge_id.clone(),
            expires: Instant::now() + LIFETIME,
            token: challenge.token,
            key: challenge.secret_key,
        });
        Ok(data)
    }

    pub(crate) fn take(&self, id: &str) -> Result<(String, String), BridgeError> {
        let mut state = self.lock();
        if state
            .active
            .as_ref()
            .is_some_and(|e| e.expires <= Instant::now())
        {
            state.active = None;
        }
        if state.active.as_ref().is_none_or(|e| e.id != id) {
            return Err(expired());
        }
        let entry = state.active.take().ok_or_else(expired)?;
        Ok((entry.token, entry.key))
    }
}

fn expired() -> BridgeError {
    BridgeError::local(
        BridgeErrorCode::CaptchaRequired,
        ErrorKind::Input,
        true,
        "验证码已失效，请刷新后重新拖动",
    )
}

#[cfg(test)]
mod tests {
    use super::*;

    fn challenge() -> HangzhouCgyyCaptchaChallenge {
        HangzhouCgyyCaptchaChallenge {
            token: "synthetic-token".into(),
            secret_key: "synthetic-key".into(),
            original_image_base64: "AQI=".into(),
            jigsaw_image_base64: "AwQ=".into(),
        }
    }

    #[test]
    fn handles_are_client_local_single_use_and_only_project_images() {
        let store = ChallengeStore::new();
        let data = store.publish(store.begin(), challenge()).unwrap();
        assert_eq!(data.original_image, [1, 2]);
        assert_eq!(data.jigsaw_image, [3, 4]);
        assert_ne!(data.challenge_id, "synthetic-token");
        assert!(ChallengeStore::new().take(&data.challenge_id).is_err());
        assert!(store.take("unknown").is_err());
        let (token, key) = store.take(&data.challenge_id).unwrap();
        assert_eq!(
            (token.as_str(), key.as_str()),
            ("synthetic-token", "synthetic-key")
        );
        assert!(store.take(&data.challenge_id).is_err());
    }

    #[test]
    fn refresh_logout_and_expiry_revoke_challenges_including_in_flight_reads() {
        let store = ChallengeStore::new();
        let first = store.begin();
        let next = store.begin();
        assert!(store.publish(first, challenge()).is_err());
        let id = store.publish(next, challenge()).unwrap().challenge_id;
        store.clear();
        assert!(store.take(&id).is_err());
        assert!(store.publish(next, challenge()).is_err());
        let data = store.publish(store.begin(), challenge()).unwrap();
        store.lock().active.as_mut().unwrap().expires = Instant::now();
        assert!(store.take(&data.challenge_id).is_err());
    }
}
