//! 偏好以逻辑键独立比较版本。显式 null 是重置，缺键不改变本机状态。
use super::{SyncDomain, SyncVersion, codec};
use crate::{
    cache::{CacheError, CacheResult},
    facade::bhpan::MAX_SYNC_MEMORY_BYTES,
};
use serde::{Deserialize, Serialize};
use serde_json::Value;
use std::collections::{BTreeMap, BTreeSet};
use uuid::Uuid;

pub const PREFERENCE_KEYS: &[&str] = &[
    "campus_preference",
    "home_shortcuts",
    "accent",
    "adjust_midnight_deadline",
    "theme",
    "sync_theme_mode",
    "bykc.statuses",
    "bykc.categories",
    "bykc.campuses",
    "bykc.hide_agenda_conflicts",
    "reminders.enabled",
    "reminders.manual_enabled",
    "reminders.week_done_key",
    "reminders.term_done_key",
    "places.classroom",
    "places.libbook",
];
pub const JUDGE_PREFIX: &str = "judge_override.";
pub const TEMPLATE_PREFIX: &str = "ai_template.";
const MAX_JSON: usize = 2 * 1024 * 1024;

#[derive(Clone, Debug, Eq, PartialEq)]
pub struct SyncKvEntry {
    pub key: String,
    pub value_json: Option<String>,
    pub version: SyncVersion,
    pub locally_modified: bool,
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct KvSyncValue {
    #[serde(deserialize_with = "Deserialize::deserialize")]
    pub value: Option<Value>,
    pub updated_at: i64,
    pub device_id: Uuid,
    pub sequence: u64,
}
impl KvSyncValue {
    #[must_use]
    pub fn version(&self) -> SyncVersion {
        SyncVersion {
            updated_at: self.updated_at,
            device_id: self.device_id,
            sequence: self.sequence,
        }
    }
}
#[derive(Clone, Debug, PartialEq, Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub struct KvSyncDocument {
    pub schema: u32,
    pub domain: String,
    pub publisher: Uuid,
    pub entries: BTreeMap<String, KvSyncValue>,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct MergeOutcome {
    pub changed_count: u32,
    pub pending_count: u32,
}

pub struct PreparedKvPublish {
    pub document: KvSyncDocument,
    pub versions: BTreeMap<String, SyncVersion>,
    pub bytes: Vec<u8>,
    pub sha256: [u8; 32],
    pub base: Option<(String, String)>,
    pub attempt: Uuid,
}

fn forbidden(field: &str) -> bool {
    field.split(['.', ':', '=']).any(|part| {
        let name = part.to_ascii_lowercase().replace(['_', '-', ' '], "");
        name.ends_with("apikey")
            || name.ends_with("password")
            || matches!(name.as_str(), "consentconfirmed" | "probe")
    })
}
fn sensitive(value: &Value) -> bool {
    match value {
        Value::Object(map) => map.iter().any(|(k, v)| forbidden(k) || sensitive(v)),
        Value::Array(list) => list.iter().any(sensitive),
        Value::String(text) => {
            forbidden(text)
                || (text.trim_start().starts_with(['{', '['])
                    && serde_json::from_str::<Value>(text).is_ok_and(|v| sensitive(&v)))
        }
        _ => false,
    }
}
pub(crate) fn judge_parts(key: &str) -> Option<(&str, &str)> {
    key.strip_prefix(JUDGE_PREFIX)?
        .split_once('.')
        .filter(|(t, id)| {
            [t, id]
                .iter()
                .all(|v| !v.trim().is_empty() && v.len() <= 1024)
        })
}
pub(crate) fn secret_key(key: &str) -> bool {
    key == "mail_password"
        || key.strip_prefix("ai_api_key.").is_some_and(|id| {
            Uuid::parse_str(id)
                .is_ok_and(|v| !v.is_nil() && (v.to_string() == id || v.simple().to_string() == id))
        })
}
pub(super) fn validate(domain: SyncDomain, key: &str, value: Option<&Value>) -> CacheResult<()> {
    let private = matches!(key, "cgyy_defaults" | "mail_aliases" | "mail_muted_senders");
    match domain {
        SyncDomain::Preferences if !private && !key.starts_with("schedule.") => {}
        SyncDomain::PrivatePreferences if private => {
            if key == "mail_muted_senders"
                && let Some(value) = value
            {
                let list = value
                    .as_array()
                    .filter(|a| a.len() <= 200)
                    .ok_or(CacheError::InvalidInput)?;
                let mut seen = BTreeSet::new();
                for sender in list {
                    let address = sender.as_str().ok_or(CacheError::InvalidInput)?;
                    if address.bytes().any(|b| b.is_ascii_uppercase())
                        || crate::features::mail::parse::validate_address(address).is_err()
                        || !seen.insert(address)
                    {
                        return Err(CacheError::InvalidInput);
                    }
                }
            }
        }
        SyncDomain::ImportedSchedules
            if let Some(term) = key.strip_prefix("schedule.")
                && !term.trim().is_empty()
                && term.len() <= 1024 =>
        {
            if let Some(v) = value {
                let schedule: crate::cache::CachedSemesterSchedule =
                    serde_json::from_value(v.clone()).map_err(|_| CacheError::InvalidInput)?;
                if !schedule.is_valid() || schedule.term_code != term {
                    return Err(CacheError::InvalidInput);
                }
            }
        }
        _ => return Err(CacheError::InvalidInput),
    }
    if key.trim() != key
        || key.is_empty()
        || key.len() > 2080
        || key.chars().any(char::is_control)
        || forbidden(key)
        || value.is_some_and(|v| v.is_null() || sensitive(v))
        || (key.starts_with(JUDGE_PREFIX) && judge_parts(key).is_none())
        || ((key.starts_with(JUDGE_PREFIX) || key == "sync_theme_mode")
            && value.is_some_and(|v| !v.is_boolean()))
        || (key.starts_with(TEMPLATE_PREFIX)
            && (key == TEMPLATE_PREFIX || value.is_some_and(|v| !v.is_object())))
    {
        return Err(CacheError::InvalidInput);
    }
    Ok(())
}

impl KvSyncDocument {
    #[must_use]
    pub fn filename(publisher: Uuid) -> String {
        format!("pref_{}.json.gz", publisher.simple())
    }
    pub(super) fn validate(&self, domain: SyncDomain, publisher: Uuid) -> CacheResult<()> {
        if self.schema != 1
            || !matches!(
                domain,
                SyncDomain::Preferences
                    | SyncDomain::PrivatePreferences
                    | SyncDomain::ImportedSchedules
            )
            || self.domain != domain.slug()
            || publisher.is_nil()
            || publisher != self.publisher
        {
            return Err(CacheError::Corrupt);
        }
        for (key, v) in &self.entries {
            if v.device_id.is_nil()
                || v.updated_at < 0
                || v.updated_at == i64::MAX
                || v.sequence == 0
                || v.sequence > i64::MAX as u64
            {
                return Err(CacheError::Corrupt);
            }
            validate(domain, key, v.value.as_ref()).map_err(|_| CacheError::Corrupt)?;
        }
        Ok(())
    }
    /// # Errors
    /// 文档无效或超过明文、压缩传输上限时拒绝发布。
    pub fn encode(&self) -> CacheResult<Vec<u8>> {
        self.validate(SyncDomain::Preferences, self.publisher)?;
        let json = serde_json::to_vec(self).map_err(|_| CacheError::Corrupt)?;
        if json.len() > MAX_JSON {
            return Err(CacheError::Capacity);
        }
        let bytes = codec::gzip_compress(&json).map_err(|_| CacheError::Unavailable)?;
        if bytes.len() >= MAX_SYNC_MEMORY_BYTES {
            return Err(CacheError::Capacity);
        }
        Ok(bytes)
    }
    /// # Errors
    /// 文件过大、损坏或与文件名对应的发布设备不符时拒绝整份文档。
    pub fn decode(bytes: &[u8], domain: SyncDomain, publisher: Uuid) -> CacheResult<Self> {
        if domain != SyncDomain::Preferences {
            return Err(CacheError::InvalidInput);
        }
        if bytes.len() >= MAX_SYNC_MEMORY_BYTES {
            return Err(CacheError::Capacity);
        }
        let raw =
            codec::gzip_decompress_bounded(bytes, MAX_JSON).map_err(|_| CacheError::Corrupt)?;
        let doc: Self = serde_json::from_slice(&raw).map_err(|_| CacheError::Corrupt)?;
        doc.validate(domain, publisher)?;
        Ok(doc)
    }
}
