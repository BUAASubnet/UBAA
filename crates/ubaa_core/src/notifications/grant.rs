use crate::{account::AccountId, cache::CachedDormitoryMeter};
use serde::{Deserialize, Serialize};
use zeroize::Zeroizing;

#[derive(Deserialize, Serialize)]
pub struct NotificationGrant {
    pub version: u32,
    pub account_id: AccountId,
    pub grant_generation: u64,
    #[serde(with = "key")]
    pub notifications_db_key: Zeroizing<[u8; 32]>,
    pub mail: Option<MailPollGrant>,
    pub dormitory: Option<DormitoryPollGrant>,
    pub sso: Option<SsoPollGrant>,
}

#[derive(Deserialize, Serialize)]
pub struct MailPollGrant {
    pub email: String,
    pub password: Zeroizing<String>,
    pub self_addresses: Vec<String>,
    #[serde(default)]
    pub muted_senders: Vec<String>,
    pub mail_binding_epoch: u64,
    pub enabled: bool,
}

#[derive(Deserialize, Serialize)]
pub struct DormitoryPollGrant {
    pub bindings: Vec<CachedDormitoryMeter>,
    pub low_threshold_kwh: f64,
    pub bound_at_epoch_ms: i64,
    pub enabled: bool,
}

impl DormitoryPollGrant {
    pub(super) fn valid(&self) -> bool {
        let distinct = match self.bindings.as_slice() {
            [_] => true,
            [a, b] => a.kind != b.kind && (a.source, a.id) != (b.source, b.id),
            _ => false,
        };
        distinct
            && self.low_threshold_kwh.is_finite()
            && self.low_threshold_kwh > 0.0
            && self
                .bindings
                .iter()
                .all(|m| m.id > 0 && !m.address.trim().is_empty())
    }
}

/// 宿主传入解密前完整授权文件的摘要，空串表示未提供。
/// # Errors
/// 非空摘要必须是 64 个小写十六进制字符。
pub fn parse_grant_sha256_hex(value: &str) -> crate::cache::CacheResult<Option<[u8; 32]>> {
    if value.is_empty() {
        return Ok(None);
    }
    if value.bytes().any(|b| b.is_ascii_uppercase()) {
        return Err(crate::cache::CacheError::InvalidInput);
    }
    let mut digest = [0; 32];
    hex::decode_to_slice(value, &mut digest).map_err(|_| crate::cache::CacheError::InvalidInput)?;
    Ok(Some(digest))
}

#[derive(Clone, Debug, PartialEq, Eq, Deserialize, Serialize)]
pub struct SeededGradeBaseline {
    pub degree: crate::cache::GradeBaselineDegree,
    pub baseline: crate::cache::GradeScoreBaseline,
}

#[derive(Deserialize, Serialize)]
#[allow(clippy::struct_excessive_bools)]
pub struct SsoPollGrant {
    pub enabled: bool,
    pub username: String,
    pub password: Zeroizing<String>,
    #[serde(default = "default_true")]
    pub grades_enabled: bool,
    #[serde(default = "default_true")]
    pub coursework_enabled: bool,
    #[serde(default = "default_true")]
    pub allow_ocr: bool,
    pub campus_preference: Option<crate::domain::CampusPreference>,
    #[serde(default)]
    pub seed_grade_baselines: Vec<SeededGradeBaseline>,
}

const fn default_true() -> bool {
    true
}

mod key {
    use base64::{Engine as _, engine::general_purpose::STANDARD};
    use serde::{Deserialize, Deserializer, Serializer, de::Error as _};
    use zeroize::Zeroizing;
    pub fn serialize<S: Serializer>(key: &Zeroizing<[u8; 32]>, s: S) -> Result<S::Ok, S::Error> {
        s.serialize_str(&Zeroizing::new(STANDARD.encode(key.as_slice())))
    }
    pub fn deserialize<'de, D: Deserializer<'de>>(d: D) -> Result<Zeroizing<[u8; 32]>, D::Error> {
        let encoded = Zeroizing::<String>::deserialize(d)?;
        let mut key = Zeroizing::new([0; 32]);
        if STANDARD.decode_slice(encoded.as_bytes(), key.as_mut()).ok() != Some(32) {
            return Err(D::Error::custom("通知密钥无效"));
        }
        Ok(key)
    }
}
