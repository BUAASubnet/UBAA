use super::{
    Context, Domain::Preferences, Empty, OpError, OpSuccess, Output, Session, SyncStore, now,
};
use schemars::JsonSchema;
use serde::{Deserialize, Serialize};
use serde_json::Value;
use ubaa_core::facade::{CacheError, CampusPreference, SyncKvEntry};

#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Key {
    key: String,
}
#[derive(Deserialize, JsonSchema)]
#[serde(deny_unknown_fields)]
pub(super) struct Set {
    key: String,
    /// 文本或 JSON 值，null 表示重置。
    value: Value,
}
#[derive(Serialize, JsonSchema)]
pub(super) struct Preference {
    key: String,
    value: Value,
    updated_at: i64,
    locally_modified: bool,
}
impl TryFrom<SyncKvEntry> for Preference {
    type Error = OpError;
    fn try_from(e: SyncKvEntry) -> Result<Self, OpError> {
        let value = e
            .value_json
            .as_deref()
            .map(serde_json::from_str)
            .transpose()
            .map_err(|_| CacheError::Corrupt)?
            .unwrap_or(Value::Null);
        Ok(Self {
            key: e.key,
            value,
            updated_at: e.version.updated_at,
            locally_modified: e.locally_modified,
        })
    }
}
pub(super) async fn get(ctx: Context, input: Key) -> Output<Option<Preference>> {
    let store = ctx.session().await?.sync_store()?;
    Ok(OpSuccess::new(
        store
            .get_kv(Preferences, &input.key)?
            .map(Preference::try_from)
            .transpose()?,
    ))
}

fn campus(value: Value) -> Result<CampusPreference, OpError> {
    if value.is_null() {
        return Ok(CampusPreference::Auto);
    }
    serde_json::from_value(value)
        .map_err(|_| OpError::invalid("校区偏好应为 auto、beijing 或 hangzhou"))
}
pub(super) async fn apply_campus(session: &Session, store: &SyncStore) -> Result<(), OpError> {
    if let Some(entry) = store.get_kv(Preferences, "campus_preference")? {
        session
            .save_campus(campus(Preference::try_from(entry)?.value)?)
            .await?;
    }
    Ok(())
}
pub(super) async fn set(ctx: Context, input: Set) -> Output<Option<Preference>> {
    let session = ctx.session().await?;
    let store = session.sync_store()?;
    let value = (!input.value.is_null()).then(|| input.value.to_string());
    let preference = (input.key == "campus_preference")
        .then(|| campus(input.value))
        .transpose()?;
    store.set_kv(Preferences, &input.key, value, now())?;
    if let Some(pref) = preference {
        session.save_campus(pref).await?;
    }
    Ok(OpSuccess::new(
        store
            .get_kv(Preferences, &input.key)?
            .map(Preference::try_from)
            .transpose()?,
    ))
}
pub(super) async fn list(ctx: Context, _: Empty) -> Output<Vec<Preference>> {
    let entries = ctx.session().await?.sync_store()?.list_kv(Preferences)?;
    Ok(OpSuccess::new(
        entries
            .into_iter()
            .map(Preference::try_from)
            .collect::<Result<_, _>>()?,
    ))
}
